import AppKit
import PDFKit
import XCTest
@testable import KongFolio

final class ReaderVolumeUITests: XCTestCase {
    @MainActor func testLargeImageDocumentsWithBookmarksAndPendingSearch() async throws {
        guard let directory = ProcessInfo.processInfo.environment["KF_SCAN_DIR"] else { return }
        _ = NSApplication.shared
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temp) }
        for (size,pages) in [(100,487),(300,500),(500,1000)] {
            let url = URL(fileURLWithPath:directory).appendingPathComponent("scan-\(size).pdf")
            let before = try FileManager.default.attributesOfItem(atPath:url.path)
            let digest = try XCTUnwrap(ShelfFileStatus.digest(url))
            let store = WorkspaceStore(storage:temp.appendingPathComponent("scan-\(size)"))
            store.bootstrap()
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:760,height:610),styleMask:[.titled],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            for mode in ["read","bookmark","reopen"] {
                let start = ReaderCloseSample.now()
                let w = try XCTUnwrap(store.activeWorkspace)
                let (bytes,baseline) = try await Task.detached { try ImportServices.checkedPDF(url) }.value
                XCTAssertTrue(bytes.count >= size * 1_048_576)
                let folder = store.storage
                let companion = try await Task.detached { try PreparedReading.read(url,bytes:bytes,storage:folder,verified:baseline) }.value
                w.load([url],prepared:.documents([bytes]),reading:companion)
                XCTAssertEqual(w.count,pages)
                let view = DrawingPDFView(frame:window.contentLayoutRect)
                view.displayMode = .singlePageContinuous
                view.workspace = w; w.pdfView = view; view.document = w.document
                window.contentView = view; window.orderFront(nil)
                w.selectPage(pages-1)
                view.go(to:try XCTUnwrap(w.document.page(at:pages-1)))
                window.contentView?.layoutSubtreeIfNeeded()
                let open = ReaderCloseSample.ms(start)
                let image = try await w.renderThumbnail(pages-1)
                XCTAssertTrue(image.height > 0)
                if mode == "bookmark" { w.bookmarkName = "末页"; w.addBookmark() }
                if mode == "reopen" {
                    XCTAssertEqual(w.bookmarks.first?.page,pages-1)
                    w.search = "经学";w.startSearch()
                }
                let close = ReaderCloseSample.now()
                w.startCloseSample()
                let done = await w.finishPendingSave()
                XCTAssertTrue(done)
                store.close(w.id)
                let elapsed = ReaderCloseSample.ms(close)
                XCTAssertEqual(w.count,0)
                XCTAssertNil(view.document)
                XCTAssertNil(w.pageRenderer)
                XCTAssertNil(w.searchTask)
                XCTAssertNotNil(store.readerPerformance.recent.first)
                print("KFVolume mb=\(size) pages=\(pages) mode=\(mode) open_ms=\(open) close_ms=\(elapsed)")
                XCTAssertTrue(elapsed < 10000)
                await Task.yield()
            }
            XCTAssertEqual(try ShelfFileStatus.digest(url),digest)
            let after = try FileManager.default.attributesOfItem(atPath:url.path)
            XCTAssertEqual(before[.modificationDate] as? Date,after[.modificationDate] as? Date)
            XCTAssertEqual(before[.systemFileNumber] as? NSNumber,after[.systemFileNumber] as? NSNumber)
        }
    }
}
