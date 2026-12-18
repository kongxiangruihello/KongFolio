import AppKit
import Foundation
import UniformTypeIdentifiers
import PDFKit

enum ImportPayload { case project(ProjectArchive), documents([Data]) }
struct ReadingLoadDetails: Codable {
    var metadataMS = 0
    var ocrMS = 0
    var validationMS = 0
    var historyMS = 0
    var signaturesMS = 0
}

/// Prepared on the file reader worker, including hashes and private record validation.
struct PreparedReading {
    var baseline: FileBaseline
    var companion: ProjectArchive?
    var signatures: [Int: SignatureEditArchive]
    var warning: String?
    var opening: ReaderOpenSample?
    var deferredOriginals = [Int:String]()
    var details = ReadingLoadDetails()
    static func read(_ source: URL, bytes: Data, storage: URL, verified: FileBaseline? = nil,
                     verifiedPages: Int? = nil, prefetched: ReadingDocumentStore.Prefetch? = nil) throws -> Self {
        var details = ReadingLoadDetails()
        let baseline = try verified ?? FileBaseline.capture(source, data: bytes)
        var companion: ProjectArchive?, warning: String?
        var deferred = [Int:String]()
        do { companion = try ReadingDocumentStore.read(source: source, pdf: bytes, storage: storage, verifiedDigest: baseline.digest,
                                                        verifiedPages:verifiedPages,prefetched:prefetched,details:&details,deferred:&deferred) }
        catch { warning = error.localizedDescription }
        let start = ReaderCloseSample.now()
        let signatures = companion?.signatureEdits ?? SignaturePersistence.read(pdf: source, bytes: bytes, storage: storage,verifiedDigest:baseline.digest)
        details.signaturesMS = ReaderCloseSample.ms(start)
        return Self(baseline: baseline, companion: companion, signatures: signatures, warning: warning, deferredOriginals:companion == nil ? [:] : deferred, details:details)
    }
}
enum ImportServices {
    /// A PDF is used byte for byte. Loading it and calling `dataRepresentation()` rewrote the whole file
    /// (seconds for a book of several hundred pages) only to produce the same pages again.
    static func checkedPDF(_ url: URL) throws -> (Data, FileBaseline) {
        let checked = try PDFCheckCache.shared.read(url)
        return (checked.bytes,checked.baseline)
    }
    static func documentData(_ url: URL) throws -> Data {
        if url.pathExtension.lowercased() == "pdf" {
            return try checkedPDF(url).0
        }
        return try DocumentServices.load(url).dataRepresentation().unwrap("文档读取失败")
    }
    static func read(_ urls: [URL]) throws -> ImportPayload {
        if urls.contains(where: { $0.pathExtension.lowercased() == "kongfolio" }) {
            guard urls.count == 1 else { throw FolioError(message: "请单独打开 KongFolio 项目") }
            try Task.checkCancellation()
            let baseline = try FileBaseline.capture(urls[0])
            var archive = try ProjectArchive.read(urls[0])
            try baseline.verify(urls[0]); archive.fileBaseline = baseline
            return .project(archive)
        }
        var results: [Data] = []
        for url in urls { try Task.checkCancellation(); let data = try autoreleasepool { try documentData(url) }; results.append(data) }
        try Task.checkCancellation(); return .documents(results)
    }
}
extension Workspace {
    /// Detach cancelled reads immediately; their eventual results must not mutate a reused tab.
    func cancelImport() {
        guard isImporting else { return }
        if store?.startupSafetyEnabled == true {
            StartupProtection(storage:storage).trackImport(importGeneration,path:nil)
        }
        importGeneration = UUID()
        openingPreview = nil
        let cancel = cancelAuxiliary;cancelAuxiliary = nil;cancel?()
        isImporting = false;busy = false;progress = 0;taskLabel = "";status = "已取消读取，可关闭或重试"
    }
    func receivePreview(_ bytes: Data, page: Int, generation: UUID, start: Double) {
        guard isImporting, importGeneration == generation, !Task.isCancelled, count == 0,
              (pendingView?.selection ?? pendingReveal?.page ?? page) == page,
              let image = NSImage(data:bytes) else { return }
        openingPreview = OpeningPreview(page:page,image:image,elapsedMS:ReaderCloseSample.ms(start))
    }
    func startImport(_ urls:[URL],insert:Bool) {
        let openStart = ReaderCloseSample.now()
        pendingOpenLayout = nil
        openingPreview = nil
        store?.recordActivity("准备打开文件")
        let generation = UUID();importGeneration = generation
        let protection = store?.startupSafetyEnabled == true ? StartupProtection(storage:storage) : nil
        protection?.trackImport(generation,path:urls.first?.path)
        store?.scheduleSessionSave()
        isImporting = true;busy = true;progress = 0;taskLabel = "读取文件…"
        let root = storage
        let prepare = prepareImportFiles
        let lowMemory = store?.constrainedMemory == true
        let previewIndex: Int? = {
            guard !insert, count == 0, urls.count == 1, urls[0].pathExtension.lowercased() == "pdf" else { return nil }
            if let page = pendingView?.selection ?? pendingReveal?.page { return page }
            guard AppInterface.resumeReading else { return 0 }
            let progress = ReadingProgress.load(path:urls[0].path,defaults:readingDefaults)
            return progress.resumePosition(pageCount:progress.pages)?.selection ?? 0
        }()
        let worker = Task.detached(priority:.userInitiated) { () async throws -> (ImportPayload,PreparedReading?) in
            for url in urls where ShelfFileStatus.read(url) == .missing { throw ReadingOpenFailure.missing }
            let fromCloud = urls.contains { ShelfFileStatus.read($0) == .cloud }
            do {
                try await prepare(urls) { phase in Task { @MainActor [weak self] in guard let self,self.importGeneration == generation else { return };if self.taskLabel != phase { self.store?.recordActivity(phase) };self.taskLabel = phase } }
            } catch where fromCloud && !FolioCancellation.matches(error) {
                throw ReadingOpenFailure.cloud(error.localizedDescription)
            }
            await MainActor.run { [weak self] in guard let self,self.importGeneration == generation else { return };self.taskLabel = "等候文件解析…" }
            try await ImportLimiter.shared.acquire();defer { Task { await ImportLimiter.shared.release() } }
            await MainActor.run { [weak self] in guard let self,self.importGeneration == generation else { return };self.taskLabel = "正在解析文件…";self.store?.recordActivity("正在解析 PDF 或文档") }
            if !insert, urls.count == 1, urls[0].pathExtension.lowercased() == "pdf" {
                let prepareMS = ReaderCloseSample.ms(openStart)
                let file = urls[0]
                var preview: Task<Void,Never>?
                if !lowMemory, let page = previewIndex, let size = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                   size >= 8 * 1_048_576, size >= 96 * 1_048_576 || !PDFCheckCache.shared.mayReuse(size:size) {
                    preview = Task.detached(priority:.userInitiated) { [weak self] in
                        guard let bytes = try? PDFImportProbe053.preview(file,page:page), !Task.isCancelled else { return }
                        await self?.receivePreview(bytes,page:page,generation:generation,start:openStart)
                    }
                }
                defer { preview?.cancel() }
                async let prefetch = ReadingDocumentStore.prefetch(file,storage:root,priorityPage:lowMemory ? nil : previewIndex)
                let pdf = try PDFCheckCache.shared.read(file,lowMemory:lowMemory)
                try Task.checkCancellation()
                let records = ReaderCloseSample.now()
                let prefetched = await prefetch
                try Task.checkCancellation()
                var reading = try PreparedReading.read(file,bytes:pdf.bytes,storage:root,verified:pdf.baseline,
                                                       verifiedPages:pdf.pages,prefetched:prefetched)
                reading.opening = ReaderOpenSample(pages:pdf.pages,sizeMB:pdf.bytes.count / 1_048_576,
                    reused:pdf.reused,prepareMS:prepareMS,fileMS:pdf.fileMS,checkMS:pdf.checkMS,
                    recordsMS:ReaderCloseSample.ms(records),details:reading.details)
                try Task.checkCancellation()
                return (.documents([pdf.bytes]),reading)
            }
            let payload = try ImportServices.read(urls)
            try Task.checkCancellation();return (payload,nil)
        }
        cancelAuxiliary = { worker.cancel() }
        Task {
            defer { protection?.trackImport(generation,path:nil); store?.scheduleSessionSave() }
            do {
                let (payload,reading) = try await worker.value;try Task.checkCancellation()
                guard importGeneration == generation,!worker.isCancelled else { return }
                let previewMS = openingPreview?.elapsedMS
                openingPreview = nil
                isImporting = false;busy = false;cancelAuxiliary = nil
                store?.recordActivity("载入已解析的文档")
                let started = ProcessInfo.processInfo.systemUptime
                load(urls,insert:insert,prepared:payload,reading:reading)
                let duration = ProcessInfo.processInfo.systemUptime - started
                if var sample = reading?.opening, count == sample.pages, importGeneration == generation {
                    sample.previewMS = previewMS
                    sample.loadMS = ReaderCloseSample.ms(started)
                    sample.readyMS = ReaderCloseSample.ms(openStart)
                    store?.readerPerformance.recordOpen(sample)
                    pendingOpenLayout = (sample.id,openStart)
                }
                store?.recordActivity("完成界面文档载入",elapsedMilliseconds:Int(duration * 1_000))
                if !insert {
                    let failure = count == 0 ? error.map{FolioError(message:$0)} : nil
                    store?.recordBatchLoad(self,error:failure)
                }
            } catch {
                guard importGeneration == generation else { return }
                openingPreview = nil
                isImporting = false;busy = false;cancelAuxiliary = nil
                if FolioCancellation.matches(error) { status = "已取消导入" } else { recordError(error); if !insert { store?.recordBatchLoad(self,error:error) } }
            }
        }
    }
}

