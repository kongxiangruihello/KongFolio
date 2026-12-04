import PDFKit
import SwiftUI
import XCTest
@testable import KongFolio

final class PDFSelectionActionsTests: XCTestCase {
    @MainActor func testQuickExcerptShowsSelectedTextAndEachConsecutiveImage() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root)
        store.bootstrap()
        let workspace = try XCTUnwrap(store.activeWorkspace)
        let quote = "A passage to excerpt"
        let extraQuotes = ["A second passage", "A third passage"]
        let separateQuote = "A separate excerpt"
        workspace.document = try TextImport.render(([quote] + extraQuotes + [separateQuote]).joined(separator: "\n"), markdown:false)
        let page = try XCTUnwrap(workspace.document.page(at:0))
        let window = NSWindow(contentRect:CGRect(x:40,y:40,width:650,height:560),
                              styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = DrawingPDFView(frame:window.contentLayoutRect)
        window.contentView = view
        view.workspace = workspace
        workspace.pdfView = view
        view.document = workspace.document
        view.autoScales = true
        window.orderFront(nil)
        view.go(to:page)
        view.layoutDocumentView()

        workspace.showAnnotationBar = true
        store.closeRightReadingPanel()
        let selected = try XCTUnwrap(workspace.document.findString(quote, withOptions: []).first)
        view.setCurrentSelection(selected,animate:false)
        workspace.togglePDFExcerptTools()
        XCTAssertTrue(workspace.showsPDFExcerptTools)
        XCTAssertNil(store.readingRecordID)
        workspace.choosePDFTextExcerpt()
        XCTAssertFalse(workspace.showsPDFExcerptTools)
        XCTAssertNil(store.readingRecordID)
        workspace.savePDFTextExcerpt(selected)
        let text = try XCTUnwrap(store.journal.record(store.readingRecordID))
        XCTAssertEqual(text.quote,quote)
        XCTAssertTrue(store.rightReadingPanelVisible)
        XCTAssertEqual(store.readingDeskSection,.excerpts)
        XCTAssertEqual(store.readingExcerptFeedback?.recordID,text.id)
        XCTAssertEqual(store.readingExcerptFeedback?.opensEditor,true)
        XCTAssertEqual(store.readingExcerptFeedback?.selectionWorkspaceID, workspace.id)
        XCTAssertFalse(workspace.showAnnotationBar)

        store.closeRightReadingPanel()
        view.setCurrentSelection(selected, animate: false)
        workspace.togglePDFExcerptTools()
        workspace.choosePDFImageExcerpt()
        XCTAssertFalse(workspace.showsPDFExcerptTools)
        XCTAssertEqual(workspace.tool,.region)
        XCTAssertNil(view.currentSelection?.string)
        func mouse(_ kind: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            let location = view.convert(view.convert(point,from:page),to:nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with:kind,location:location,modifierFlags:[],
                                                    timestamp:1,windowNumber:window.windowNumber,
                                                    context:nil,eventNumber:0,clickCount:1,pressure:1))
        }
        let bounds = page.bounds(for:.cropBox)
        func dragImage(at x: CGFloat) throws {
            let start = CGPoint(x:bounds.minX+bounds.width*x,y:bounds.midY)
            let end = CGPoint(x:start.x+80,y:start.y+80)
            view.mouseDown(with:try mouse(.leftMouseDown,at:start))
            view.mouseDragged(with:try mouse(.leftMouseDragged,at:end))
            view.mouseUp(with:try mouse(.leftMouseUp,at:end))
        }
        try dragImage(at: 0.2)
        view.beginAddingImageExcerptSelections()
        try dragImage(at: 0.5)
        XCTAssertEqual(store.journal.state.records.count, 1)
        view.saveImageExcerptSelections()
        let image = try XCTUnwrap(store.journal.record(store.readingRecordID))
        XCTAssertEqual(image.kind,.image)
        XCTAssertNotNil(image.imageAsset)
        XCTAssertEqual(image.extras?.regions?.count, 1)
        XCTAssertEqual(image.citations.count, 2)
        XCTAssertEqual(store.journal.state.records.count, 2)
        XCTAssertTrue(store.rightReadingPanelVisible)
        XCTAssertEqual(store.readingDeskSection,.excerpts)
        XCTAssertEqual(store.readingExcerptFeedback?.recordID,image.id)
        XCTAssertEqual(store.readingExcerptFeedback?.opensEditor,true)
        XCTAssertEqual(store.readingExcerptFeedback?.selectionWorkspaceID, workspace.id)
        XCTAssertEqual(workspace.tool,.select)

        let imageID = try XCTUnwrap(store.readingRecordID)
        let recordCount = store.journal.state.records.count
        store.togglePDFExcerptAppend(imageID)
        XCTAssertEqual(workspace.pdfExcerptAppendTarget, imageID)
        XCTAssertNil(store.readingExcerptFeedback?.selectionWorkspaceID)
        try dragImage(at: 0.3)
        try dragImage(at: 0.4)
        XCTAssertEqual(store.readingRecordID, imageID)
        XCTAssertNil(store.readingExcerptFeedback?.selectionWorkspaceID)
        XCTAssertEqual(store.journal.record(imageID)?.extras?.regions?.count, 3)
        XCTAssertEqual(store.journal.state.records.count, recordCount)
        store.togglePDFExcerptAppend(imageID)
        XCTAssertNil(workspace.pdfExcerptAppendTarget)
        XCTAssertEqual(workspace.tool, .select)

        workspace.togglePDFExcerptTools()
        workspace.choosePDFTextExcerpt()
        XCTAssertTrue(workspace.awaitsPDFExcerptText)
        XCTAssertFalse(workspace.showsPDFExcerptTools)
        let separateSelection = try XCTUnwrap(workspace.document.findString(separateQuote, withOptions: []).first)
        view.setCurrentSelection(separateSelection, animate: false)
        view.finishTextSelection()
        XCTAssertTrue(workspace.awaitsPDFExcerptText)
        XCTAssertEqual(store.readingRecordID, imageID)
        workspace.savePDFTextExcerpt(separateSelection)
        XCTAssertFalse(workspace.awaitsPDFExcerptText)
        XCTAssertEqual(store.journal.record(store.readingRecordID)?.quote, separateQuote)

        let newerTextID = try XCTUnwrap(store.readingRecordID)
        XCTAssertNotEqual(newerTextID, text.id)
        store.revealCapturedExcerpt(text, message: "已打开摘录")
        XCTAssertNil(store.readingExcerptFeedback?.selectionWorkspaceID)
        store.togglePDFExcerptAppend(text.id)
        for extra in extraQuotes {
            let selection = try XCTUnwrap(workspace.document.findString(extra, withOptions: []).first)
            view.setCurrentSelection(selection, animate: false)
            view.finishTextSelection()
            XCTAssertEqual(store.readingRecordID, text.id)
            XCTAssertNil(store.readingExcerptFeedback?.selectionWorkspaceID)
            XCTAssertTrue(workspace.awaitsPDFExcerptText)
        }
        XCTAssertEqual(store.journal.record(text.id)?.textExcerptSegments.map(\.text), [quote] + extraQuotes)
        XCTAssertEqual(store.journal.record(newerTextID)?.quote, separateQuote)
        store.closeRightReadingPanel()
        XCTAssertFalse(workspace.awaitsPDFExcerptText)
        XCTAssertNil(workspace.pdfExcerptAppendTarget)
        XCTAssertTrue(page.annotations.isEmpty)
    }

    @MainActor func testAdditionalTextSelectionsSaveTogetherAcrossPages() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(storage: root)
        store.bootstrap()
        let workspace = try XCTUnwrap(store.activeWorkspace)
        let firstText = "First selected paragraph"
        let secondText = "Second selected paragraph"
        workspace.document = try TextImport.render(firstText, markdown: false)
        let secondDocument = try TextImport.render(secondText, markdown: false)
        let secondPage = try XCTUnwrap(secondDocument.page(at: 0)?.copy() as? PDFPage)
        workspace.document.insert(secondPage, at: 1)
        let view = DrawingPDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 500))
        view.workspace = workspace
        workspace.pdfView = view
        view.document = workspace.document
        let first = try XCTUnwrap(workspace.document.findString(firstText, withOptions: []).first)
        let second = try XCTUnwrap(workspace.document.findString(secondText, withOptions: []).first)

        view.setCurrentSelection(first, animate: false)
        workspace.choosePDFTextExcerpt()
        XCTAssertTrue(workspace.awaitsPDFExcerptText)
        XCTAssertTrue(store.journal.state.records.isEmpty)
        view.beginAddingExcerptSelection(first)
        view.setCurrentSelection(second, animate: false)
        view.finishTextSelection()
        XCTAssertTrue(store.journal.state.records.isEmpty)
        view.cancelExcerptSelections()
        view.saveExcerptSelections()
        XCTAssertTrue(store.journal.state.records.isEmpty)

        view.beginAddingExcerptSelection(first)
        view.setCurrentSelection(second, animate: false)
        view.finishTextSelection()
        view.setCurrentSelection(second, animate: false)
        view.finishTextSelection()
        view.saveExcerptSelections()
        XCTAssertEqual(store.journal.state.records.count, 1)
        let record = try XCTUnwrap(store.journal.record(store.readingRecordID))
        XCTAssertEqual(record.textExcerptSegments.map(\.text), [firstText, secondText])
        XCTAssertEqual(record.textExcerptSegments.map { $0.sources(in: record).map(\.source.page) }, [[0], [1]])
        XCTAssertTrue(first.pages.allSatisfy { $0.annotations.isEmpty })
        XCTAssertTrue(second.pages.allSatisfy { $0.annotations.isEmpty })
        XCTAssertEqual(store.readingExcerptFeedback?.selectionWorkspaceID, workspace.id)
        XCTAssertTrue(store.undoCapturedExcerpt(record.id))
        XCTAssertTrue(store.journal.state.records.isEmpty)
    }

    @MainActor func testSearchHighlightsOnlyTheHitAndCitationCopyKeepsPlainCopySeparate() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = Workspace(storage: root)
        let quote = "exact keyword"
        workspace.document = try TextImport.render("Before " + quote + " after", markdown: false)
        workspace.bibliography.title = "Citation source"
        let page = try XCTUnwrap(workspace.document.page(at: 0))
        let pageText = try XCTUnwrap(page.string) as NSString
        let range = pageText.range(of: quote)
        XCTAssertNotEqual(range.location, NSNotFound)
        let selected = try XCTUnwrap(page.selection(for: range))
        let otherDocument = try TextImport.render("Second page match", markdown: false)
        let secondPage = try XCTUnwrap(otherDocument.page(at: 0))
        workspace.document.insert(secondPage, at: 1)
        let secondRange = (try XCTUnwrap(secondPage.string) as NSString).range(of: "match")
        XCTAssertNotEqual(secondRange.location, NSNotFound)
        let first = SearchHit(page: 0, range: range, snippet: quote)
        let second = SearchHit(page: 1, range: secondRange, snippet: "match")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 650, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = DrawingPDFView(frame: window.contentLayoutRect)
        window.contentView = view
        view.workspace = workspace
        view.document = workspace.document
        workspace.pdfView = view
        window.orderFront(nil)
        view.layoutDocumentView()
        workspace.searchResults = [first, second]

        workspace.goToSearch(first)
        XCTAssertEqual(view.searchHighlightRects, [selected.bounds(for: page)])
        XCTAssertNil(view.currentSelection?.string)
        workspace.goToSearch(second)
        XCTAssertEqual(view.currentPage, secondPage)
        XCTAssertEqual(view.searchHighlightRects, [try XCTUnwrap(secondPage.selection(for: secondRange)).bounds(for: secondPage)])
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertTrue(secondPage.annotations.isEmpty)
        workspace.resetPDFSearch()
        XCTAssertTrue(view.searchHighlightRects.isEmpty)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.setCurrentSelection(selected, animate: false)
        XCTAssertTrue(workspace.copyPDFSelection(selected, as: .citation, pasteboard: pasteboard))
        let citation = try XCTUnwrap(pasteboard.string(forType: .string))
        XCTAssertTrue(citation.hasPrefix(quote))
        XCTAssertTrue(citation.contains("Citation source"))
        XCTAssertTrue(citation.contains("1"))
        workspace.copyInReadingOrder(pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), quote)
    }

    @MainActor func testSelectionActionsFitRegularAndNarrowPDFPanes() throws {
        _ = NSApplication.shared
        for compact in [false,true] {
            for editable in [false,true] {
                let actions = PDFSelectionActions(editable:editable,compact:compact,excerpt:{},addSelection:{},note:{},copy:{},mark:{_,_,_ in})
                let host = NSHostingView(rootView:actions)
                XCTAssertGreaterThan(host.fittingSize.height,40)
                XCTAssertLessThanOrEqual(host.fittingSize.width,compact ? 230 : 340)
            }
        }
    }
}
