import AppKit
import PDFKit
import XCTest
@testable import KongFolio

final class ReaderCloseUITests: XCTestCase {
    @MainActor func testCloseNative487PageReaderWithCitation() async throws {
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
        print("KF487 native close_ms=\(Int(elapsed * 1000))")
        XCTAssertTrue(elapsed < 5)
        XCTAssertNil(view.document)
        XCTAssertNil(w.pdfView)
        XCTAssertEqual(try Data(contentsOf:file),bytes)
        let saved = try ReadingDocumentStore.read(source:file,pdf:bytes,storage:root)
        XCTAssertNotNil(saved?.readingPageIDs053?[486])
    }
}
