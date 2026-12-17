import XCTest
import AppKit
import PDFKit
@testable import KongFolio

final class Reader064Tests: XCTestCase {
    func testBoundedNavigationDropsFutureOnNewJump() {
        var trail = ReadingTrail()
        for i in 0..<200 { trail.push(ViewPosition(selection:i)) }
        XCTAssertEqual(trail.back.count,100)
        XCTAssertEqual(trail.step(from:ViewPosition(selection:200),backward:true)?.selection,199)
        XCTAssertEqual(trail.step(from:ViewPosition(selection:199),backward:false)?.selection,200)
        _ = trail.step(from:ViewPosition(selection:200),backward:true)
        trail.push(ViewPosition(selection:199))
        XCTAssertTrue(trail.forward.isEmpty)
    }
    @MainActor func testReaderBudgetHonorsUserAndPressure() {
        let ram: UInt64 = 6 * 1024 * 1024 * 1024
        XCTAssertEqual(ReaderPerformance.budget(user:64,physical:ram,pressure:false),64)
        XCTAssertEqual(ReaderPerformance.budget(user:2048,physical:ram,pressure:false),1024)
        XCTAssertEqual(ReaderPerformance.budget(user:640,physical:ram,pressure:true),320)
    }
    @MainActor func testRecordSeparatesOCRReusesBytesAndDetectsCorruption() throws {
        let fixture = Release038Tests(), root = try fixture.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try fixture.pdf(root), w = try fixture.open(file,storage:root)
        let bytes = try Data(contentsOf:file)
        w.updateMeta(0) { $0.ocrOriginal = bytes; $0.ocrRegions = [RecognizedLine(text:"经学",box:CGRect(x:0,y:0,width:1,height:1))] }
        try ReadingDocumentStore.write(w.makeArchive(pdf:bytes),source:file,storage:root)
        let target = ReadingDocumentStore.location(file,storage:root)
        let small = try JSONDecoder().decode(ReadingDocumentStore.Record.self,from:Data(contentsOf:target))
        XCTAssertNil(small.originals)
        let blob = try ReadingDocumentStore.blobURL(target,XCTUnwrap(small.ocrKey))
        let marker = Date(timeIntervalSince1970:1650000000)
        try FileManager.default.setAttributes([.modificationDate:marker],ofItemAtPath:blob.path)
        w.bookmarks = [PageBookmark(page:1,label:"甲")]
        try ReadingDocumentStore.write(w.makeArchive(pdf:bytes),source:file,storage:root)
        let latest = try ReadingDocumentStore.read(source:file,pdf:bytes,storage:root)
        XCTAssertEqual(latest?.ocrOriginals?[0],bytes)
        XCTAssertEqual(latest?.reading?.bookmarks.first?.label,"甲")
        let attrs = try FileManager.default.attributesOfItem(atPath:blob.path)
        XCTAssertEqual(attrs[.modificationDate] as? Date,marker)
        let moved = root.appendingPathComponent("新位置.pdf")
        try bytes.write(to:moved)
        try ReadingDocumentStore.relink(from:file,to:moved,storage:root)
        XCTAssertEqual(try ReadingDocumentStore.read(source:moved,pdf:bytes,storage:root)?.ocrRegions?[0]?.first?.text,"经学")
        try Data("损坏".utf8).write(to:blob)
        XCTAssertThrowsError(try ReadingDocumentStore.read(source:file,pdf:bytes,storage:root))
        XCTAssertThrowsError(try ReadingDocumentStore.blobURL(target,"../错误"))
    }
    @MainActor func testGroupCapturesSearchAndPaneAndRestores() throws {
        let fixture = Release038Tests(), root = try fixture.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root)
        store.bootstrap()
        let w = try XCTUnwrap(store.activeWorkspace), file = try fixture.pdf(root)
        w.load([file],prepared:.documents([try Data(contentsOf:file)]))
        w.sidebarTab = .bookmarks; w.bookSidebarWidth = 276; w.search = "晚清"
        w.saveReadingRecord(capture:false)
        let progress = ReadingProgress.load(path:file.path,defaults:store.readingDefaults)
        XCTAssertEqual(progress.panelWidth,276)
        try store.captureReadingGroup(name:"晚清报刊")
        let group = try XCTUnwrap(store.research.state.groups.first)
        XCTAssertEqual(group.books.first?.query,"晚清")
        w.search = ""; w.sidebarTab = .pages
        try store.restoreReadingGroup(group)
        XCTAssertEqual(w.search,"晚清")
        XCTAssertEqual(w.sidebarTab,SidebarTab.bookmarks)
        w.resetPDFSearch()
    }
    @MainActor func testPrintedReferenceIncludesPublisherAndYear() throws {
        let fixture = Release038Tests(), root = try fixture.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root); store.bootstrap()
        let w = try XCTUnwrap(store.activeWorkspace), file = try fixture.pdf(root,pages:24)
        w.load([file],prepared:.documents([try Data(contentsOf:file)]))
        w.bibliography = Bibliography(author:"甲",title:"经学史",publisher:"乙出版社",year:"2024")
        try store.research.update { $0.labels[file.path] = [PrintedPageSegment(start:22,end:23)] }
        let value = w.readingCitation(page:23,trackVisual:false)
        let citation = ReadingExportOrdering.citation(value)
        XCTAssertTrue(citation.contains("乙出版社") && citation.contains("2024"))
        XCTAssertEqual(value.source.pageLabel,"2")
        XCTAssertTrue(citation.contains("24"))
    }
    func testUnifiedSearchFindsMarkAndExcerptSkipsTrash() throws {
        let record = ReadingRecord(kind:.excerpt,quote:"林乐知")
        let removed = ReadingRecord(kind:.note,note:"林乐知",removed:Date())
        let mark = ResearchAnnotation(key:"a",path:"/books/a.pdf",page:3,quote:"林乐知",comment:"译书",kind:"标注",color:"黄",tags:[],modified:Date())
        let result = try ReaderSearchEntry.find("林乐知",journal:ReadingJournalState(records:[record,removed]),annotations:[mark])
        XCTAssertEqual(result.count,2)
        XCTAssertEqual(result.first?.item,.record(record.id))
        XCTAssertEqual(result.last?.annotation?.page,3)
    }
    func testMissingBookMatchesBytesNotFileName() throws {
        let fixture = Release038Tests(),root = try fixture.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try fixture.pdf(root,name:"新名称.pdf")
        let old = root.appendingPathComponent("旧目录/书.pdf")
        let book = LibraryBook(path:old.path,title:"史料",shelfDigest:OCRPageCache.digest(try Data(contentsOf:file)))
        try Data("不同".utf8).write(to:root.appendingPathComponent("书.pdf"))
        let found = try ReaderInspection.matches([book],in:root,storage:root)
        XCTAssertEqual(found.count,1)
        XCTAssertEqual(found.first?.url.lastPathComponent,file.lastPathComponent)
        let issues = try ReaderInspection.inspect([book],state:ReadingJournalState(),storage:root)
        XCTAssertTrue(issues.contains { $0.contains("失效") })
    }
    @MainActor func testDailyBackupRequiresOptInAndReadsBack() async throws {
        let fixture = Release038Tests(), root = try fixture.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let home = root.appendingPathComponent("app")
        let target = root.appendingPathComponent("backups")
        try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
        let store = WorkspaceStore(storage:home); store.bootstrap()
        store.vault.schedule(store)
        XCTAssertFalse(store.vault.running)
        _ = store.journal.add(ReadingRecord(kind:.note,note:"资料"))
        try await store.journal.flush()
        store.vault.configure(store,directory:target)
        store.vault.schedule(store)
        for _ in 0..<500 {
            if !store.vault.running { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        XCTAssertFalse(store.vault.failure,store.vault.message)
        XCTAssertFalse(store.vault.running)
        let files = try FileManager.default.contentsOfDirectory(at:target,includingPropertiesForKeys:nil)
        let backup = try ResearchBackup.read(XCTUnwrap(files.first))
        XCTAssertTrue(backup.companions.contains { $0.path == "ReadingJournal/catalog.json" })
        store.vault.schedule(store,now:Date().addingTimeInterval(601))
        XCTAssertFalse(store.vault.running)
        store.vault.configure(store,directory:nil)
        XCTAssertTrue(FileManager.default.fileExists(atPath:files[0].path))
    }
}
