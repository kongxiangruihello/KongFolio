import AppKit
import PDFKit
import XCTest
@testable import KongFolio

final class PDFInlineCommentInteractionTests: XCTestCase {
    @MainActor func testResizeEdgesKeepOppositeSidesAndRespectLimits() {
        let original = CGRect(x: 100, y: 100, width: 200, height: 110)
        let area = CGRect(x: 10, y: 20, width: 420, height: 300)
        for op in PDFCommentDragHandle.Operation.allCases where op != .move {
            let delta = CGPoint(x: op.leftEdge ? -500 : 500, y: op.bottomEdge ? -500 : 500)
            let expanded = op.resized(original, by: delta, in: area, minimum: CGSize(width: 106, height: 60),
                                      maximum: CGSize(width: 1200, height: 1200))
            XCTAssertEqual(expanded.minX, op.leftEdge ? area.minX : original.minX)
            XCTAssertEqual(expanded.maxX, op.rightEdge ? area.maxX : original.maxX)
            XCTAssertEqual(expanded.minY, op.bottomEdge ? area.minY : original.minY)
            XCTAssertEqual(expanded.maxY, op.topEdge ? area.maxY : original.maxY)
            let small = op.resized(original, by: CGPoint(x: -delta.x, y: -delta.y), in: area,
                                   minimum: CGSize(width: 106, height: 60), maximum: area.size)
            XCTAssertEqual(small.width, op.horizontal ? 106 : original.width)
            XCTAssertEqual(small.height, op.vertical ? 60 : original.height)
        }
    }

