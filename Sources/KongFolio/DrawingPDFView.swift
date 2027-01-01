import SwiftUI
import Combine
import PDFKit

final class DrawingPDFView: ManagedPDFView, SignaturePlacing, ReadingResourceReleasing, ReadingSourceHighlighting {
    weak var workspace: Workspace?
    private var points: [CGPoint] = []
    private weak var drawingPage: PDFPage?
    private var provisional: PDFAnnotation?
    private lazy var readingGuide = ReadingRulerOverlay(pdfView:self)
    func refreshReadingRuler() {
        if readingGuide.superview == nil { readingGuide.frame = bounds; readingGuide.autoresizingMask = [.width,.height]; addSubview(readingGuide) }
        readingGuide.isHidden = workspace?.readingRuler.enabled != true; readingGuide.needsDisplay = true
    }
    override func layout() {
        super.layout()
        readingGuide.needsDisplay = true
        refreshSourceHighlight()
        let awaitingLayout = workspace?.pendingOpenLayout != nil
        workspace?.recordFirstReaderLayout(self)
        if awaitingLayout { refreshCommentText() }
    }
    private var sourceHighlight: ReadingSourceOverlay?
    var searchHighlightRects: [CGRect] { searchHighlight?.rects ?? [] }
    private var searchHighlight: ReadingSourceOverlay?
    private var displayedSearchHitID: UUID?

    func refreshSearchHighlight() {
        guard let workspace, document === workspace.document, let hit = workspace.revealedSearchHit,
              let page = document?.page(at: hit.page) else { clearSearchHighlight(); return }
        guard displayedSearchHitID != hit.id else { return }
        clearSearchHighlight()
        displayedSearchHitID = hit.id
        let rects = workspace.searchHighlightRects(for: hit, on: page)
        guard !rects.isEmpty else { return }
        let overlay = ReadingSourceOverlay(pdfView: self, page: page, rects: rects, color: .systemYellow)
        searchHighlight = overlay
        addSubview(overlay, positioned: .above, relativeTo: nil)
    }

    func clearSearchHighlight() {
        displayedSearchHitID = nil
        searchHighlight?.removeFromSuperview()
        searchHighlight = nil
    }

    private var pageTextHighlight: ReadingSourceOverlay?
    private var highlightedPageText: PDFPageTextSelection?
    private var pressedPageText: (page: PDFPage, index: Int)?

    func refreshPageTextSelection() {
        let selection = workspace?.selectedPageText == nil ? nil : workspace?.pageTextSelection
        if selection != highlightedPageText {
            pageTextHighlight?.removeFromSuperview()
            pageTextHighlight = nil
            highlightedPageText = selection
            if let workspace, let page = workspace.page, let block = workspace.selectedPageText {
                let overlay = ReadingSourceOverlay(pdfView: self, page: page,
                                                   rects: [block.pageRect(block.bounds, on: page)], color: .systemBlue)
                pageTextHighlight = overlay
                addSubview(overlay, positioned: .above, relativeTo: nil)
            }
        }
        pageTextHighlight?.needsDisplay = true
    }
    private var sourceHighlightExpiry: Task<Void,Never>?

