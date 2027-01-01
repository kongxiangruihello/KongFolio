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
        let jade = NSColor(srgbRed: 0.07, green: 0.39, blue: 0.36, alpha: 1)
        guard operation != .move else { return }
        let diameter: CGFloat = operation.horizontal && operation.vertical ? 9 : 8
        let grip = NSBezierPath(ovalIn: CGRect(x: bounds.midX - diameter/2, y: bounds.midY - diameter/2,
                                               width: diameter, height: diameter))
        NSColor.white.setFill()
        grip.fill()
        jade.setStroke()
        grip.lineWidth = 1.5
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
    private(set) var boxSelected = false
    private var press: (point: CGPoint, frame: CGRect)?
    private var dragged = false
    override var acceptsFirstResponder: Bool { true }

    func selectBox() {
        guard draft.supportsStyle, !textView.hasMarkedText() else { return }
        boxSelected = true
        layer?.borderWidth = 1.5
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
    }

    func editText(at location: CGPoint? = nil) {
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
    var content: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(draft: PDFCommentDraft) {
        self.draft = draft
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 2
        layer?.borderColor = NSColor(srgbRed: 0.07, green: 0.39, blue: 0.36, alpha: 0.8).cgColor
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
        textView.textContainerInset = NSSize(width: 1, height: 2)
        textView.textContainer?.lineFragmentPadding = 1
        textView.setAccessibilityLabel("评论内容")
        textView.string = draft.existing?.contents ?? ""
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.delegate = self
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
        let side = min(18, w/3, h/3)
        let inset = min(7, side/2)
        moveHandle.frame = bounds
        scroll.frame = bounds.insetBy(dx: inset, dy: inset)
        for handle in resizeHandles {
            let op = handle.operation
            let x = op.leftEdge ? 0 : op.rightEdge ? w-side : (w-side)/2
            let y = op.bottomEdge ? 0 : op.topEdge ? h-side : (h-side)/2
            handle.frame = CGRect(x: x, y: y, width: side, height: side)
        }
    }

    func textDidChange(_ notification: Notification) {
        let hasText = !content.isEmpty
        if draft.hasText != hasText { draft.hasText = hasText }
        if !textView.hasMarkedText() { onTextChange?() }
    }

    func applyStyle(_ style: PDFCommentStyle, scale: CGFloat) {
        var visualStyle = style
        visualStyle.fontSize = Int(min(max(CGFloat(visualStyle.fontSize) * scale, 9), 220).rounded())
        guard visualStyle != appliedStyle else { return }
        appliedStyle = visualStyle
        textView.font = visualStyle.font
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
                        Text("拖动边框移动，拖动圆点缩放，双击圆点恢复自动高度。单击已有评论选框，方向键微调，按住 Shift 加快移动。双击文字编辑。").foregroundStyle(.secondary)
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
            Stepper("宽 \(draft.style.width) pt", value: $draft.style.width, in: 80...1200, step: 10)
                .accessibilityLabel("评论框宽度")
            Toggle("自动高度", isOn: $draft.style.automaticHeight)
            Stepper("高 \(draft.style.height) pt", value: $draft.style.height, in: 28...1200, step: 10)
                .disabled(draft.style.automaticHeight)
                .accessibilityLabel("评论框高度")
        }
    }

    private func colorBinding(_ value: Binding<UInt32>) -> Binding<Color> {
        Binding(get: { Color(nsColor: PDFCommentStyle.color(value.wrappedValue)) },
                set: { if let color = PDFCommentStyle.rgb(NSColor($0)) { value.wrappedValue = color } })
    }
}