    @MainActor func testSingleClickOpensCommentAndEditToolCanStillDragIt() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = Workspace(storage: root)
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 500, height: 500), for: .mediaBox)
        workspace.document.insert(page, at: 0)
        let anchor = CGRect(x: 70, y: 275, width: 32, height: 14)
        XCTAssertTrue(workspace.saveInlineComment("评论", page: page, anchor: anchor))
        let card = try XCTUnwrap(page.annotations.first)
        let window = NSWindow(contentRect: CGRect(x: 40, y: 40, width: 650, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = DrawingPDFView(frame: window.contentLayoutRect)
        window.contentView = view
        view.document = workspace.document
        view.workspace = workspace
        workspace.pdfView = view
        view.autoScales = true
        window.orderFront(nil)
        view.go(to: page)
        view.layoutDocumentView()
        defer { view.dismissCommentEditor(); window.close() }

        let center = CGPoint(x: card.bounds.midX, y: card.bounds.midY)
        let position = view.convert(view.convert(center, from: page), to: nil)
        func mouse(_ kind: NSEvent.EventType, at location: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                                            timestamp: 1, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try mouse(.leftMouseDown, at: position))
        XCTAssertNil(view.commentEditor)
        view.mouseUp(with: try mouse(.leftMouseUp, at: position))
        let selected = try XCTUnwrap(view.commentEditor)
        XCTAssertTrue(selected.boxSelected)
        XCTAssertTrue(window.firstResponder === selected)
        let before = selected.frame
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift],
            timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 124))
        selected.keyDown(with: key)
        XCTAssertEqual(selected.frame.minX, before.minX + 10, accuracy: 1)
        selected.mouseDown(with: try mouse(.leftMouseDown, at: position))
        selected.mouseUp(with: try mouse(.leftMouseUp, at: position))
        XCTAssertFalse(selected.boxSelected)
        XCTAssertTrue(window.firstResponder === selected.textView)
        view.dismissCommentEditor()

        workspace.selectTool(.edit)
        view.mouseDown(with: try mouse(.leftMouseDown, at: position))
        view.mouseUp(with: try mouse(.leftMouseUp, at: position))
        XCTAssertNotNil(view.commentEditor)
        view.dismissCommentEditor()

        let origin = card.bounds.origin
        let destination = CGPoint(x: position.x + 24, y: position.y + 10)
        view.mouseDown(with: try mouse(.leftMouseDown, at: position))
        view.mouseDragged(with: try mouse(.leftMouseDragged, at: destination))
        view.mouseUp(with: try mouse(.leftMouseUp, at: destination))
        XCTAssertNil(view.commentEditor)
        XCTAssertNotEqual(card.bounds.origin, origin)

        workspace.selectTool(.note)
        let newPosition = view.convert(view.convert(CGPoint(x: 90, y: 130), from: page), to: nil)
        view.mouseDown(with: try mouse(.leftMouseDown, at: newPosition))
        view.mouseUp(with: try mouse(.leftMouseUp, at: newPosition))
        let input = try XCTUnwrap(view.commentEditor)
        XCTAssertTrue(input.superview === view)
        XCTAssertTrue(window.firstResponder === input.textView)
        XCTAssertEqual(page.annotations.count, 1)

        input.textView.insertText("就地输入的评论", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(input.draft.hasText)
        XCTAssertTrue(input.draft.fitWidthWhileTyping)
        XCTAssertLessThan(input.draft.style.width, 148)
        XCTAssertEqual(input.draft.style.backgroundColor, 0xFFFFFF)
        XCTAssertEqual(try XCTUnwrap(input.textView.font).pointSize,
                       CGFloat(input.draft.style.fontSize) * view.scaleFactor, accuracy: 0.01)
        input.draft.style.textColor = 0x254E9E
        input.draft.style.alignment = .center
        XCTAssertEqual(input.textView.alignment, .center)

        func drag(_ handle: PDFCommentDragHandle, x: CGFloat, y: CGFloat) throws {
            view.layoutSubtreeIfNeeded()
            let start = handle.convert(CGPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            let end = CGPoint(x: start.x + x, y: start.y + y)
            handle.mouseDown(with: try mouse(.leftMouseDown, at: start))
            handle.mouseDragged(with: try mouse(.leftMouseDragged, at: end))
            handle.mouseUp(with: try mouse(.leftMouseUp, at: end))
        }

        XCTAssertEqual(input.resizeHandles.count, 8)
        XCTAssertEqual(input.draft.style.frame, PDFCommentStyle.Frame.none)
        view.layoutSubtreeIfNeeded()
        for handle in input.resizeHandles {
            let point = CGPoint(x: handle.frame.midX, y: handle.frame.midY)
            XCTAssertTrue(input.hitTest(input.convert(point, to: view)) === handle)
        }
        let first = input.frame
        try drag(input.leftHandle, x: -16, y: 12)
        XCTAssertTrue(input.draft.style.automaticHeight)
        XCTAssertEqual(input.frame.maxX, first.maxX, accuracy: 1)
        XCTAssertGreaterThan(input.frame.width, first.width)
        XCTAssertFalse(input.draft.fitWidthWhileTyping)
        try drag(input.topHandle, x: 30, y: 18)
        XCTAssertFalse(input.draft.style.automaticHeight)
        XCTAssertEqual(input.frame.minY, first.minY, accuracy: 1)
        input.topHandle.fitHeight?()
        XCTAssertTrue(input.draft.style.automaticHeight)
        let start = input.frame
        try drag(input.moveHandle, x: -25, y: 40)
        let moved = input.frame
        XCTAssertLessThan(moved.minX, start.minX)
        XCTAssertGreaterThan(moved.maxY, start.maxY)
        XCTAssertTrue(input.draft.style.automaticHeight)
        try drag(input.resizeHandle, x: 40, y: -32)
        XCTAssertGreaterThan(input.frame.width, moved.width)
        XCTAssertGreaterThan(input.frame.height, moved.height)
        XCTAssertFalse(input.draft.style.automaticHeight)
        let resized = view.convert(input.frame, to: page)

        XCTAssertTrue(view.commitCommentEditor())
        XCTAssertNil(view.commentEditor)
        let added = try XCTUnwrap(page.annotations.first { $0 !== card })
        XCTAssertEqual(added.contents, "就地输入的评论")
        XCTAssertEqual(workspace.commentRevision?.after, workspace.revision)
        view.placeCommentText()
        let surface = try XCTUnwrap(view.commentSurfaces.first { $0.annotation === added })
        XCTAssertNil(surface.hitTest(surface.frame.origin))
        XCTAssertEqual(surface.frame, view.convert(added.bounds, from: page))
        let bitmap = try XCTUnwrap(surface.bitmapImageRepForCachingDisplay(in: surface.bounds))
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        var inkPixels = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.blueComponent - color.redComponent > 0.1 { inkPixels += 1 }
            }
        }
        XCTAssertGreaterThan(inkPixels, 10, "The saved comment must draw text, not just its background")
        let version = workspace.revision
        XCTAssertTrue(workspace.saveInlineComment("就地输入的评论", page: page, anchor: anchor, existing: added))
        XCTAssertEqual(workspace.revision, version)
        XCTAssertEqual(PDFInlineComment.style(of: added).textColor, 0x254E9E)
        XCTAssertEqual(added.bounds.minX, resized.minX, accuracy: 1)
        XCTAssertEqual(added.bounds.maxY, resized.maxY, accuracy: 1)
        XCTAssertEqual(added.bounds.width, resized.width, accuracy: 1)
        XCTAssertEqual(added.bounds.height, resized.height, accuracy: 1)

        let savedPosition = view.convert(view.convert(CGPoint(x: added.bounds.midX, y: added.bounds.midY), from: page), to: nil)
        view.mouseDown(with: try mouse(.leftMouseDown, at: savedPosition))
        view.mouseUp(with: try mouse(.leftMouseUp, at: savedPosition))
        let reopened = try XCTUnwrap(view.commentEditor)
        let priorBounds = added.bounds
        try drag(reopened.moveHandle, x: 26, y: -17)
        XCTAssertTrue(view.commitCommentEditor())
        XCTAssertNotEqual(added.bounds.origin, priorBounds.origin)
        XCTAssertEqual(added.bounds.size, priorBounds.size)
        XCTAssertEqual(added.contents, "就地输入的评论")

        let blankPosition = view.convert(view.convert(CGPoint(x: 75, y: 360), from: page), to: nil)
        view.mouseDown(with: try mouse(.leftMouseDown, at: blankPosition))
        let end = view.convert(view.convert(CGPoint(x: 245, y: 446), from: page), to: nil)
        view.mouseDragged(with: try mouse(.leftMouseDragged, at: end))
        let drawn = try XCTUnwrap(view.commentEditor)
        view.mouseUp(with: try mouse(.leftMouseUp, at: end))
        XCTAssertTrue(window.firstResponder === drawn.textView)
        XCTAssertEqual(drawn.draft.style.width, 170)
        XCTAssertEqual(drawn.draft.style.height, 86)
        XCTAssertFalse(drawn.draft.style.automaticHeight)
        drawn.textView.insertText("拖出评论框", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(view.commitCommentEditor())
        let drawnCard = try XCTUnwrap(page.annotations.first { $0.contents == "拖出评论框" })
        XCTAssertEqual(drawnCard.bounds.minX, 75, accuracy: 1)
        XCTAssertEqual(drawnCard.bounds.minY, 360, accuracy: 1)
        XCTAssertEqual(drawnCard.bounds.size, CGSize(width: 170, height: 86))
        workspace.selectTool(.select)
        let centerPoint = view.convert(view.convert(CGPoint(x: 160, y: 400), from: page), to: nil)
        let shifted = CGPoint(x: centerPoint.x + 20, y: centerPoint.y)
        view.mouseDown(with: try mouse(.leftMouseDown, at: centerPoint))
        view.mouseDragged(with: try mouse(.leftMouseDragged, at: shifted))
        view.mouseUp(with: try mouse(.leftMouseUp, at: shifted))
        XCTAssertGreaterThan(drawnCard.bounds.minX, 75)
        XCTAssertNil(view.commentEditor)
        XCTAssertEqual(page.annotations.count, 3)
    }
}
