import AppKit
import PDFKit
import XCTest
@testable import KongFolio

final class ReaderOpeningUITests: XCTestCase {
    @MainActor func testOpen427PageTextAndImageFiles() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["KF_SCAN_DIR"], let previous = env["KF_PREVIOUS_PROBE"] else { return }
        _ = NSApplication.shared
        let old = URL(fileURLWithPath:previous)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root)
        store.bootstrap()
        let window = NSWindow(contentRect:CGRect(x:0,y:0,width:740,height:600),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for kind in ["text","image"] {
            let file = URL(fileURLWithPath:dir).appendingPathComponent("open-" + kind + ".pdf")
            let original = try XCTUnwrap(ShelfFileStatus.digest(file))
            for trial in 1...3 {
                PDFCheckCache.shared.clear()
                // Alternate to avoid systematically favoring the second process on a warm file cache.
                let order = trial == 2 ? ["first","repeat","previous"] : ["previous","first","repeat"]
                for mode in order {
                    if mode == "previous" {
                        let duration = try await Task.detached { () throws -> Int in
                            let start = ReaderCloseSample.now()
                            let result = try PDFImportProbe053.inspect(file,helper:old)
                            let data = try Data(contentsOf:file,options:.mappedIfSafe)
                            let baseline = try FileBaseline.capture(file,data:data)
                            guard result.pages == 427, result.digest == baseline.digest else { throw FolioError(message:"旧版检查不一致") }
                            return ReaderCloseSample.ms(start)
                        }.value
                        print("KFOpen427 kind=\(kind) mode=previous trial=\(trial) verify_ms=\(duration) ready_ms=0 layout_ms=0")
                        continue
                    }
                    let w = try XCTUnwrap(store.activeWorkspace)
                    let start = ReaderCloseSample.now()
                    w.load([file])
                    while w.busy && ReaderCloseSample.ms(start) < 65000 {
                        try await Task.sleep(nanoseconds:5_000_000)
                    }
                    XCTAssertFalse(w.busy)
                    XCTAssertEqual(w.count,427)
                    let sample = try XCTUnwrap(store.readerPerformance.openings.first)
                    XCTAssertEqual(sample.reused,mode == "repeat")
                    let view = DrawingPDFView(frame:window.contentLayoutRect)
                    view.workspace = w
                    w.pdfView = view
                    view.displayMode = .singlePageContinuous
                    view.autoScales = true
                    view.document = w.document
                    window.contentView = view
                    window.orderFront(nil)
                    view.needsLayout = true
                    view.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    XCTAssertNotNil(view.currentPage)
                    let elapsed = ReaderCloseSample.ms(start)
                    print("KFOpen427 kind=\(kind) mode=\(mode) trial=\(trial) verify_ms=\(sample.fileMS + sample.checkMS) ready_ms=\(sample.readyMS) layout_ms=\(elapsed)")
                    if kind == "text" {
                        XCTAssertTrue(w.document.page(at:426)?.string?.contains("page 427") == true)
                    }
                    let saved = await w.finishPendingSave()
                    XCTAssertTrue(saved)
                    store.close(w.id)
                    XCTAssertEqual(w.count,0)
                    XCTAssertNil(view.document)
                    window.contentView = nil
                    await Task.yield()
                }
            }
            XCTAssertEqual(try ShelfFileStatus.digest(file),original)
        }
    }
}
