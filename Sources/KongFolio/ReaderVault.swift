import AppKit
import Foundation

struct ReaderCandidate: Identifiable {
    let book: LibraryBook
    let url: URL
    let digest: String
    var id: String { book.id.uuidString + "|" + url.path }
}
enum ReaderInspection {
    static func matches(_ books:[LibraryBook], in folder:URL, storage:URL) throws -> [ReaderCandidate] {
        var missing = [String:[LibraryBook]]()
        for book in books where book.isPDF && ShelfFileStatus.read(URL(fileURLWithPath:book.path)) == .missing {
            let companion = ReadingDocumentStore.location(URL(fileURLWithPath:book.path),storage:storage)
            let saved = (try? Data(contentsOf:companion)).flatMap { try? JSONDecoder().decode(ReadingDocumentStore.Record.self,from:$0) }
            if let hash = saved?.digest ?? book.shelfDigest { missing[hash,default:[]].append(book) }
        }
        guard !missing.isEmpty else { return [] }
        guard let iterator = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles,.skipsPackageDescendants]) else {
            throw FolioError(message:"无法读取选定目录")
        }
        var values = [ReaderCandidate]()
        for case let url as URL in iterator where url.pathExtension.lowercased() == "pdf" {
            try Task.checkCancellation()
            let properties = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard properties.isRegularFile == true,properties.isSymbolicLink != true,
                  let key = try ShelfFileStatus.digest(url), let originals = missing[key] else { continue }
            for item in originals { values.append(ReaderCandidate(book:item,url:url,digest:key)) }
        }
        return values
    }

    static func inspect(_ books:[LibraryBook], state:ReadingJournalState, storage:URL) throws -> [String] {
        try state.validate()
        var problems = [String]()
        let folder = storage.appendingPathComponent("ReadingJournal")
        let fm = FileManager.default
        for asset in state.assetNames053 {
            try Task.checkCancellation()
            let file = folder.appendingPathComponent("Assets").appendingPathComponent(asset)
            if !fm.isReadableFile(atPath:file.path) { problems.append("图片缺失或不可读 · " + asset) }
        }
        let records = state.records + state.essays.flatMap { $0.blocks.compactMap(\.record) }
        let paths = Set(records.flatMap { $0.citations.map(\.source.path) }).union(books.map(\.path))
        for path in paths.sorted() where !path.isEmpty {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath:path)
            let companion = ReadingDocumentStore.location(url,storage:storage)
            if ShelfFileStatus.read(url) == .missing { problems.append("原书或引用路径失效 · " + path) }
            guard fm.fileExists(atPath:companion.path) else { continue }
            do {
                var value = try JSONDecoder().decode(ReadingDocumentStore.Record.self,from:Data(contentsOf:companion))
                try ReadingDocumentStore.hydrate(&value,at:companion)
                if let digest = try ShelfFileStatus.digest(url), digest != value.digest {
                    problems.append("阅读资料与原书版本不一致 · " + path)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { problems.append("阅读资料异常 · " + path + " · " + error.localizedDescription) }
        }
        let inventory = try ReadingBackupStorage.inventory(folder)
        problems += inventory.errors
        for entry in inventory.entries {
            try Task.checkCancellation()
            do { _ = try ReadingBackupStorage.verifyRestore(entry.id,folder:folder) }
            catch is CancellationError { throw CancellationError() }
            catch { problems.append("备份异常 · " + entry.id + " · " + error.localizedDescription) }
        }
        return problems
    }
}
@MainActor final class ReaderVault: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var message = ""
    @Published private(set) var issues = [String]()
    @Published private(set) var candidates = [ReaderCandidate]()
    @Published private(set) var failure = false
    private var job: Task<Void,Never>?
    private var nextCheck = Date.distantPast
    static let directoryKey = "KongFolio.readerBackupFolder064"
    static let dateKey = "KongFolio.readerBackupDate064"
    static let errorKey = "KongFolio.readerBackupFailure064"
    func cancel() { job?.cancel() }
    func run(_ operation:@escaping @MainActor () async throws -> String) {
        guard !running else { return }
        running = true; failure = false; message = "正在处理…"
        job = Task {
            defer { running = false; job = nil }
            do { message = try await operation() }
            catch is CancellationError { message = "任务已取消" }
            catch { failure = true; message = error.localizedDescription }
        }
    }
    private func background<T>(_ work:@escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(priority:.utility) { try work() }
        return try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{worker.cancel()})
    }
    func inspect(_ store:WorkspaceStore) {
        run {
            guard !store.journal.unreadable else { throw FolioError(message:"阅读资料库不可读，请检查恢复副本") }
            try await store.journal.flushForClose()
            let books = store.library.books, state = store.journal.state, root = store.storage
            self.issues = []
            self.issues = try await self.background { try ReaderInspection.inspect(books,state:state,storage:root) }
            return "检查完成，\(books.count) 本书、\(state.records.count) 条记录，发现 \(self.issues.count) 项问题"
        }
    }
    func scan(_ store:WorkspaceStore, folder:URL) {
        run {
            let books = store.library.books, root = store.storage
            self.candidates = []
            self.candidates = try await self.background { try ReaderInspection.matches(books,in:folder,storage:root) }
            return "找到 \(self.candidates.count) 个内容完全相同的候选文件，请核对路径后关联。没有旧指纹时请在书架手动定位。"
        }
    }
    func relink(_ candidate:ReaderCandidate, store:WorkspaceStore) {
        run {
            let book = candidate.book
            try await store.library.flushReflections()
            let matches = try await self.background { try ShelfFileStatus.digest(candidate.url) == candidate.digest }
            guard matches, store.library.book(id:book.id)?.path == book.path,
                  ShelfFileStatus.read(URL(fileURLWithPath:book.path)) == .missing,
                  store.library.book(path:candidate.url.path) == nil else {
                throw FolioError(message:"文件或书架已变化，或目标已经入架。请重新核对。")
            }
            try store.library.relink(path:book.path,to:candidate.url,defaults:store.readingDefaults,verifiedDigest:candidate.digest)
            self.candidates.removeAll { $0.book.id == book.id || $0.url == candidate.url }
            try await store.journal.flushForClose()
            return "已重新关联《" + book.title + "》"
        }
    }
    func schedule(_ store:WorkspaceStore, now:Date = Date()) {
        guard !running, now >= nextCheck, !store.showStartupReview, !store.showRecoveryCenter,
              let path = store.readingDefaults.string(forKey:Self.directoryKey), !path.isEmpty, !store.journal.dirty else { return }
        nextCheck = now.addingTimeInterval(600)
        if let date = store.readingDefaults.object(forKey:Self.dateKey) as? Date,
           Calendar.current.isDate(date,inSameDayAs:now) { return }
        guard !store.tabs.contains(where:{ tab in
            if let w = tab.workspace {
                return w.busy || w.dirty || w.saving || w.captureInProgress || (!w.closePrepared && w.hasPrivateReadingData)
            }
            return tab.note?.dirty == true
        }) else { return }
        backup(store,directory:URL(fileURLWithPath:path),includeBooks:false,automatic:true)
    }
    func configure(_ store:WorkspaceStore, directory:URL?) {
        let defaults = store.readingDefaults
        defaults.set(directory?.path,forKey:Self.directoryKey)
        defaults.removeObject(forKey:Self.dateKey)
        defaults.removeObject(forKey:Self.errorKey)
        nextCheck = .distantPast
        message = directory == nil ? "已停用自动备份，已有备份保留" : "将在空闲时每天备份一次"
    }
    func backup(_ store:WorkspaceStore, directory:URL, includeBooks:Bool, automatic:Bool = false) {
        run {
            do {
                let file = try await self.writeBackup(store, directory:directory, includeBooks:includeBooks, automatic:automatic)
                if automatic {
                    store.readingDefaults.set(Date(),forKey:Self.dateKey)
                    store.readingDefaults.removeObject(forKey:Self.errorKey)
                }
                return "备份完成并已回读校验\n" + file.path
            } catch {
                if automatic { store.readingDefaults.set(error.localizedDescription,forKey:Self.errorKey) }
                throw error
            }
        }
    }
    private func writeBackup(_ store: WorkspaceStore, directory:URL, includeBooks:Bool, automatic:Bool) async throws -> URL {
        let root = store.storage, fm = FileManager.default
        let target = directory.resolvingSymlinksInPath().standardizedFileURL
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        guard target != base, !target.path.hasPrefix(base.path+"/"),
              fm.isWritableFile(atPath:target.path), try target.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true else {
            throw FolioError(message:"备份目录未连接、不可写或位于资料目录内。请重新选择目标。")
        }
        guard !store.journal.unreadable, store.library.error == nil, store.research.error == nil else {
            throw FolioError(message:"资料存在读取错误，已暂停备份，请先核对恢复副本")
        }
        if !automatic {
            for w in store.tabs.compactMap(\.workspace) where w.count > 0 && (w.dirty || w.saving || (!w.closePrepared && w.hasPrivateReadingData)) {
                guard !w.busy,w.historySource != nil,await w.finishPendingSave() else { throw FolioError(message:"请先保存文档 " + w.displayName) }
            }
            for note in store.tabs.compactMap(\.note) where note.dirty { try note.writeBackup() }
        }
        for w in store.tabs.compactMap(\.workspace) where w.count > 0 && !w.busy {
            w.saveReadingRecord(updateDate:false)
        }
        if store.board.hasContent { try store.board.writeBackup() }
        guard ResearchDraftRegistry.shared.flush(storage:root) else { throw FolioError(message:"研究草稿尚未保存") }
        try await store.library.flushReflections()
        await store.journal.waitForMaintenance()
        try await store.journal.flushForClose()
        let library = store.library.catalog, research = store.research.state
        let records = ReadingProgress.history(defaults:store.readingDefaults)
        var progress = [String:Data]()
        for item in records { progress[item.path] = try JSONEncoder().encode(item.progress) }
        let snapshot = progress
        let settings = try PersonalReadingBackup.settings(store.readingDefaults)
        let kind = automatic ? "每日" : "手动"
        let stamp = Int(Date().timeIntervalSince1970)
        let suffix = UUID().uuidString.prefix(6)
        let name = "KongFolio-\(kind)-\(stamp)-\(suffix).kfresearchbackup"
        let file = target.appendingPathComponent(name)
        try await self.background { () throws -> Void in
            let backup = try ResearchBackup.capture(storage:root,catalog:library,research:research,progress:snapshot,includeOriginals:includeBooks,settings:settings)
            try Task.checkCancellation()
            let temp = target.appendingPathComponent("." + UUID().uuidString + ".partial")
            defer { try? FileManager.default.removeItem(at:temp) }
            try backup.write(temp,expected:FileBaseline.capture(temp))
            let restored = try ResearchBackup.read(temp)
            guard restored.catalog.books.count == library.books.count else { throw FolioError(message:"备份书目回读失败") }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at:temp,to:file)
        }
        return file
    }
}
