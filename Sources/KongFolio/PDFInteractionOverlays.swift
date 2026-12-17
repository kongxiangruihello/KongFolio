import SwiftUI
import PDFKit

/// The signature as it will be stamped: drag to move, drag the corner to resize (the aspect ratio is kept).
final class SignaturePlacementView: NSView {
    let aspect: CGFloat
    private let image: CGImage
    private var dragging = false
    private var resizing = false
    private var lastPoint = CGPoint.zero

    init(image: CGImage) {
        self.image = image
        aspect = CGFloat(image.width) / max(1, CGFloat(image.height))
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private var handle: CGRect { CGRect(x: bounds.maxX - 18, y: 0, width: 18, height: 18) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.systemBlue.withAlphaComponent(0.08).cgColor)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        context.setStrokeColor(NSColor.systemBlue.cgColor)
        context.setLineWidth(1.5)
        context.setLineDash(phase: 0, lengths: [5, 3])
        context.stroke(bounds.insetBy(dx: 0.75, dy: 0.75))
        context.setLineDash(phase: 0, lengths: [])
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(handle)
    }

    override func resetCursorRects() {
        addCursorRect(handle, cursor: .crosshair)
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        resizing = handle.contains(local)
        dragging = !resizing
        lastPoint = superview?.convert(event.locationInWindow, from: nil) ?? .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        let point = superview.convert(event.locationInWindow, from: nil)
        if resizing {
            let width = min(max(40, point.x - frame.minX), superview.bounds.width)
            let height = width / aspect
            frame = CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
        } else if dragging {
            frame = frame.offsetBy(dx: point.x - lastPoint.x, dy: point.y - lastPoint.y)
        }
        lastPoint = point
        window?.invalidateCursorRects(for: self)
    }

    override func mouseUp(with event: NSEvent) {
        dragging = false; resizing = false
        if let pdfView = superview as? DrawingPDFView {
            pdfView.workspace?.updatePageImageSize()
            if event.clickCount == 2 { pdfView.workspace?.confirmSignaturePlacement() }
        }
    }
}


final class ReadingSourceOverlay: NSView {
    weak var pdfView: PDFView?
    weak var page: PDFPage?
    let rects: [CGRect]
    let color: NSColor

    init(pdfView:PDFView,page:PDFPage,rects:[CGRect],color:NSColor) {
        self.pdfView = pdfView
        self.page = page
        self.rects = rects
        self.color = color
        super.init(frame:pdfView.bounds)
        autoresizingMask = [.width,.height]
    }

    required init?(coder:NSCoder) { nil }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect:NSRect) {
        guard let pdfView, let page, pdfView.document === page.document else { return }
        color.withAlphaComponent(0.23).setFill()
        color.withAlphaComponent(0.8).setStroke()
        let crop = page.bounds(for:.cropBox)
        for rect in rects {
            let clipped = rect.intersection(crop)
            guard !clipped.isEmpty else { continue }
            let frame = pdfView.convert(clipped,from:page)
            guard frame.intersects(dirtyRect) else { continue }
            let path = NSBezierPath(roundedRect:frame,xRadius:2,yRadius:2)
            path.lineWidth = 1.5
            path.fill()
            path.stroke()
        }
    }
}

/// A live stroke is painted above PDFKit. PDF page contents change once, on mouse-up.
@MainActor final class StrokePreviewView: NSView {
    weak var pdfView: PDFView?
    weak var page: PDFPage?
    var annotation: PDFAnnotation?
    init(pdfView: PDFView) { self.pdfView = pdfView; super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView, let page, let annotation, let context = NSGraphicsContext.current?.cgContext else { return }
        let origin = convert(pdfView.convert(CGPoint.zero, from: page), from: pdfView)
        let x = convert(pdfView.convert(CGPoint(x: 1, y: 0), from: page), from: pdfView)
        let y = convert(pdfView.convert(CGPoint(x: 0, y: 1), from: page), from: pdfView)
        context.saveGState()
        context.concatenate(CGAffineTransform(a: x.x-origin.x, b: x.y-origin.y, c: y.x-origin.x, d: y.y-origin.y, tx: origin.x, ty: origin.y))
        context.clip(to: page.bounds(for: .cropBox))
        annotation.draw(with: .cropBox, in: context)
        context.restoreGState()
    }
}

final class ReadingRulerOverlay: NSView {
    weak var pdfView: DrawingPDFView?
    init(pdfView:DrawingPDFView) { self.pdfView = pdfView; super.init(frame:.zero) }
    required init?(coder:NSCoder) { fatalError("not used") }
    private var guideRect: CGRect? {
        guard let view = pdfView, let w = view.workspace, w.readingRuler.enabled, let page = view.currentPage else { return nil }
        let box = view.convert(page.bounds(for:.cropBox),from:page), ruler = w.readingRuler
        if ruler.direction == .vertical { let width = box.width*ruler.thickness; return CGRect(x:box.minX+box.width*ruler.position-width/2,y:box.minY,width:width,height:box.height).intersection(bounds) }
        let height = box.height*ruler.thickness
        return CGRect(x:box.minX,y:box.maxY-box.height*ruler.position-height/2,width:box.width,height:height).intersection(bounds)
    }
    override func draw(_ dirtyRect:NSRect) {
        guard let rect = guideRect, let ruler = pdfView?.workspace?.readingRuler else { return }
        NSColor.systemYellow.withAlphaComponent(ruler.opacity).setFill(); NSBezierPath(rect:rect).fill()
        NSColor.systemOrange.withAlphaComponent(0.6).setStroke(); let border = NSBezierPath(rect:rect); border.lineWidth = 1; border.stroke()
        NSColor.systemOrange.withAlphaComponent(0.75).setFill()
        let handle = ruler.direction == .vertical ? CGRect(x:rect.minX,y:rect.maxY-14,width:rect.width,height:14) : CGRect(x:rect.minX,y:rect.minY,width:14,height:rect.height)
        NSBezierPath(roundedRect:handle,xRadius:3,yRadius:3).fill()
    }
    override func hitTest(_ point:NSPoint) -> NSView? {
        guard pdfView?.workspace?.tool == .select, let rect = guideRect, let ruler = pdfView?.workspace?.readingRuler else { return nil }
        let handle = ruler.direction == .vertical ? CGRect(x:rect.minX,y:rect.maxY-18,width:rect.width,height:18) : CGRect(x:rect.minX,y:rect.minY,width:18,height:rect.height)
        let modifier = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        return handle.insetBy(dx:-3,dy:-3).contains(point) || (modifier && rect.contains(point)) ? self : nil
    }
    override func mouseDown(with event:NSEvent) { move(event) }
    override func mouseDragged(with event:NSEvent) { move(event) }
    private func move(_ event:NSEvent) {
        guard let view = pdfView, let w = view.workspace, let page = view.currentPage else { return }
        let point = convert(event.locationInWindow,from:nil), box = view.convert(page.bounds(for:.cropBox),from:page)
        let value = w.readingRuler.direction == .vertical ? (point.x-box.minX)/max(1,box.width) : (box.maxY-point.y)/max(1,box.height)
        w.readingRuler.position = min(1,max(0,value)); needsDisplay = true
    }
}
