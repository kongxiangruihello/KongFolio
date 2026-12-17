import AppKit
import PDFKit
import XCTest
@testable import KongFolio

final class ReaderComparisonTests: XCTestCase {
    @MainActor func testLargeImageDocumentsWithBookmarksAndPendingSearch() async throws {
        guard let directory = ProcessInfo.processInfo.environment["KF_SCAN_DIR"] else { return }
        _ = NSApplication.shared
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temp) }
        for (size,pages) in [(100,487)] {
            let url = URL(fileURLWithPath:directory).appendingPathComponent("scan-\(size).pdf")
            let before = try FileManager.default.attributesOfItem(atPath:url.path)
            let digest = try XCTUnwrap(ShelfFileStatus.digest(url))
            for trial in 1...20 {
                let store = WorkspaceStore(storage:temp.appendingPathComponent("trial-\(trial)"))
                store.bootstrap()
                let window = NSWindow(contentRect:NSRect(x:0,y:0,width:760,height:610),styleMask:[.titled],backing:.buffered,defer:false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                for mode in ["read","bookmark","settled","reopen"] {
                    let start = ProcessInfo.processInfo.systemUptime
                    let w = try XCTUnwrap(store.activeWorkspace)
                    let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
                    XCTAssertTrue(bytes.count >= size * 1_048_576)
                    let folder = store.storage
                    let companion = try await Task.detached { try PreparedReading.read(url,bytes:bytes,storage:folder) }.value
                    w.load([url],prepared:.documents([bytes]),reading:companion)
                    XCTAssertEqual(w.count,pages)
                    let view = DrawingPDFView(frame:window.contentLayoutRect)
                    view.displayMode = .singlePageContinuous
                    view.workspace = w; w.pdfView = view; view.document = w.document
                    window.contentView = view; window.orderFront(nil)
                    w.selectPage(pages-1)
                    view.go(to:try XCTUnwrap(w.document.page(at:pages-1)))
                    window.contentView?.layoutSubtreeIfNeeded()
                    try await Task.sleep(nanoseconds:100_000_000)
                    let open = Int(1000 * (ProcessInfo.processInfo.systemUptime - start))
                    if mode == "bookmark" || mode == "settled" {
                        if mode == "settled" { XCTAssertEqual(w.bookmarks.first?.page,pages-1) }
                        w.bookmarkName = mode
                        w.addBookmark()
                        XCTAssertTrue(w.earlyCompanionSave)
                        w.enqueueDirectSave()
                        if mode == "settled" { try await Task.sleep(nanoseconds:350_000_000) }
                    }
                    if mode == "reopen" {
                        XCTAssertEqual(w.bookmarks.first?.page,pages-1)
                        XCTAssertEqual(w.bookmarks.map(\.label),["bookmark","settled"])

                        let previous = w.bookmarks
                        let original = w.document
                        let startEdit = ReaderCloseSample.now()
                        let first = try XCTUnwrap(previous.first)
                        XCTAssertTrue(w.renameBookmark(first,to:"校订"))
                        w.undo()
                        w.redo()
                        w.undo()
                        XCTAssertEqual(w.bookmarks,previous)
                        XCTAssertTrue(w.document === original)
                        XCTAssertTrue(w.canSaveCompanionOnly)
                        XCTAssertTrue(w.history.allSatisfy { $0.isBookmark })
                        let editMS = ReaderCloseSample.ms(startEdit)
                        print("KFBookmarkEdit trial=\(trial) elapsed_ms=\(editMS)")
                        let prepared = await w.finishPendingSave()
                        XCTAssertTrue(prepared)
                        w.search = "经学";w.startSearch()
                    }
                    let close = ProcessInfo.processInfo.systemUptime
                    w.startCloseSample()
                    let done = await w.finishPendingSave()
                    XCTAssertTrue(done)
                    let saved = ProcessInfo.processInfo.systemUptime
                    store.close(w.id)
                    let elapsed = Int(1000 * (ProcessInfo.processInfo.systemUptime - close))
                    let save = Int(1000 * (saved - close))
                    XCTAssertEqual(w.count,0)
                    XCTAssertNil(view.document)
                    XCTAssertNil(w.searchTask)
                    XCTAssertNotNil(store.readerPerformance.recent.first?.tabMS)
                    print("KFCompare trial=\(trial) save_ms=\(save) mb=\(size) pages=\(pages) mode=\(mode) open_ms=\(open) close_ms=\(elapsed)")
                    XCTAssertTrue(elapsed < 10000)
                    await Task.yield()
                }
            }
            XCTAssertEqual(try ShelfFileStatus.digest(url),digest)
            let after = try FileManager.default.attributesOfItem(atPath:url.path)
            XCTAssertEqual(before[.modificationDate] as? Date,after[.modificationDate] as? Date)
            XCTAssertEqual(before[.systemFileNumber] as? NSNumber,after[.systemFileNumber] as? NSNumber)
        }
    }

    @MainActor func testRepeatedNativeClose() async throws {
        for _ in 1...20 { try await runCitation() }
    }
    @MainActor func runCitation() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KF487-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("史料.pdf")
        var bounds = CGRect(x:0,y:0,width:595,height:842)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data:data))
        let output = try XCTUnwrap(CGContext(consumer:consumer,mediaBox:&bounds,nil))
        for index in 0..<487 {
            output.beginPDFPage(nil)
            output.setFillColor(CGColor(gray:0.3,alpha:1))
            output.fill(CGRect(x:55,y:60,width:100 + CGFloat(index % 300),height:20))
            output.endPDFPage()
        }
        output.closePDF()
        try (data as Data).write(to:file)
        let bytes = try Data(contentsOf:file)
        let w = Workspace(storage:root)
        w.bootstrap()
        w.load([file],prepared:.documents([bytes]))
        XCTAssertEqual(w.count,487)
        let window = NSWindow(contentRect:CGRect(x:0,y:0,width:700,height:550),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = DrawingPDFView(frame:window.contentLayoutRect)
        view.displayMode = .singlePageContinuous
        view.workspace = w
        w.pdfView = view
        view.document = w.document
        window.contentView = view
        window.orderFront(nil)
        w.selectPage(486)
        view.go(to:try XCTUnwrap(w.document.page(at:486)))
        _ = w.readingCitation(page:486,trackVisual:false)
        try await Task.sleep(nanoseconds:100_000_000)
        let start = ProcessInfo.processInfo.systemUptime
        let ready = await w.finishPendingSave()
        XCTAssertTrue(ready)
        XCTAssertTrue(w.closeDocument())
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("KFRepeated native close_ms=\(Int(elapsed * 1000))")
        XCTAssertTrue(elapsed < 5)
        XCTAssertNil(view.document)
        XCTAssertNil(w.pdfView)
        XCTAssertEqual(try Data(contentsOf:file),bytes)
        let saved = try ReadingDocumentStore.read(source:file,pdf:bytes,storage:root)
        XCTAssertNotNil(saved?.readingPageIDs053?[486])
    }
}
