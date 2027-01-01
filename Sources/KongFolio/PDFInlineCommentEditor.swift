import AppKit
import PDFKit
import SwiftUI

@MainActor final class PDFCommentDraft: ObservableObject {
    let page: PDFPage
    let anchor: CGRect
    let quote: String?
    let existing: PDFAnnotation?
    let highlight: PDFSelection?
    let supportsStyle: Bool
    var position: CGPoint?
    var fitWidthWhileTyping = false
    var fitText: (() -> Void)?
    @Published var style: PDFCommentStyle
    @Published var hasText: Bool

    init(page: PDFPage, anchor: CGRect, quote: String?, existing: PDFAnnotation?, highlight: PDFSelection?) {
        self.page = page
        self.anchor = anchor
        self.quote = quote
        self.existing = existing
        self.highlight = highlight
        supportsStyle = existing.map(PDFInlineComment.isCard) ?? true
        style = existing.map(PDFInlineComment.style(of:)) ?? PDFCommentStyle()
        hasText = !(existing?.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

final class PDFCommentTextView: NSTextView {
    var save: (() -> Void)?
    var cancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            if event.keyCode == 53 {
                cancel?()
                return
            }
            if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.contains(.command) {
                save?()
                return
            }
        }
        super.keyDown(with: event)
    }
}

final class PDFCommentDragHandle: NSView {
    enum Operation: CaseIterable {
        case move, left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight
        var leftEdge: Bool { self == .left || self == .topLeft || self == .bottomLeft }
        var rightEdge: Bool { self == .right || self == .topRight || self == .bottomRight }
        var topEdge: Bool { self == .top || self == .topLeft || self == .topRight }
        var bottomEdge: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }
        var horizontal: Bool { leftEdge || rightEdge }
        var vertical: Bool { topEdge || bottomEdge }

        func resized(_ frame: CGRect, by delta: CGPoint, in area: CGRect,
                     minimum: CGSize, maximum: CGSize) -> CGRect {
            var rect = frame
            if horizontal {
                let fixed = leftEdge ? frame.maxX : frame.minX
                let limit = min(maximum.width, leftEdge ? fixed - area.minX : area.maxX - fixed)
                rect.size.width = min(limit, max(minimum.width, frame.width + (leftEdge ? -delta.x : delta.x)))
                if leftEdge { rect.origin.x = fixed - rect.width }
            }
            if vertical {
                let fixed = bottomEdge ? frame.maxY : frame.minY
                let limit = min(maximum.height, bottomEdge ? fixed - area.minY : area.maxY - fixed)
                rect.size.height = min(limit, max(minimum.height, frame.height + (bottomEdge ? -delta.y : delta.y)))
                if bottomEdge { rect.origin.y = fixed - rect.height }
            }
            return rect
        }
    }

    let operation: Operation
    var fitHeight: (() -> Void)?
    private var start: (location: CGPoint, frame: CGRect)?
    var onDrag: ((Operation, CGRect, CGPoint) -> Void)?

