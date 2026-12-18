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
        for kind in ["text","image","mixed"] {
            let file = URL(fileURLWithPath:dir).appendingPathComponent("open-" + kind + ".pdf")
            let original = try XCTUnwrap(ShelfFileStatus.digest(file))
            if kind == "mixed" {
                let bytes = try Data(contentsOf:file,options:.mappedIfSafe)
                let marks = (0..<427).map { PageBookmark(page:$0,label:"卷次 \($0)") }
                var archive = ProjectArchive(reading:ReadingState(bookmarks:marks), sourcePath:file.path, pdf:bytes,
                    title:"综合样本", selection:0,selectedPages:[0],mode:.document,recipes:[:],drafts:[:],dirty:false,projectPath:nil)
                let line = RecognizedLine(text:"经学史研究资料",box:CGRect(x:0,y:0,width:1,height:1))
                archive.ocrRegions = Dictionary(uniqueKeysWithValues:(0..<427).map { ($0,Array(repeating:line,count:58)) })
                archive.ocrOriginals = [0:Data(repeating:1,count:32*1_048_576)]
                try ReadingDocumentStore.write(archive,source:file,storage:root)
            }
            for trial in 1...3 {
                PDFCheckCache.shared.clear()
                // Alternate to avoid systematically favoring the second process on a warm file cache.
                let order = trial == 2 ? ["first","repeat","previous"] : ["previous","first","repeat"]
                for mode in order {
                    ReadingDocumentStore.evictOCR()
                    if mode == "previous" {
                        let duration = try await Task.detached { () throws -> (Int,Int) in
                            let start = ReaderCloseSample.now()
                            let data = try Data(contentsOf:file,options:.mappedIfSafe)
                            let baseline = try FileBaseline.capture(file,data:data)
                            let result = try PDFImportProbe053.inspect(file,helper:old)
                            guard result.pages == 427, result.digest == baseline.digest else { throw FolioError(message:"旧版检查不一致") }
                            let verify = ReaderCloseSample.ms(start)
                            let prior = try PreparedReading.read(file,bytes:data,storage:root,verified:baseline)
                            guard prior.warning == nil else { throw FolioError(message:"旧版阅读资料检查失败") }
                            return (verify,ReaderCloseSample.ms(start))
                        }.value
                        print("KFOpen427 kind=\(kind) mode=previous trial=\(trial) verify_ms=\(duration.0) ready_ms=0 layout_ms=0 work_ms=\(duration.1) preview_ms=0")
                        continue
                    }
                    let w = try XCTUnwrap(store.activeWorkspace)
                    let start = ReaderCloseSample.now()
                    if kind == "mixed" {
                        try store.openLibraryBook(LibraryBook(path:file.path,title:"综合样本"),resolvedFile:file)
                        XCTAssertTrue(w === store.activeWorkspace)
                        XCTAssertNil(w.fileBaseline)
                    } else { w.load([file]) }
                    while w.busy && ReaderCloseSample.ms(start) < 65000 {
                        try await Task.sleep(nanoseconds:5_000_000)
                    }
                    XCTAssertFalse(w.busy)
                    XCTAssertEqual(w.count,427)
                    let sample = try XCTUnwrap(store.readerPerformance.openings.first)
                    XCTAssertEqual(sample.reused,mode == "repeat")
                    XCTAssertNil(w.openingPreview)
                    if kind == "mixed" {
                        XCTAssertEqual(w.bookmarks.count,427)
                        XCTAssertEqual(w.ocrRegions[426]?.count,58)
                        XCTAssertEqual(w.ocrOriginals[0]?.count,32*1_048_576)
                        XCTAssertEqual(w.fileBaseline?.digest,original)
                    }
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
                    print("KFOpen427 kind=\(kind) mode=\(mode) trial=\(trial) verify_ms=\(sample.fileMS + sample.checkMS) ready_ms=\(sample.readyMS) layout_ms=\(elapsed) work_ms=\(sample.fileMS + sample.checkMS + sample.recordsMS) preview_ms=\(sample.previewMS ?? 0)")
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