extension Workspace {
    func choosePageImage() {
        guard !busy, !readingLocked, placingSignature == nil, let page, let view = pdfView else { return }
        guard !DocumentOpenPanel.coordinator.revealExisting() else { return }
        let panel = NSOpenPanel()
        DocumentOpenPanel.configure(panel)
        panel.allowedContentTypes = [.image]
        panel.message = "选取一张图片，在当前 PDF 页面中调整位置和大小。"
        DocumentOpenPanel.coordinator.present(panel,preferred:view.window) { [weak self,weak page] _,urls in
            guard let url = urls.first, let page else { return }
            self?.preparePageImage(url,on:page)
        }
    }

    private func preparePageImage(_ url: URL, on page: PDFPage) {
        guard !busy, !readingLocked, placingSignature == nil, self.page === page else { return }
        let generation = UUID()
        importGeneration = generation
        isImporting = true
        busy = true
        progress = 0
        taskLabel = "读取图片…"
        let worker = Task.detached(priority:.userInitiated) { [weak self] in
            try await CloudFilePreparation.prepare([url]) { phase in
                Task { @MainActor [weak self] in
                    guard let self, self.importGeneration == generation else { return }
                    self.taskLabel = phase
                }
            }
            try Task.checkCancellation()
            let image = try SignatureImage.load(url).unwrap("无法读取图片："+url.lastPathComponent)
            let bytes = try SignatureImage.pngData(image).unwrap("无法处理图片："+url.lastPathComponent)
            try Task.checkCancellation()
            return (image,bytes)
        }
        cancelAuxiliary = { worker.cancel() }
        Task {
            let result = await worker.result
            guard importGeneration == generation else { return }
            isImporting = false
            busy = false
            cancelAuxiliary = nil
            taskLabel = ""
            do {
                let (image,bytes) = try result.get()
                guard self.page === page, pdfView != nil else {
                    status = "页面已切换，请在要插入图片的页面重试。"
                    return
                }
                beginPlacingPageImage(image,png:bytes,on:page)
            } catch { recordError(error) }
        }
    }
}