    init(_ operation: Operation) {
        self.operation = operation
        super.init(frame: .zero)
        toolTip = operation == .move ? "移动评论" : "拖动调整大小，双击恢复自动高度"
        setAccessibilityLabel(toolTip)
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch operation {
        case .move: cursor = .openHand
        case .left, .right: cursor = .resizeLeftRight
        case .top, .bottom: cursor = .resizeUpDown
        default: cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard operation != .move else { return }
        let side = min(9, bounds.width - 1, bounds.height - 1)
        guard side > 0 else { return }
        let x = operation.leftEdge ? 0.5 : operation.rightEdge ? bounds.width-side-0.5 : (bounds.width-side)/2
        let y = operation.bottomEdge ? 0.5 : operation.topEdge ? bounds.height-side-0.5 : (bounds.height-side)/2
        let grip = NSBezierPath(rect: CGRect(x: x, y: y, width: side, height: side))
        NSColor.white.setFill()
        grip.fill()
        NSColor(white: 0.35, alpha: 1).setStroke()
        grip.lineWidth = 1
        grip.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        if operation != .move && event.clickCount == 2 { fitHeight?(); return }
        guard let editor = superview, let canvas = editor.superview else { return }
        start = (canvas.convert(event.locationInWindow, from: nil), editor.frame)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let canvas = superview?.superview else { return }
        let point = canvas.convert(event.locationInWindow, from: nil)
        onDrag?(operation, start.frame, CGPoint(x: point.x - start.location.x, y: point.y - start.location.y))
    }

    override func mouseUp(with event: NSEvent) { start = nil }
}

final class PDFInlineCommentInput: NSView, NSTextViewDelegate {
    let draft: PDFCommentDraft
    let textView = PDFCommentTextView(frame: CGRect(x: 0, y: 0, width: 220, height: 64))
    var onTextChange: (() -> Void)?
    let moveHandle = PDFCommentDragHandle(.move)
    let resizeHandle = PDFCommentDragHandle(.bottomRight)
    let leftHandle = PDFCommentDragHandle(.left)
    let rightHandle = PDFCommentDragHandle(.right)
    let topHandle = PDFCommentDragHandle(.top)
    let bottomHandle = PDFCommentDragHandle(.bottom)
    let topLeftHandle = PDFCommentDragHandle(.topLeft)
    let topRightHandle = PDFCommentDragHandle(.topRight)
    let bottomLeftHandle = PDFCommentDragHandle(.bottomLeft)
    var resizeHandles: [PDFCommentDragHandle] {
        [leftHandle, rightHandle, topHandle, bottomHandle, topLeftHandle, topRightHandle, bottomLeftHandle, resizeHandle]
    }
    private let scroll = NSScrollView()
    var onBeginTextEditing: (() -> Void)?
    private(set) var boxSelected = false
    private var press: (point: CGPoint, frame: CGRect)?
    private var dragged = false
    override var acceptsFirstResponder: Bool { true }

    func selectBox() {
        guard draft.supportsStyle, !textView.hasMarkedText() else { return }
        boxSelected = true
        layer?.borderWidth = 1
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
    }

