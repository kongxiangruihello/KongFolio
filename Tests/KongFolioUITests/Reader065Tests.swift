import AppKit
import PDFKit
import XCTest
@testable import KongFolio

final class Reader065Tests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        return root
    }
    @MainActor private func book(_ root:URL,_ index:Int,pages:Int = 4) throws -> URL {
        let doc = PDFDocument()
        for _ in 0..<pages { doc.insert(PDFPage(),at:doc.pageCount) }
        let file = root.appendingPathComponent("book-\(index).pdf")
        try XCTUnwrap(doc.dataRepresentation()).write(to:file)
        return file
    }
    func testChunkedDigestAndCancellation() async throws {
        let data = Data(repeating:5,count:9_437_185)
        XCTAssertEqual(try PDFCheckCache.checkedDigest(data),OCRPageCache.digest(data))
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PDFCheckCache.checkedDigest(data)
        }
        do { _ = try await cancelled.value; XCTFail("expected cancellation") }
        catch is CancellationError {}
    }
    @MainActor func testDeferredPagesAndIncrementalBookmarksRoundTrip() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at:root); ReadingDocumentStore.evictOCR() }
        let file = try book(root,0), data = try Data(contentsOf:file)
        let w = Workspace(storage:root)
        w.bootstrap()
        w.load([file],prepared:.documents([data]))
        let marks = (0..<427).map { PageBookmark(page:$0 % 4,label:"卷 \($0) \"bookmarks\":[]") }
        let images = [0:Data(repeating:5,count:200_000),3:Data(repeating:9,count:200_000)]
        w.bookmarks = marks
        w.ocrOriginals = images
        try ReadingDocumentStore.write(w.makeArchive(pdf:data),source:file,storage:root)
        let pre = try XCTUnwrap(ReadingDocumentStore.prefetch(file,storage:root,priorityPage:3))
        XCTAssertNotNil(pre.deferred[0])
        XCTAssertEqual(pre.record.originals?[3],images[3])
        let prepared = try PreparedReading.read(file,bytes:data,storage:root,verifiedPages:4,prefetched:pre)
        let next = Workspace(storage:root,slot:"again")
        next.bootstrap()
        next.load([file],prepared:.documents([data]),reading:prepared)
        XCTAssertNotNil(next.pageMeta.first?.deferredOriginal)
        XCTAssertEqual(next.ocrOriginals,images)
        XCTAssertEqual(next.bookmarks,marks)
        guard next.bookmarks.count == marks.count else { return }
        XCTAssertTrue(next.renameBookmark(marks[200],to:"新标题"))
        let a = Task { await next.finishPendingSave() }
        let b = Task { await next.finishPendingSave() }
        let ok = await a.value
        let alsoOK = await b.value
        XCTAssertTrue(ok && alsoOK)
        XCTAssertNil(next.pendingReaderClose)
        let saved = try XCTUnwrap(ReadingDocumentStore.read(source:file,pdf:data,storage:root))
        XCTAssertEqual(saved.reading?.bookmarks,next.bookmarks)
        XCTAssertEqual(saved.ocrOriginals,images)
        XCTAssertEqual(try Data(contentsOf:file),data)
        XCTAssertFalse(ReadingDocumentStore.canonicalBase64("a==a"))
        XCTAssertFalse(ReadingDocumentStore.canonicalBase64("===="))
        XCTAssertTrue(ReadingDocumentStore.canonicalBase64("YQ=="))
    }

    @MainActor func testPressureAndMultiTabReading() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at:root); ReadingDocumentStore.setOCRPressure(false) }
        let store = WorkspaceStore(storage:root)
        store.bootstrap()
        store.maxLoadedTabs = 12
        var books = [Workspace]()
        for i in 0..<10 {
            let url = try book(root,i,pages:12)
            let w = store.addWorkspace()
            w.load([url],prepared:.documents([try Data(contentsOf:url)]))
            books.append(w)
        }
        let baseline = RuntimeMemory.residentMB()
        let hours = ProcessInfo.processInfo.environment["KF_MULTITAB_HOURS"].flatMap(Int.init) ?? 0
        let end = ProcessInfo.processInfo.systemUptime + Double(hours) * 3600
        var i = 0
        while i < 500 || ProcessInfo.processInfo.systemUptime < end {
            try Task.checkCancellation()
            let active = books[i % books.count]
            store.select(active.id)
            active.selectPage((i/10) % 12)
            XCTAssertEqual(active.count,12)
            if i % 50 == 0 {
                _ = active.pageDisplayImage(maxDimension:160)
                active.releaseDisplayCaches()
                XCTAssertNil(active.pageRenderer)
                XCTAssertNil(active.thumbnailWarmup)
            }
            if i % 500 == 499 {
                print("KFMultiTab switches=\(i+1) residentMB=\(RuntimeMemory.residentMB())")
                XCTAssertLessThan(RuntimeMemory.residentMB(),baseline + 256)
            }
            i += 1
            if hours > 0 { try await Task.sleep(nanoseconds:1_000_000_000) }
            else if i % 10 == 0 { await Task.yield() }
        }
        for w in books.prefix(2) { w.addBookmark() }
        let saved = await store.finishPendingSaves()
        XCTAssertTrue(saved)
        for w in books.prefix(2) {
            let url = try XCTUnwrap(w.sourceURL)
            let record = try ReadingDocumentStore.read(source:url,pdf:Data(contentsOf:url),storage:root)
            XCTAssertEqual(record?.reading?.bookmarks,w.bookmarks)
        }
        store.pressureUntil = ProcessInfo.processInfo.systemUptime + 30
        store.sampleRuntimeMemory(resident:1)
        XCTAssertTrue(store.constrainedMemory)
        for w in books { XCTAssertLessThanOrEqual(w.thumbnails.limitMB,8) }
        store.pressureUntil = 0
        store.sampleRuntimeMemory(resident:1)
        XCTAssertFalse(store.constrainedMemory)
        for w in books { await w.unloadWorker?.value; store.close(w.id) }
    }
}