    func showSourceHighlight(_ rects:[CGRect],on page:PDFPage,keep:Bool) {
        clearSourceHighlight()
        let overlay = ReadingSourceOverlay(pdfView:self,page:page,rects:rects,color:keep ? .systemYellow : .systemOrange)
        sourceHighlight = overlay
        addSubview(overlay,positioned:.above,relativeTo:nil)
        if !keep {
            sourceHighlightExpiry = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds:2_500_000_000) } catch { return }
                self?.clearSourceHighlight()
            }
        }
    }

    private(set) var commentSurfaces: [PDFCommentTextSurface] = []
    private var surfacePages: [ObjectIdentifier] = []
    private var refreshPending = false

    func refreshCommentText(invalidate: Bool = false) {
        if invalidate { surfacePages.removeAll() }
        // Initial PDF page layout must finish before querying visiblePages or
        // materializing annotation dictionaries. Layout schedules another pass.
        guard !refreshPending, window != nil, workspace?.pendingOpenLayout == nil,
              document != nil else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            guard self.window != nil, self.workspace?.pendingOpenLayout == nil else { return }
            self.placeCommentText()
        }
    }

    func placeCommentText() {
        guard document != nil else { return }
        let pages = visiblePages.filter { $0.rotation % 360 == 0 && $0.displaysAnnotations }
        let ids = pages.map { ObjectIdentifier($0) }
        if ids != surfacePages || ids.isEmpty && !commentSurfaces.isEmpty {
            commentSurfaces.forEach { $0.removeFromSuperview() }
            commentSurfaces.removeAll()
            surfacePages = ids
            for page in pages {
                for item in page.annotations where item.shouldDisplay && PDFInlineComment.isCard(item) {
                    let style = PDFInlineComment.style(of: item)
                    guard !style.transparent else { continue }
                    let surface = PDFCommentTextSurface(item, style: style)
                    commentSurfaces.append(surface)
                    if let editor = commentEditor {
                        addSubview(surface, positioned: .below, relativeTo: editor)
                    } else {
                        addSubview(surface)
                    }
                }
            }
        }
        for surface in commentSurfaces {
            guard let item = surface.annotation, let page = item.page, item.shouldDisplay else {
                surface.isHidden = true
                continue
            }
            let rect = convert(item.bounds, from: page)
            surface.isHidden = !bounds.intersects(rect)
            if !surface.isHidden { surface.place(rect, scale: scaleFactor) }
        }
    }

    func refreshSourceHighlight() {
        refreshCommentText()
        positionCommentEditor()
        sourceHighlight?.needsDisplay = true
        searchHighlight?.needsDisplay = true
        pageTextHighlight?.needsDisplay = true
        excerptSelectionOverlays.forEach { $0.needsDisplay = true }
        imageExcerptOverlays.forEach { $0.needsDisplay = true }
        if let anchor = excerptSelections.last, let selectionBar { positionSelectionToolbar(selectionBar, near: anchor) }
        if let region = imageExcerptRegions.last, let selectionBar {
            positionSelectionToolbar(selectionBar, near: convert(region.rect, from: region.page), persistent: true)
        }
    }

    func clearSourceHighlight() {
        sourceHighlightExpiry?.cancel()
        sourceHighlightExpiry = nil
        sourceHighlight?.removeFromSuperview()
        sourceHighlight = nil
    }
    private lazy var strokePreview = StrokePreviewView(pdfView: self)
    private var moving: PDFAnnotation?
    private var pendingMove: [PendingAnnotationEdit] = []
    private var moveStart = CGPoint.zero
    private var originalOrigin = CGPoint.zero
    private var didMove = false
    /// The card of an excerpt colour that was pressed (a click without dragging shows the card in the workspace).
    private var pressedCard: UUID?
    private var pressMoved = false
    private var excerptDragStart: NSPoint?
    private var excerptDragSource: PDFExcerptDragSource?
    /// Rubber band of the region excerpt tool.
    private var regionStart: CGPoint?
    private weak var regionPage: PDFPage?
    private(set) var commentEditor: PDFInlineCommentInput?
    private var commentStyleChanges: AnyCancellable?
    private var pageTextEditor: NSPopover?
    private var commentStart: (page: PDFPage, point: CGPoint)?
    private lazy var regionView: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.borderWidth = 1.5
        view.layer?.borderColor = NSColor.systemBlue.cgColor
        view.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.12).cgColor
        view.isHidden = true
        return view
    }()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if regionView.superview == nil { addSubview(regionView) }
        if strokePreview.superview == nil {
            strokePreview.frame = bounds
            strokePreview.autoresizingMask = [.width, .height]
            addSubview(strokePreview)
        }
    }

    // The native PDF view can receive Finder drops before the surrounding SwiftUI view.
    private func acceptsFileDrop(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsFileDrop(sender) else { return super.draggingEntered(sender) }
        return workspace != nil && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsFileDrop(sender) else { return super.draggingUpdated(sender) }
        return draggingEntered(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsFileDrop(sender) else { return super.prepareForDragOperation(sender) }
        return draggingEntered(sender) == .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsFileDrop(sender) else { return super.performDragOperation(sender) }
        let files = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard let workspace, !files.isEmpty else { return false }
        workspace.openDropped(files)
        return true
    }

    /// SwiftUI may cache the native view after a tab disappears. Drop its PDF and overlays explicitly.
    func releaseReadingResources() {
        pressedPageText = nil
        clearSearchHighlight()
        highlightedPageText = nil
        pageTextHighlight?.removeFromSuperview()
        pageTextHighlight = nil
        endSignaturePlacement(); cancelExcerptSelections(); cancelImageExcerptSelections(); hideSelectionToolbar(); clearSourceHighlight(); dismissCommentEditor(); dismissPageTextEditor()
        points.removeAll(); drawingPage = nil; provisional = nil; moving = nil
        pendingMove.removeAll(); contextSignature = nil; regionStart = nil; regionPage = nil; commentStart = nil
        excerptDragStart = nil; excerptDragSource = nil
        strokePreview.annotation = nil; strokePreview.page = nil
        strokePreview.removeFromSuperview(); regionView.removeFromSuperview(); readingGuide.removeFromSuperview()
        commentSurfaces.forEach { $0.removeFromSuperview() }
        commentSurfaces.removeAll()
        surfacePages.removeAll()
        clearSelection(); highlightedSelections = nil; delegate = nil; document = nil; workspace = nil

    }

    // MARK: Signature placement
    private var placement: SignaturePlacementView?

    func beginSignaturePlacement(_ image: CGImage, widthFraction: Double, page: PDFPage?, rect: CGRect?) {
        endSignaturePlacement()
        let overlay = SignaturePlacementView(image: image)
        if let page, let rect {
            overlay.frame = convert(rect, from: page).intersection(bounds)
        } else {
            let width = max(40, bounds.width * widthFraction)
            overlay.frame = SignatureStamp.fit(aspect: overlay.aspect, width: width, center: CGPoint(x: bounds.midX, y: bounds.midY), in: bounds)
        }
        addSubview(overlay)
        placement = overlay
        window?.makeFirstResponder(self)
    }

    func resizeSignaturePlacement(widthFraction: Double) {
        guard let overlay = placement else { return }
        let center = CGPoint(x: overlay.frame.midX, y: overlay.frame.midY)
        overlay.frame = SignatureStamp.fit(aspect: overlay.aspect, width: max(40, bounds.width * widthFraction), center: center, in: bounds)
    }

    func resizePageImage(widthInPoints: CGFloat) {
        guard let overlay = placement, let target = signaturePlacement() else { return }
        let pageBounds = convert(target.page.bounds(for:.cropBox),from:target.page)
        let crop = target.page.bounds(for:.cropBox)
        let quarterTurn = abs(target.page.rotation % 180) == 90
        let displayedWidth = quarterTurn ? crop.height : crop.width
        guard displayedWidth > 0 else { return }
        let width = widthInPoints * pageBounds.width / displayedWidth
        let center = CGPoint(x:overlay.frame.midX,y:overlay.frame.midY)
        overlay.frame = SignatureStamp.fit(aspect:overlay.aspect,width:width,center:center,in:pageBounds)
        workspace?.updatePageImageSize()
    }

    func signaturePlacement() -> (page: PDFPage, rect: CGRect)? {
        guard let overlay = placement,
              let page = page(for: CGPoint(x: overlay.frame.midX, y: overlay.frame.midY), nearest: true) else { return nil }
        return (page, convert(overlay.frame, to: page))
    }

    func endSignaturePlacement() {
        placement?.removeFromSuperview()
        placement = nil
    }

    /// ⌘C on a selection copies in reading order (columns right to left on a vertical page); with nothing selected it stays PDFKit's.
    override func copy(_ sender: Any?) {
        if let workspace, !(currentSelection?.string ?? "").isEmpty { workspace.copyInReadingOrder() } else { super.copy(sender) }
    }

    func resetExcerptRegion() {
        regionStart = nil
        regionPage = nil
        regionView.isHidden = true
        regionView.frame = .zero
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let workspace, workspace.selectedPageText != nil {
            workspace.pageTextSelection = nil
            return
        }
        if event.keyCode == 53, let workspace, workspace.placesPDFContentText {
            workspace.placesPDFContentText = false
            dismissPageTextEditor()
            workspace.status = "已取消添加文字"
            return
        }
        if event.keyCode == 53, !excerptSelections.isEmpty {
            cancelExcerptSelections()
            workspace?.status = "已取消增加选区"
            return
        }
        if event.keyCode == 53, let workspace, workspace.tool == .region {
            workspace.endReadingRegionCapture()
            return
        }
        if event.keyCode == 53, let workspace, workspace.showsPDFExcerptTools || workspace.awaitsPDFExcerptText {
            if workspace.awaitsPDFExcerptText {
                workspace.endPDFExcerptSelection()
            } else {
                workspace.showsPDFExcerptTools = false
            }
            return
        }
        if event.keyCode == 53, drawingPage != nil, moving == nil {
            provisional = nil; points = []; drawingPage = nil
            workspace?.drawingInProgress = false
            strokePreview.annotation = nil; strokePreview.needsDisplay = true
            return
        }
        if placement != nil, let workspace {
            switch event.keyCode {
            case 36, 76: workspace.confirmSignaturePlacement(); return
            case 53: workspace.cancelSignaturePlacement(); return
            default: break
            }
        }
        if let workspace, !workspace.readingLocked, workspace.showAnnotationBar, event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            if event.keyCode == 53 { workspace.selectTool(.select); return }
            if [51, 117].contains(event.keyCode), workspace.selectedAnnotation != nil { workspace.deleteAnnotation(); return }
            if let key = event.charactersIgnoringModifiers, key.count == 1, let match = AnnotationShortcuts.tool(for: key) {
                workspace.selectTool(match.tool, highlighter: match.highlighter)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if workspace?.isMakingPDF == true && workspace?.previewsCreatedPDF == true { return nil }
        if workspace?.readingLocked == true { return nil }
        let menu = super.menu(for: event) ?? NSMenu()
        let location = convert(event.locationInWindow, from: nil)
        if let page = page(for: location, nearest: false), let workspace {
            let point = convert(location, to: page)
            if let hit = workspace.placedSignature(on: page, at: point) {
                contextSignature = hit
                let move = NSMenuItem(title: "移动或缩放此"+hit.item.label, action: #selector(moveHitSignature), keyEquivalent: "")
                move.target = self
                let replace = NSMenuItem(title: hit.item.isPageImage == true ? "替换此图片…" : "替换此签名图片…", action: #selector(replaceHitSignature), keyEquivalent: "")
                replace.target = self; menu.insertItem(replace, at: 0)
                let remove = NSMenuItem(title: "删除此"+hit.item.label, action: #selector(removeHitSignature), keyEquivalent: "")
                remove.target = self
                menu.insertItem(move, at: 0)
                menu.insertItem(remove, at: 1)
                menu.insertItem(.separator(), at: 2)
                return menu
            }
            if let hit = Workspace.visibleAnnotations(on: page).reversed().first(where: { $0.bounds.contains(point) && workspace.cardID(of: $0) == nil }) {
                workspace.selectAnnotation(hit)
                let item = NSMenuItem(title: "删除此标注", action: #selector(deleteHitAnnotation), keyEquivalent: "")
                item.target = self
                menu.insertItem(item, at: 0)
                menu.insertItem(.separator(), at: 1)
            }
        }
        if let text = currentSelection?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let item = NSMenuItem(title: "摘录到工作区", action: #selector(excerptToBoard), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: 0)
            let comment = NSMenuItem(title: "添加评论…", action: #selector(commentOnSelection), keyEquivalent: "")
            comment.target = self
            menu.insertItem(comment, at: 1)
            menu.insertItem(.separator(), at: 2)
        }
        if workspace?.store != nil {
            let image = NSMenuItem(title: "框选图片摘录", action: #selector(startImageExcerpt), keyEquivalent: "")
            image.target = self
            menu.insertItem(image, at: 0)
        }
        return menu
    }

    @objc private func commentOnSelection() { beginCommentOnSelection() }
    @objc private func startImageExcerpt() {
        guard let workspace else { return }
        workspace.store?.startReadingRegionCapture(from: workspace)
    }
    @objc private func excerptToBoard() { workspace?.excerptSelection() }
    @objc private func deleteHitAnnotation() { workspace?.deleteAnnotation() }
    private var contextSignature: (layer: SignatureLayer, item: PlacedSignature)?
    @objc private func moveHitSignature() { if let hit = contextSignature { workspace?.beginMovingSignature(hit.item, in: hit.layer) } }
    @objc private func replaceHitSignature() { if let hit = contextSignature { workspace?.replacePlacedSignature(hit.item, in: hit.layer) } }
    @objc private func removeHitSignature() { if let hit = contextSignature { workspace?.removePlacedSignature(hit.item, in: hit.layer) } }

    // MARK: Floating toolbar over a text selection
    private var selectionBar: NSView?
    private var excerptSelections: [PDFSelection] = []
    private var excerptSelectionOverlays: [ReadingSourceOverlay] = []
    private struct ImageExcerptRegion {
        let page: PDFPage
        let rect: CGRect
    }
    private var imageExcerptRegions: [ImageExcerptRegion] = []
    private var imageExcerptOverlays: [ReadingSourceOverlay] = []
    private var addingImageExcerptSelections = false

    func hideSelectionToolbar() { selectionBar?.removeFromSuperview(); selectionBar = nil }

    func beginAddingExcerptSelection(_ selection: PDFSelection) {
        guard let workspace, workspace.canQuickPDFExcerpt, workspace.store != nil else { return }
        if workspace.store?.readingExcerptFeedback?.selectionWorkspaceID == workspace.id {
            workspace.store?.readingExcerptFeedback?.selectionWorkspaceID = nil
        }
        retainExcerptSelection(selection)
        workspace.awaitsPDFExcerptText = !excerptSelections.isEmpty
        window?.makeFirstResponder(self)
        workspace.status = "可继续拖选其他文字，点「摘录」保存全部选区"
        showExcerptSelectionsToolbar()
    }

    private func retainExcerptSelection(_ selection: PDFSelection) {
        guard let document, !selection.pages.isEmpty,
              selection.pages.allSatisfy({ $0.document === document }),
              let text = selection.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let repeated = excerptSelections.contains { previous in
            previous.string == text && previous.pages == selection.pages &&
            selection.pages.allSatisfy { previous.bounds(for: $0) == selection.bounds(for: $0) }
        }
        if !repeated, let retained = selection.copy() as? PDFSelection {
            excerptSelections.append(retained)
            let lines = retained.selectionsByLine()
            for page in retained.pages {
                let rects = lines.filter { $0.pages.contains(page) }.map { $0.bounds(for: page) }
                let overlay = ReadingSourceOverlay(pdfView:self,page:page,rects:rects.isEmpty ? [retained.bounds(for:page)] : rects,color:.systemBlue)
                excerptSelectionOverlays.append(overlay)
                addSubview(overlay, positioned: .above, relativeTo: nil)
            }
        }
        clearSelection()
    }

    func cancelExcerptSelections() {
        guard !excerptSelections.isEmpty else { return }
        excerptSelections.removeAll()
        workspace?.awaitsPDFExcerptText = false
        excerptSelectionOverlays.forEach { $0.removeFromSuperview() }
        excerptSelectionOverlays.removeAll()
        hideSelectionToolbar()
        clearSelection()
    }

    func saveExcerptSelections() {
        guard let workspace, workspace.canQuickPDFExcerpt, let store = workspace.store,
              !excerptSelections.isEmpty else { return }
        guard !store.journal.unreadable else { workspace.error = store.journal.error; return }
        let sections = excerptSelections.compactMap { workspace.readingExcerpt(from: $0) }
        guard sections.count == excerptSelections.count, var record = sections.first else {
            workspace.status = "无法读取选区，请重新选择文字"
            return
        }
        for section in sections.dropFirst() { record.appendExcerpt(section) }
        guard store.saveReadingExcerpt(record, offeringMoreFrom: workspace.id) else { return }
        workspace.preparePDFExcerpt()
        workspace.status = store.readingExcerptFeedback?.message ?? "摘录已保存"
    }

    private func showExcerptSelectionsToolbar() {
        guard let anchor = excerptSelections.last else { return }
        showSelectionToolbar(PDFSelectionActions(
            editable: false, compact: bounds.width < 340, excerpt: { [weak self] in self?.saveExcerptSelections() },
            selectionCount: excerptSelections.count, cancelSelection: { [weak self] in self?.cancelExcerptSelections() },
            note: {}, copy: {}, mark: { _, _, _ in }
        ), near: anchor)
    }

    /// Handles the final text selection once PDFKit has processed the mouse release.
    func finishTextSelection() {
        hideSelectionToolbar()
        if workspace?.previewsPDFImageExcerpt == true {
            showImageExcerptSelectionsToolbar()
            return
        }
        if !excerptSelections.isEmpty {
            if let selection = currentSelection { retainExcerptSelection(selection) }
            showExcerptSelectionsToolbar()
            return
        }
        guard commentEditor == nil, let workspace, workspace.tool == .select, let selected = currentSelection,
              !(selected.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !selected.pages.isEmpty else { return }
        if workspace.awaitsPDFExcerptText && workspace.pdfExcerptAppendTarget != nil {
            workspace.savePDFTextExcerpt(selected)
            return
        }
        let match = workspace.readingExcerpt(from:selected,trackVisual:false).flatMap { workspace.store?.existingReadingExcerpt($0) }
        let copySelection: (ReadingExcerptCopyFormat, Bool) -> Void = { [weak self, weak workspace] format, rememberFormat in
            if workspace?.copyPDFSelection(selected, as: format, rememberFormat: rememberFormat) == true {
                self?.hideSelectionToolbar()
            }
        }
        let noteTarget = workspace.store?.citationNoteTarget
        let toolbar = PDFSelectionActions(
            editable: !workspace.readingLocked, compact: bounds.width < 340,
            excerpt: { [weak workspace] in workspace?.savePDFTextExcerpt(selected) },
            addSelection: workspace.store != nil ? { [weak self] in self?.beginAddingExcerptSelection(selected) } : nil,
            note: { [weak self, weak workspace] in
                if let workspace, let record = workspace.readingExcerpt(from: selected) {
                    workspace.store?.startNoteFromExcerpt(record)
                }
                self?.hideSelectionToolbar()
            },
            insertInNote: noteTarget != nil ? { [weak self, weak workspace] in
                guard let workspace else { return }
                if workspace.store?.insertPDFSelectionInNote(from:workspace,selection:selected,expectedNoteID:noteTarget?.id) == true { self?.hideSelectionToolbar() }
            } : nil,
            noteTargetTitle:noteTarget?.displayTitle,
            copy: { copySelection(.citation, false) },
            copyAs: { copySelection($0, true) },
            openExisting:match.map { record in { [weak self, weak workspace] in
                workspace?.store?.revealCapturedExcerpt(record,message:"已打开已有摘录")
                self?.hideSelectionToolbar()
            } },
            comment: { [weak self] in self?.beginCommentOnSelection(selected) },
            mark: { [weak self, weak workspace] style, color, annotate in
                guard let workspace, !workspace.readingLocked else { return }
                if let color { workspace.markupColor = color }
                if annotate {
                    self?.beginCommentOnSelection(selected, highlight: true)
                    return
                }
                if self?.currentSelection == nil { self?.setCurrentSelection(selected,animate:false) }
                workspace.mark(style: style, color: workspace.markupColor)
                self?.hideSelectionToolbar()
            }
        )
        showSelectionToolbar(toolbar, near: selected)
    }

    private func showSelectionToolbar(_ toolbar: PDFSelectionActions, near selection: PDFSelection) {
        guard let page = selection.pages.last else { return }
        showSelectionToolbar(toolbar, near: convert(selection.bounds(for: page), from: page), persistent: !excerptSelections.isEmpty)
    }

    private func showSelectionToolbar(_ toolbar: PDFSelectionActions, near area: CGRect, persistent: Bool) {
        hideSelectionToolbar()
        let host = NSHostingView(rootView: toolbar)
        host.frame.size = host.fittingSize
        positionSelectionToolbar(host, near: area, persistent: persistent)
        addSubview(host)
        selectionBar = host
    }

    private func positionSelectionToolbar(_ host: NSView, near selection: PDFSelection) {
        guard let page = selection.pages.last else { return }
        positionSelectionToolbar(host, near: convert(selection.bounds(for: page), from: page), persistent: true)
    }

    private func positionSelectionToolbar(_ host: NSView, near area: CGRect, persistent: Bool) {
        var origin = CGPoint(x: area.midX - host.frame.width / 2, y: area.maxY + 5)
        if !area.intersects(bounds) && persistent {
            origin = CGPoint(x: bounds.midX - host.frame.width / 2, y: bounds.maxY - host.frame.height - 6)
        } else if origin.y + host.frame.height > bounds.maxY {
            origin.y = area.minY - host.frame.height - 5
        }
        origin.x = min(max(bounds.minX, origin.x), max(bounds.minX, bounds.maxX - host.frame.width))
        origin.y = min(max(bounds.minY, origin.y), max(bounds.minY, bounds.maxY - host.frame.height))
        host.frame.origin = origin
    }

    func beginCommentOnSelection(_ specific: PDFSelection? = nil, highlight: Bool = false) {
        guard let workspace, !workspace.readingLocked, !workspace.busy, placement == nil else { return }
        guard let source = specific ?? currentSelection, let page = source.pages.last,
              let quote = source.string, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            workspace.status = "请先选中文字，或用批注工具点击页面添加评论"
            return
        }
        let anchor = source.bounds(for: page).intersection(page.bounds(for: .cropBox))
        guard !anchor.isEmpty, !anchor.isNull else { return }
        openCommentEditor(page: page, anchor: anchor, quote: quote, highlight: highlight ? source : nil)
    }

    private func comment(at point: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        page.annotations.reversed().first {
            $0.shouldDisplay && $0.bounds.contains(point) && (PDFInlineComment.isCard($0) || $0.type == "Text")
        }
    }

    private func openCommentEditor(page: PDFPage, anchor: CGRect, quote: String? = nil,
                                   existing: PDFAnnotation? = nil, highlight: PDFSelection? = nil, selectBox: Bool = false) {
        guard commentEditor == nil, let workspace, !workspace.readingLocked, !workspace.busy,
              let window, window.isVisible, document === page.document else { return }
        let visible = convert(existing?.bounds ?? anchor, from: page).intersection(bounds)
        guard !visible.isNull, !visible.isEmpty else { return }

        hideSelectionToolbar()
        let draft = PDFCommentDraft(page: page, anchor: anchor, quote: quote, existing: existing, highlight: highlight)
        let editor = PDFInlineCommentInput(draft: draft)
        editor.textView.save = { [weak self] in self?.commitCommentEditor() }
        editor.textView.cancel = { [weak self] in self?.dismissCommentEditor() }
        editor.onTextChange = { [weak self] in self?.positionCommentEditor() }
        editor.moveHandle.onDrag = { [weak self] in self?.adjustCommentEditor($0, from: $1, by: $2) }
        for handle in editor.resizeHandles { handle.onDrag = editor.moveHandle.onDrag }
        commentEditor = editor
        addSubview(editor, positioned: .above, relativeTo: nil)
        positionCommentEditor()
        commentStyleChanges = draft.$style.dropFirst().sink { [weak self] style in
            self?.positionCommentEditor(style: style)
        }
        workspace.store?.focus(workspace)
        editor.onBeginTextEditing = { [weak workspace] in
            guard let workspace else { return }
            if workspace.store?.pdfCommentOptionsWorkspaceID != workspace.id {
                workspace.store?.pdfCommentOptionsWorkspaceID = workspace.id
            }
        }
        if commentStart == nil && !selectBox { workspace.store?.pdfCommentOptionsWorkspaceID = workspace.id }
        if selectBox { editor.selectBox() } else { editor.editText() }
    }

    private func drawCommentBox(on page: PDFPage, from start: CGPoint, to end: CGPoint, finish: Bool = false) {
        guard workspace?.tool == .note, workspace?.readingLocked == false,
              workspace?.busy == false, page.document === document else { return }
        let anchor = CGRect(x: start.x - 1, y: start.y - 1, width: 2, height: 2)
        let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                         width: abs(end.x - start.x), height: abs(end.y - start.y))
        let drawing = max(box.width, box.height) * scaleFactor >= 4
        if commentEditor == nil { openCommentEditor(page: page, anchor: anchor) }
        guard let editor = commentEditor, editor.draft.page === page, editor.draft.existing == nil else { return }
        let draft = editor.draft
        var style = draft.style
        draft.fitWidthWhileTyping = !drawing
        if drawing {
            style.width = Int(min(1200, box.width).rounded())
            style.automaticHeight = box.height * scaleFactor < 12
            if !style.automaticHeight { style.height = Int(min(1200, box.height).rounded()) }
            draft.position = CGPoint(x: box.minX, y: box.maxY)
        } else {
            style = PDFCommentStyle()
            style.width = 148
            draft.position = start
        }
        draft.style = style.normalized
        if finish, let workspace { workspace.store?.pdfCommentOptionsWorkspaceID = workspace.id }
    }

    private func positionCommentEditor(style: PDFCommentStyle? = nil) {
        guard let editor = commentEditor, !bounds.isEmpty else { return }
        let draft = editor.draft
        let style = (style ?? draft.style).normalized
        let card = commentCardRect(editor, style: style)
        let showsAnchor = draft.position == nil && draft.existing == nil
        editor.isHidden = !card.intersects(bounds) && !(showsAnchor && convert(draft.anchor, from: draft.page).intersects(bounds))
        guard !editor.isHidden else { return }
        let available = bounds.insetBy(dx: 4, dy: 4)
        guard available.width > 0, available.height > 0 else { return }
        let width = min(card.width, available.width)
        let height = min(card.height, available.height)
        let x = min(max(available.minX, card.minX), available.maxX - width)
        let top = min(max(available.minY + height, card.maxY), available.maxY)
        let frame = CGRect(x: x, y: top - height, width: width, height: height)
        if editor.frame != frame { editor.frame = frame }
        editor.applyStyle(style, scale: scaleFactor)
    }

    private func commentCardRect(_ editor: PDFInlineCommentInput, style: PDFCommentStyle) -> CGRect {
        let draft = editor.draft
        let rect = PDFInlineComment.cardBounds(for: editor.content, anchor: draft.anchor, on: draft.page,
                                               style: style, existing: draft.existing, position: draft.position)
        return convert(rect, from: draft.page)
    }

    private func adjustCommentEditor(_ operation: PDFCommentDragHandle.Operation, from frame: CGRect, by delta: CGPoint) {
        guard let editor = commentEditor, editor.draft.supportsStyle,
              workspace?.readingLocked == false, workspace?.busy == false else { return }
        let draft = editor.draft
        let box = draft.page.bounds(for: .cropBox)
        let margin = min(6, box.width / 4, box.height / 4)
        let area = bounds.insetBy(dx: 4, dy: 4).intersection(convert(box.insetBy(dx: margin, dy: margin), from: draft.page))
        guard !area.isNull, !area.isEmpty else { return }

        var style = draft.style.normalized
        let requested: CGRect
        switch operation {
        case .move:
            let size = commentCardRect(editor, style: style).size
            let width = min(size.width, area.width)
            let height = min(size.height, area.height)
            let x = min(max(area.minX, frame.minX + delta.x), max(area.minX, area.maxX - max(width, frame.width)))
            let top = min(max(area.minY + min(area.height, max(height, frame.height)), frame.maxY + delta.y), area.maxY)
            requested = CGRect(x: x, y: top - height, width: width, height: height)
        default:
            let minimum = convert(CGRect(x: 0, y: 0, width: 48, height: 20), from: draft.page).size
            let maximum = convert(CGRect(x: 0, y: 0, width: 1200, height: 1200), from: draft.page).size
            requested = operation.resized(frame, by: delta, in: area,
                minimum: minimum,
                maximum: maximum)
        }
        guard !requested.isEmpty else { return }
        var pageRect = convert(requested, to: draft.page)
        if operation != .move {
            // The editor includes controls. Never save its extra space on an untouched axis.
            let sideways = draft.page.rotation % 180 != 0
            let changesWidth = sideways ? operation.vertical : operation.horizontal
            let changesHeight = sideways ? operation.horizontal : operation.vertical
            let card = PDFInlineComment.cardBounds(for: editor.content, anchor: draft.anchor, on: draft.page,
                                                    style: style, existing: draft.existing, position: draft.position)
            if changesWidth {
                draft.fitWidthWhileTyping = false
                style.width = Int(pageRect.width.rounded())
            } else {
                pageRect.origin.x = card.minX
            }
            if changesHeight {
                style.height = Int(pageRect.height.rounded())
                style.automaticHeight = false
            } else {
                pageRect.origin.y = card.maxY - pageRect.height
            }
        }
        draft.position = CGPoint(x: pageRect.minX, y: pageRect.maxY)
        if operation != .move {
            draft.style = style.normalized
        } else {
            positionCommentEditor()
        }
    }

    @discardableResult
    func commitCommentEditor() -> Bool {
        guard let editor = commentEditor, let workspace else { return true }
        guard !editor.textView.hasMarkedText() else { return false }
        if editor.content.isEmpty {
            dismissCommentEditor()
            return true
        }
        let draft = editor.draft
        guard workspace.saveInlineComment(editor.content, page: draft.page, anchor: draft.anchor, quote: draft.quote,
                                          existing: draft.existing, highlight: draft.highlight, style: draft.style,
                                          position: draft.position) else {
            workspace.status = "评论暂未保存，当前页面无法编辑"
            return false
        }
        dismissCommentEditor()
        clearSelection()
        refreshCommentText(invalidate: true)
        needsDisplay = true
        return true
    }

    private func openClickedComment(_ annotation: PDFAnnotation, on page: PDFPage, event: NSEvent) {
        guard annotation.page === page, let anchor = PDFInlineComment.anchor(of: annotation) else { return }
        let position = convert(event.locationInWindow, from: nil)
        guard annotation.bounds.contains(convert(position, to: page)) else { return }
        openCommentEditor(page: page, anchor: anchor, existing: annotation, selectBox: event.clickCount < 2)
    }

    func dismissCommentEditor() {
        guard let editor = commentEditor else { return }
        commentStart = nil
        commentStyleChanges = nil
        commentEditor = nil
        if window?.firstResponder === editor.textView || window?.firstResponder === editor { window?.makeFirstResponder(self) }
        editor.removeFromSuperview()
        if let workspace, let store = workspace.store, store.pdfCommentOptionsWorkspaceID == workspace.id {
            store.pdfCommentOptionsWorkspaceID = nil
        }
    }

    private func openPageTextEditor(on page: PDFPage, at location: CGPoint) {
        guard let workspace, !workspace.readingLocked, workspace.placingSignature == nil,
              pageTextEditor?.isShown != true, let window, window.isVisible else { return }
        let point = convert(location, to: page)
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.contentViewController = NSHostingController(rootView: PDFPageTextEditor(
            insert: { [weak self, weak workspace, weak page] text, size, color in
                guard let self, let workspace, let page, self.workspace === workspace else {
                    throw FolioError(message: "当前页面已关闭。")
                }
                try workspace.addPageContentText(text, size: size, color: color, on: page, at: point)
                self.dismissPageTextEditor()
                self.window?.makeFirstResponder(self)
            },
            cancel: { [weak self, weak workspace] in
                workspace?.placesPDFContentText = false
                workspace?.status = "已取消添加文字"
                self?.dismissPageTextEditor()
            }
        ).frame(width: 320))
        pageTextEditor = popover
        popover.show(relativeTo: CGRect(x: location.x, y: location.y, width: 1, height: 1), of: self, preferredEdge: .maxX)
    }

    func dismissPageTextEditor() {
        let editor = pageTextEditor
        pageTextEditor = nil
        editor?.close()
    }

    private func captureRegion(_ rect: CGRect, on page: PDFPage) {
        guard let workspace, document === page.document, rect.width > 8, rect.height > 8 else { return }
        let pageRect = convert(rect, to: page).intersection(page.bounds(for: .cropBox))
        guard !pageRect.isNull, !pageRect.isEmpty else { return }
        if workspace.previewsPDFImageExcerpt {
            retainImageExcerptSelection(pageRect, on: page)
            return
        }
        do {
            let png = try PDFImageExcerpt.png(for: pageRect, on: page)
            let size = page.rotation % 180 == 0 ? pageRect.size : CGSize(width: pageRect.height, height: pageRect.width)
            workspace.excerptRegion(imageData: png, size: size, page: page, pageRect: pageRect)
            if !workspace.keepsReadingRegionCapture { workspace.selectTool(.select) }
        } catch {
            workspace.error = error.localizedDescription
        }
    }

    private func retainImageExcerptSelection(_ rect: CGRect, on page: PDFPage) {
        guard workspace?.previewsPDFImageExcerpt == true, page.document === document else { return }
        if !addingImageExcerptSelections { cancelImageExcerptSelections() }
        guard !imageExcerptRegions.contains(where: { $0.page === page && $0.rect == rect }) else { return }
        imageExcerptRegions.append(ImageExcerptRegion(page: page, rect: rect))
        let overlay = ReadingSourceOverlay(pdfView: self, page: page, rects: [rect], color: .systemBlue)
        imageExcerptOverlays.append(overlay)
        addSubview(overlay, positioned: .above, relativeTo: nil)
    }

    func beginAddingImageExcerptSelections() {
        guard !imageExcerptRegions.isEmpty else { return }
        addingImageExcerptSelections = true
        window?.makeFirstResponder(self)
        workspace?.status = "可继续框选其他区域，点「摘录」保存全部选区"
        showImageExcerptSelectionsToolbar()
    }

    func cancelImageExcerptSelections() {
        guard !imageExcerptRegions.isEmpty else { return }
        imageExcerptRegions.removeAll()
        imageExcerptOverlays.forEach { $0.removeFromSuperview() }
        imageExcerptOverlays.removeAll()
        addingImageExcerptSelections = false
        hideSelectionToolbar()
    }

    func saveImageExcerptSelections() {
        guard let workspace, workspace.canQuickPDFExcerpt, workspace.previewsPDFImageExcerpt,
              let store = workspace.store, !imageExcerptRegions.isEmpty else { return }
        guard !store.journal.unreadable else { workspace.error = store.journal.error; return }
        do {
            let captures = try imageExcerptRegions.map { region in
                let index = workspace.document.index(for: region.page)
                guard index != NSNotFound else { throw FolioError(message: "图片选区的来源页已不可用") }
                let png = try PDFImageExcerpt.png(for: region.rect, on: region.page)
                return (png: png, citation: workspace.readingCitation(page: index, rects: [region.rect]))
            }
            var record = ReadingRecord(kind: .image, citations: captures.map(\.citation))
            if captures.count > 1 {
                var extras = ReadingRecordExtras053()
                extras.regions = try captures.dropFirst().map {
                    ReadingRegion053(asset: try store.journal.stageAsset053($0.png), citation: $0.citation)
                }
                record.extras = extras
            }
            store.journal.add(record, image: captures[0].png)
            guard let saved = store.journal.record(record.id) else { return }
            workspace.endReadingRegionCapture()
            let message = captures.count == 1 ? "已保存图片摘录" : "已保存 \(captures.count) 张图片摘录"
            store.revealCapturedExcerpt(saved, message: message, offeringMoreFrom: workspace.id)
            workspace.status = message
        } catch { workspace.recordError(error) }
    }

    private func showImageExcerptSelectionsToolbar() {
        guard let region = imageExcerptRegions.last else { return }
        let toolbar = PDFSelectionActions(
            editable: false, compact: bounds.width < 340, excerpt: { [weak self] in self?.saveImageExcerptSelections() },
            addSelection: addingImageExcerptSelections ? nil : { [weak self] in self?.beginAddingImageExcerptSelections() },
            selectionCount: addingImageExcerptSelections ? imageExcerptRegions.count : nil, selectionUnit: "张",
            cancelSelection: { [weak self] in self?.workspace?.endReadingRegionCapture() },
            note: {}, copy: {}, mark: { _, _, _ in }
        )
        showSelectionToolbar(toolbar, near: convert(region.rect, from: region.page), persistent: true)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let hit, let event = NSApp?.currentEvent, event.type == .leftMouseDown,
              let window, event.window === window, let workspace, !workspace.busy else { return hit }
        if let commentEditor, hit === commentEditor || hit.isDescendant(of: commentEditor) { return hit }
        if let selectionBar, hit === selectionBar || hit.isDescendant(of:selectionBar) { return hit }
        let location = convert(event.locationInWindow,from:nil)
        if let page = page(for: location, nearest: false), placement == nil {
            if commentEditor != nil { return self }
            if workspace.tool == .region { return self }
            if !workspace.readingLocked {
                if workspace.tool == .note { return self }
                if (workspace.tool == .select || workspace.tool == .edit),
                   comment(at: convert(location, to: page), on: page) != nil {
                    return self
                }
            }
        }
        // PDFKit subviews may receive the press. Keep a press on the selected glyphs with the drag source.
        return canDragSelection(at:location,event:event,workspace:workspace) ? self : hit
    }

    private func canDragSelection(at location: NSPoint, event: NSEvent, workspace: Workspace) -> Bool {
        guard workspace.tool == .select, workspace.store?.acceptsPDFExcerptDrop == true,
              placement == nil, event.clickCount == 1,
              event.modifierFlags.intersection([.shift,.control,.option,.command]).isEmpty,
              let page = page(for:location,nearest:false),
              let selected = currentSelection,
              let text = selected.string, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              selected.pages.contains(where:{ $0 === page }) else { return false }
        let point = convert(location,to:page)
        if let annotation = page.annotation(at:point),
           ["Widget","Link","FreeText","Text"].contains(annotation.type ?? "") { return false }
        let lines = selected.selectionsByLine().filter { $0.pages.contains(where:{ $0 === page }) }
        return (lines.isEmpty ? [selected] : lines).contains {
            $0.bounds(for:page).insetBy(dx:-1,dy:-1).contains(point)
        }
    }

    private func startExcerptDrag(with event: NSEvent) {
        guard let workspace, let store = workspace.store, let selection = currentSelection,
              let record = workspace.readingExcerpt(from:selection),
              let drag = store.beginPDFExcerptDrag(record,from:workspace) else { return }
        let item = NSDraggingItem(pasteboardWriter:drag.pasteboardItem())
        let preview = NSImage(size:NSSize(width:230,height:40),flipped:false) { rect in
            FolioAppearance.paperNS.setFill()
            NSBezierPath(roundedRect:rect,xRadius:7,yRadius:7).fill()
            let text = String(record.quote.split(whereSeparator:\.isNewline).first?.prefix(36) ?? "")
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            (text as NSString).draw(in:rect.insetBy(dx:10,dy:11),
                                    withAttributes:[.font:NSFont.systemFont(ofSize:13),.foregroundColor:NSColor.labelColor,.paragraphStyle:style])
            return true
        }
        let point = convert(event.locationInWindow,from:nil)
        item.setDraggingFrame(NSRect(x:point.x-12,y:point.y-20,width:230,height:40),contents:preview)
        let source = PDFExcerptDragSource(store:store,token:drag.token)
        excerptDragSource = source
        beginDraggingSession(with:[item],event:event,source:source).animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseDown(with event: NSEvent) {
        pressedPageText = nil
        commentStart = nil
        excerptDragStart = nil
        hideSelectionToolbar()
        if let workspace { workspace.store?.focus(workspace) }
        guard let workspace, !workspace.busy else { super.mouseDown(with: event); return }
        let wasCommenting = commentEditor != nil
        guard commitCommentEditor() else { return }
        if workspace.isMakingPDF && workspace.previewsCreatedPDF {
            super.mouseDown(with: event)
            return
        }
        let location = convert(event.locationInWindow, from: nil)
        if workspace.isMakingPDF, workspace.placesPDFContentText {
            if let page = page(for: location, nearest: false) { openPageTextEditor(on: page, at: location) }
            return
        }
        if canDragSelection(at:location,event:event,workspace:workspace) {
            excerptDragStart = location
            pressedCard = nil
            return
        }
        if workspace.readingLocked,workspace.tool != .region {
            if let page = page(for:location,nearest:false),let hit = page.annotation(at:convert(location,to:page)),["Widget","FreeText","Text"].contains(hit.type ?? "") { return }
            super.mouseDown(with:event);return
        }
        // Double-clicking a signature placed in this session picks it up to move or resize it.
        if event.clickCount == 2, placement == nil, workspace.tool == .select || workspace.tool == .edit,
           let page = page(for: location, nearest: false),
           let hit = workspace.placedSignature(on: page, at: convert(location, to: page)) {
            workspace.beginMovingSignature(hit.item, in: hit.layer)
            return
        }
        guard let page = page(for: location, nearest: false) else { return }
        let point = convert(location, to: page)
        if placement == nil, workspace.tool == .select || workspace.tool == .edit || workspace.tool == .note,
           let hit = comment(at: point, on: page) {
            if PDFInlineComment.isCard(hit) {
                if workspace.tool != .edit {
                    moving = hit
                    drawingPage = page
                    moveStart = point
                    originalOrigin = hit.bounds.origin
                    didMove = false
                    return
                }
            } else {
                if event.clickCount == 2 {
                    openCommentEditor(page: page, anchor: hit.bounds, existing: hit)
                    return
                }
                if workspace.tool == .note { return }
            }
        }
        switch workspace.tool {
        case .select:
            if page.annotations.contains(where: { $0.type == "Widget" && $0.bounds.contains(point) }) {
                workspace.showPDFForms = true
                return
            }
            // Route editable annotations through our tracked editor so edits are recoverable.
            if let hit = page.annotations.reversed().first(where: { ["FreeText", "Text"].contains($0.type ?? "") && $0.bounds.contains(point) }) {
                workspace.selectAnnotation(hit)
                workspace.tool = .edit
                return
            }
            if event.clickCount == 1, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
               let index = workspace.pageTextIndex(at: point, on: page) {
                pressedPageText = (page, index)
            }
            if let hit = page.annotation(at: point), let id = workspace.cardID(of: hit) { pressedCard = id; pressMoved = false } else { pressedCard = nil }
            super.mouseDown(with: event)
        case .edit:
            let hit = Workspace.visibleAnnotations(on: page).reversed().first { $0.bounds.insetBy(dx: -4, dy: -4).contains(point) }
            workspace.selectAnnotation(hit)
            moving = hit
            drawingPage = page
            moveStart = point
            originalOrigin = hit?.bounds.origin ?? .zero
            didMove = false
        case .note:
            if !wasCommenting {
                commentStart = (page, point)
                drawCommentBox(on: page, from: point, to: point, finish: false)
            }
        case .textBox:
            let text: String
            if workspace.note.isEmpty {
                guard let entered = AnnotationText.ask(note: false) else { return }
                text = entered
            } else {
                text = workspace.note
            }
            let height = AnnotationText.boxHeight(for: text)
            let annotation = PDFAnnotation(bounds: CGRect(x: point.x, y: point.y - height, width: 220, height: height), forType: .freeText, withProperties: nil)
            annotation.contents = text
            annotation.font = NSFont.systemFont(ofSize: 14)
            annotation.fontColor = NSColor(workspace.annotationColor)
            annotation.color = .clear
            page.addAnnotation(annotation)
            workspace.recordAnnotationsAdded([annotation])
            needsDisplay = true
        case .pen, .line, .arrow, .rectangle, .ellipse, .signature:
            workspace.drawingInProgress = true
            // Nothing is recorded until the stroke ends; mouseDown no longer serializes the document.
            drawingPage = page
            points = [point]
            provisional = nil
        case .eraser:
            // Removes the topmost mark whose box holds the click; undo brings it back.
            if let hit = Workspace.visibleAnnotations(on: page).reversed().first(where: { $0.bounds.insetBy(dx: -3, dy: -3).contains(point) }) {
                workspace.selectAnnotation(hit)
                workspace.deleteAnnotation()
                needsDisplay = true
            }
        case .region:
            regionStart = location
            regionPage = page
            regionView.frame = CGRect(origin: location, size: .zero)
            regionView.isHidden = false
        }
    }

    override func mouseDragged(with event: NSEvent) {
        pressedPageText = nil
        if let start = commentStart {
            let end = convert(convert(event.locationInWindow, from: nil), to: start.page)
            drawCommentBox(on: start.page, from: start.point, to: end)
            return
        }
        if let start = excerptDragStart {
            let point = convert(event.locationInWindow,from:nil)
            if hypot(point.x-start.x,point.y-start.y) >= 5 {
                excerptDragStart = nil
                startExcerptDrag(with:event)
            }
            return
        }
        if pressedCard != nil { pressMoved = true }
        if let start = regionStart, let page = regionPage {
            let current = convert(event.locationInWindow, from: nil)
            let requested = CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                                   width: abs(current.x - start.x), height: abs(current.y - start.y))
            let clipped = requested.intersection(convert(page.bounds(for: .cropBox), from: page))
            regionView.frame = clipped.isNull ? .zero : clipped
            return
        }
        if let moving, let page = drawingPage, let workspace {
            let point = convert(convert(event.locationInWindow, from: nil), to: page)
            if !didMove {
                let distance = hypot(point.x - moveStart.x, point.y - moveStart.y) * scaleFactor
                if PDFInlineComment.isCard(moving), distance < 3 { return }
                pendingMove = workspace.beginAnnotationEdit([moving])
                guard !pendingMove.isEmpty else { return }
                didMove = true
            }
            var origin = CGPoint(x: originalOrigin.x + point.x - moveStart.x, y: originalOrigin.y + point.y - moveStart.y)
            if PDFInlineComment.isCard(moving) {
                let area = page.bounds(for: .cropBox).insetBy(dx: 6, dy: 6)
                origin.x = max(area.minX, min(origin.x, area.maxX - moving.bounds.width))
                origin.y = max(area.minY, min(origin.y, area.maxY - moving.bounds.height))
            }
            moving.bounds.origin = origin
            if PDFInlineComment.isCard(moving) { refreshCommentText() }
            needsDisplay = true
            return
        }
        guard let workspace, workspace.tool.draws, let page = drawingPage else { super.mouseDragged(with: event); return }
        let point = convert(convert(event.locationInWindow, from: nil), to: page)
        points.append(point)

        let style = workspace.drawingStrokeStyle
        let stroke = workspace.tool == .pen && !workspace.penHighlighter ? workspace.markerTouch.strokePoints(points) : points
        let color: NSColor = workspace.tool == .signature ? .black : NSColor(workspace.annotationColor)
        let signature = workspace.tool == .signature
        let drawn = signature ? PenStyle(width: 1.6, alpha: 1) : style
        guard let annotation = AnnotationShapes.make(tool: workspace.tool, points: stroke, style: drawn, color: color, fill: workspace.shapeFill,
                                                       constrained: event.modifierFlags.contains(.shift), dashed: workspace.lineDashed) else { return }
        if signature { annotation.userName = "KongFolio Signature" }
        provisional = annotation
        strokePreview.annotation = annotation
        strokePreview.page = page
        strokePreview.needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let textHit = pressedPageText
        pressedPageText = nil
        if let start = commentStart {
            commentStart = nil
            let end = convert(convert(event.locationInWindow, from: nil), to: start.page)
            drawCommentBox(on: start.page, from: start.point, to: end, finish: true)
            return
        }
        if excerptDragStart != nil {
            excerptDragStart = nil
            clearSelection()
            return
        }
        // The selection is final only after PDFView has handled the release.
        defer { DispatchQueue.main.async { [weak self] in self?.finishTextSelection() } }
        if let id = pressedCard {
            pressedCard = nil
            super.mouseUp(with: event)
            if !pressMoved { workspace?.focusCard(id) }
            return
        }
        if regionStart != nil {
            let rect = regionView.frame
            let page = regionPage
            resetExcerptRegion()
            if let page, workspace?.tool == .region { captureRegion(rect, on: page) }
            return
        }
        if let moving {
            let completedDrag = didMove
            let page = drawingPage
            if completedDrag, let workspace {
                let before = workspace.revision
                workspace.commitAnnotationEdit(pendingMove)
                if PDFInlineComment.isCard(moving), before != workspace.revision {
                    workspace.commentRevision = (before, workspace.revision)
                    refreshCommentText(invalidate: true)
                }
            }
            self.moving = nil
            pendingMove = []
            drawingPage = nil
            didMove = false
            if !completedDrag, let page, PDFInlineComment.isCard(moving) {
                openClickedComment(moving, on: page, event: event)
            }
            return
        }
        if drawingPage != nil {
            workspace?.drawingInProgress = false
            if let provisional, let page = drawingPage {
                page.addAnnotation(provisional)
                workspace?.recordAnnotationsAdded([provisional])
            }
            strokePreview.annotation = nil
            strokePreview.needsDisplay = true
            provisional = nil
            points = []
            drawingPage = nil
            needsDisplay = true
        } else {
            super.mouseUp(with: event)
            if let textHit { workspace?.selectPageText(textHit.index, on: textHit.page) }
        }
    }
}