    func editText(at location: CGPoint? = nil) {
        if boxSelected { onBeginTextEditing?() }
        boxSelected = false
        layer?.borderWidth = 1
        window?.makeFirstResponder(textView)
        if let location {
            let index = textView.characterIndexForInsertion(at: textView.convert(location, from: nil))
            if index <= (textView.string as NSString).length {
                textView.setSelectedRange(NSRange(location: index, length: 0))
            }
        }
        window?.invalidateCursorRects(for: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if boxSelected && !(hit is PDFCommentDragHandle) { return self }
        return hit
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if boxSelected { addCursorRect(scroll.frame, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard boxSelected, let canvas = superview else { super.mouseDown(with: event); return }
        press = (canvas.convert(event.locationInWindow, from: nil), frame)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let canvas = superview else { return }
        let p = canvas.convert(event.locationInWindow, from: nil)
        let delta = CGPoint(x: p.x - press.point.x, y: p.y - press.point.y)
        guard dragged || hypot(delta.x, delta.y) >= 3 else { return }
        dragged = true
        moveHandle.onDrag?(.move, press.frame, delta)
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        if press != nil && !dragged { editText(at: event.locationInWindow) }
    }

    override func keyDown(with event: NSEvent) {
        guard boxSelected else { super.keyDown(with: event); return }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var delta = CGPoint.zero
        switch event.keyCode {
        case 53: textView.cancel?(); return
        case 36, 76:
            if event.modifierFlags.contains(.command) { textView.save?() }
            else { editText() }
            return
        case 123: delta.x = -step
        case 124: delta.x = step
        case 125: delta.y = -step
        case 126: delta.y = step
        default: super.keyDown(with: event); return
        }
        moveHandle.onDrag?(.move, frame, delta)
    }
    private var appliedStyle: PDFCommentStyle?
    private var displayScale: CGFloat = 1
    var content: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(draft: PDFCommentDraft) {
        self.draft = draft
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 0
        layer?.borderColor = NSColor(white: 0.35, alpha: 1).cgColor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: 220, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.setAccessibilityLabel("评论内容")
        textView.string = draft.existing?.contents ?? ""
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.delegate = self
        draft.fitText = { [weak self] in
            guard let self else { return }
            var style = self.draft.style
            style.width = PDFInlineComment.fittedWidth(self.content, style: style)
            style.automaticHeight = true
            self.draft.fitWidthWhileTyping = true
            self.draft.style = style
        }
        scroll.documentView = textView
        addSubview(scroll)
        if draft.supportsStyle {
            addSubview(moveHandle, positioned: .below, relativeTo: scroll)
            for handle in resizeHandles {
                handle.fitHeight = { [weak self] in self?.draft.style.automaticHeight = true }
                addSubview(handle)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let area = bounds.insetBy(dx: 1, dy: 1)
        guard draft.supportsStyle else { scroll.frame = area; return }
        let w = bounds.width, h = bounds.height
        let pad = PDFInlineComment.padding
        let dx = min(w/4, pad.width * displayScale)
        let dy = min(h/4, pad.height * displayScale)
        moveHandle.frame = bounds
        scroll.frame = bounds.insetBy(dx: dx, dy: dy)
        let side = min(16, w/3)
        for handle in resizeHandles {
            let op = handle.operation
            let height = min(side, h / 3)
            let x = op.leftEdge ? 0 : op.rightEdge ? w-side : (w-side)/2
            let y = op.bottomEdge ? 0 : op.topEdge ? h-height : (h-height)/2
            handle.frame = CGRect(x: x, y: y, width: side, height: height)
        }
    }

    func textDidChange(_ notification: Notification) {
        let hasText = !content.isEmpty
        if draft.hasText != hasText { draft.hasText = hasText }
        guard !textView.hasMarkedText() else { return }
        if draft.fitWidthWhileTyping && hasText {
            let width = PDFInlineComment.fittedWidth(content, style: draft.style)
            if width != draft.style.width { draft.style.width = width; return }
        }
        onTextChange?()
    }

    func applyStyle(_ style: PDFCommentStyle, scale: CGFloat) {
        var visualStyle = style
        // Resizing should not reformat the storage or reset the insertion point.
        visualStyle.width = 0
        visualStyle.height = 0
        visualStyle.automaticHeight = false
        guard visualStyle != appliedStyle || displayScale != scale else { return }
        displayScale = scale
        needsLayout = true
        appliedStyle = visualStyle
        textView.font = visualStyle.scaledFont(scale)
        textView.alignment = visualStyle.alignment.native
        textView.textColor = visualStyle.ink
        textView.insertionPointColor = visualStyle.ink
        let background: NSColor = visualStyle.transparent ? .white : visualStyle.fill
        layer?.backgroundColor = background.cgColor
        scroll.backgroundColor = background
        textView.backgroundColor = background
    }
}

struct PDFCommentOptions: View {
    @ObservedObject var draft: PDFCommentDraft
    let save: () -> Void
    let cancel: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("评论选项", appIcon: "text.bubble").font(ShelfInk.book)
                Spacer()
                SidePanelCloseButton(title: "关闭评论选项", close: close)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .folioBar()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("在 PDF 页面上输入评论").foregroundStyle(.secondary)
                    if draft.supportsStyle {
                        Text("拖动边框移动，拖动方块缩放，双击方块恢复自动高度。单击已有评论选框，方向键微调，按住 Shift 加快移动。双击文字编辑。").foregroundStyle(.secondary)
                        typography
                        cardOptions
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Spacer()
                Button("取消", action: cancel)
                Button("保存评论", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(!draft.hasText)
            }
            .padding(12)
        }
        .frame(maxHeight: .infinity)
        .background(FolioAppearance.paper)
    }

    private var typography: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("字体", selection: $draft.style.typeface) {
                ForEach(PDFCommentStyle.Typeface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            HStack {
                Stepper("\(draft.style.fontSize) pt", value: $draft.style.fontSize, in: 8...72)
                    .accessibilityLabel("字号")
                Toggle(isOn: $draft.style.bold) { AppIcon("bold") }
                    .toggleStyle(.button).help("粗体").accessibilityLabel("粗体")
                Toggle(isOn: $draft.style.italic) { AppIcon("italic") }
                    .toggleStyle(.button).help("斜体").accessibilityLabel("斜体")
            }
            Picker("对齐", selection: $draft.style.alignment) {
                ForEach(PDFCommentStyle.Alignment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            ColorPicker("字色", selection: colorBinding($draft.style.textColor), supportsOpacity: false)
        }
    }

    private var cardOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("边框", selection: $draft.style.frame) {
                ForEach(PDFCommentStyle.Frame.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            HStack {
                ColorPicker("底色", selection: colorBinding($draft.style.backgroundColor), supportsOpacity: false)
                    .disabled(draft.style.transparent)
                Toggle("透明", isOn: $draft.style.transparent)
            }
            Stepper("宽 \(draft.style.width) pt", value: Binding(
                get: { draft.style.width },
                set: { value in draft.fitWidthWhileTyping = false; draft.style.width = value }
            ), in: 48...1200, step: 10)
                .accessibilityLabel("评论框宽度")
            Button("适应文字大小") { draft.fitText?() }.disabled(!draft.hasText)
            Toggle("自动高度", isOn: $draft.style.automaticHeight)
            Stepper("高 \(draft.style.height) pt", value: $draft.style.height, in: 20...1200, step: 10)
                .disabled(draft.style.automaticHeight)
                .accessibilityLabel("评论框高度")
        }
    }

    private func colorBinding(_ value: Binding<UInt32>) -> Binding<Color> {
        Binding(get: { Color(nsColor: PDFCommentStyle.color(value.wrappedValue)) },
                set: { if let color = PDFCommentStyle.rgb(NSColor($0)) { value.wrappedValue = color } })
    }
}

// Draw at the window's backing resolution instead of enlarging PDFKit's cached
// appearance. The original FreeText remains in the document for other readers.
final class PDFCommentTextSurface: NSView {
    weak var annotation: PDFAnnotation?
    private let style: PDFCommentStyle
    private let storage: NSTextStorage
    private let manager = NSLayoutManager()
    private let container = NSTextContainer(containerSize: .zero)
    private var scale: CGFloat = 1
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(_ annotation: PDFAnnotation, style: PDFCommentStyle) {
        self.annotation = annotation
        self.style = style
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = style.alignment.native
        storage = NSTextStorage(string: annotation.contents ?? "", attributes: [
            .font: style.font, .foregroundColor: style.ink, .paragraphStyle: paragraph
        ])
        super.init(frame: .zero)
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    func place(_ rect: CGRect, scale: CGFloat) {
        if self.scale != scale {
            self.scale = scale
            storage.addAttribute(.font, value: style.scaledFont(scale), range: NSRange(location: 0, length: storage.length))
            needsDisplay = true
        }
        if frame != rect { frame = rect }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let annotation, annotation.shouldDisplay else { return }
        style.fill.setFill()
        NSBezierPath(rect: bounds).fill()
        if style.frame != .none {
            let stroke = NSBezierPath(rect: bounds.insetBy(dx: scale/2, dy: scale/2))
            stroke.lineWidth = scale
            if style.frame == .dashed { stroke.setLineDash([4*scale, 3*scale], count: 2, phase: 0) }
            NSColor.black.setStroke()
            stroke.stroke()
        }
        let pad = PDFInlineComment.padding
        let rect = bounds.insetBy(dx: pad.width*scale, dy: pad.height*scale)
        guard !rect.isEmpty else { return }
        container.containerSize = CGSize(width: rect.width, height: .greatestFiniteMagnitude)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: rect.origin)
    }
}
