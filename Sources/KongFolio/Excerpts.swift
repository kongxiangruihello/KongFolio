import AppKit
import PDFKit

@MainActor protocol ReadingSourceHighlighting: AnyObject {
    func showSourceHighlight(_ rects:[CGRect],on page:PDFPage,keep:Bool)
    func clearSourceHighlight()
}

extension Workspace {
    /// Marks a highlight in the document as the colouring of an excerpt card.
    static let cardKey = PDFAnnotationKey(rawValue: "KongFolioCard")

    /// Whether the source text of an excerpt is coloured in the document (a setting; on by default).
    static var tintsSources: Bool {
        get { UserDefaults.standard.object(forKey: LayoutKeys.tintSources) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: LayoutKeys.tintSources) }
    }

    /// True when this tab shows the file at `path` (a project, or the file the document was opened from).
    func matches(path: String) -> Bool {
        guard let url = projectURL ?? sourceURL else { return false }
        return ReadingProgress.canonicalPath(url.path) == ReadingProgress.canonicalPath(path)
    }

    private var sourcePath: String { (projectURL ?? sourceURL)?.path ?? "" }

    func sourceReference(page: PDFPage, rects: [CGRect], anchor: String? = nil) -> SourceRef {
        let index = document.index(for: page)
        return SourceRef(path: sourcePath, fileName: displayName, page: max(0, index), pageLabel: ReadingServices.pageLabel(page, index: index), rects: rects, anchor: anchor)
    }

    // MARK: Excerpting

    var canQuickPDFExcerpt: Bool { count > 0 && !busy && !drawingInProgress && placingSignature == nil }

    func togglePDFExcerptTools() {
        guard canQuickPDFExcerpt, !showsPageThumbnails else { return }
        if showsPDFExcerptTools {
            showsPDFExcerptTools = false
        } else {
            if showAnnotationBar { showAnnotationBar = false }
            showsPDFExcerptTools = true
            if let view = pdfView { view.window?.makeFirstResponder(view) }
        }
    }

    func choosePDFTextExcerpt() {
        guard canQuickPDFExcerpt, store != nil, let view = pdfView as? DrawingPDFView else { return }
        if tool == .region { endReadingRegionCapture() }
        preparePDFExcerpt()
        if store?.readingExcerptFeedback?.selectionWorkspaceID == id {
            store?.readingExcerptFeedback?.selectionWorkspaceID = nil
        }
        awaitsPDFExcerptText = true
        view.window?.makeFirstResponder(view)
        status = "在 PDF 中拖选文字，然后选择摘录或增加选区"
        view.finishTextSelection()
    }

    func savePDFTextExcerpt(_ selection: PDFSelection) {
        guard canQuickPDFExcerpt else { return }
        let target = awaitsPDFExcerptText ? pdfExcerptAppendTarget : nil
        if let target, store?.appendablePDFExcerpt(target)?.kind != .excerpt {
            endPDFExcerptSelection()
            status = "这条文字摘录已不可追加"
            return
        }
        if target == nil { preparePDFExcerpt() }
        _ = captureReadingExcerpt(selection, intoReadingDesk: true, appendTo: target)
    }

    func choosePDFImageExcerpt() {
        if tool == .region && previewsPDFImageExcerpt {
            endReadingRegionCapture()
        } else {
            store?.startReadingRegionCapture(from: self, previewBeforeSaving: true)
        }
    }

    func endReadingRegionCapture() {
        showsPDFExcerptTools = false
        selectTool(.select)
        status = "已结束图片摘录"
    }

    func endPDFExcerptSelection() {
        if tool == .region {
            endReadingRegionCapture()
        } else {
            showsPDFExcerptTools = false
            awaitsPDFExcerptText = false
            pdfExcerptAppendTarget = nil
            status = "已结束文字摘录"
        }
    }

    func preparePDFExcerpt() {
        showsPDFExcerptTools = false
        awaitsPDFExcerptText = false
        pdfExcerptAppendTarget = nil
        showsPageThumbnails = false
        if showAnnotationBar { showAnnotationBar = false }
        selectTool(.select)
        if let view = pdfView as? DrawingPDFView {
            view.cancelExcerptSelections()
            view.hideSelectionToolbar()
        }
    }

    /// Sends the selected text to the workspace as a card that remembers its page and position.
    func excerptSelection() {
        guard store != nil else { error = "工作区不可用。"; return }
        guard let selected = pdfView?.currentSelection else { error = "请先在 PDF 中选中文字。扫描页需先 OCR。"; return }
        excerpt(selection: selected)
    }

    func excerpt(selection selected: PDFSelection) {
        if captureReadingExcerpt(selected) { return }
        guard let board = store?.board else { error = "工作区不可用。"; return }
        guard let raw = selected.string, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = "请先在 PDF 中选中文字。扫描页需先 OCR。"
            return
        }
        var first: PDFPage?
        var lines: [(page: PDFPage, selection: PDFSelection, rect: CGRect)] = []
        for line in selected.selectionsByLine() {
            for page in line.pages {
                if first == nil { first = page }
                if page === first { lines.append((page, line, line.bounds(for: page))) }
            }
        }
        guard let page = first ?? selected.pages.first else { error = "无法确定所选文字所在的页面。"; return }
        let anchorLine = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let source = sourceReference(page: page, rects: lines.map(\.rect), anchor: String(anchorLine.prefix(30)))
        let text = ExcerptText.tidy(raw)
        if let existing = board.existingExcerpt(text: text, source: source) {
            board.focus(existing.id)
            showBoardPane()
            status = "这段文字已经在工作区里"
            return
        }
        let id = board.addExcerpt(text: text, source: source)
        if Workspace.tintsSources { tint(cardID: id, color: board.card(id)?.color ?? .yellow, pages: lines.map { ($0.page, $0.rect) }, quote: text) }
        board.focus(id)
        showBoardPane()
        status = "已摘录到工作区"
    }

    /// Sends a captured region of the page (a figure, a table, a scanned passage) to the workspace.
    func excerptRegion(imageData: Data, size: CGSize, page: PDFPage, pageRect: CGRect) {
        let ocrMode = readingRegionOCRMode
        readingRegionOCRMode = nil
        if let store, store.readingMode || keepsReadingRegionCapture {
            guard !store.journal.unreadable else { error = store.journal.error; return }
            let index = document.index(for:page)
            if let id = pdfExcerptAppendTarget {
                guard store.appendablePDFExcerpt(id)?.kind == .image else {
                    endReadingRegionCapture()
                    status = "这条图片摘录已不可追加"
                    return
                }
                do {
                    let asset=try store.journal.stageAsset053(imageData),citation=readingCitation(page:index == NSNotFound ? selection:index,rects:[pageRect])
                    store.journal.editRecord(id) { r in var extras=r.extras ?? ReadingRecordExtras053();extras.regions=(extras.regions ?? [])+[ReadingRegion053(asset:asset,citation:citation)];r.extras=extras;if !r.citations.contains(citation) { r.citations.append(citation) } }
                    if let updated = store.journal.record(id) {
                        let message = "已追加图片，当前共 \((updated.extras?.regions?.count ?? 0) + 1) 张"
                        store.revealCapturedExcerpt(updated, message: message)
                        status = message + "，可继续框选；按 Esc 完成"
                    }
                    return
                } catch { recordError(error);return }
            }
            let record = ReadingRecord(kind:.image,citations:[readingCitation(page:index == NSNotFound ? selection : index,rects:[pageRect])])
            store.journal.add(record,image:imageData)
            if let saved = store.journal.record(record.id) {
                store.revealCapturedExcerpt(saved,message:"已保存图片摘录",offeringMoreFrom:ocrMode == nil ? id : nil)
            }
            if let ocrMode { store.readingImageOCRRequest = ReadingImageOCRRequest(recordID:record.id,mode:ocrMode) }
            if keepsReadingRegionCapture {
                status = "图片摘录已保存，可继续框选；按 Esc 结束"
            } else {
                status = ocrMode == nil ? "图片摘录已保存到阅读记录" : "图片摘录已保存，正在准备文字识别"
            }
            return
        }
        guard let board = store?.board else { error = "工作区不可用。"; return }
        let id = board.addImage(imageData, size: size, source: sourceReference(page: page, rects: [pageRect]))
        if Workspace.tintsSources { tint(cardID: id, color: board.card(id)?.color ?? .blue, pages: [(page, pageRect)], quote: "") }
        board.focus(id)
        showBoardPane()
        status = "已把所选区域摘录到工作区"
    }

    /// Makes sure the workspace pane is visible after an excerpt.
    func showBoardPane() {
        UserDefaults.standard.set(true, forKey: LayoutKeys.board)
    }

    // MARK: Colouring the source

    /// Colours the excerpted text in the document. These are ordinary highlights (they can be undone, are saved with the
    /// project and appear in exported PDFs), marked with the card they belong to.
    private func tint(cardID: UUID, color: CardColor, pages: [(PDFPage, CGRect)], quote: String) {
        var added: [PDFAnnotation] = []
        for (page, rect) in pages {
            let annotation = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
            annotation.color = color.nsColor.withAlphaComponent(0.4)
            annotation.setValue(cardID.uuidString, forAnnotationKey: Workspace.cardKey)
            if !quote.isEmpty { annotation.setValue(quote, forAnnotationKey: ReadingServices.quoteKey) }
            page.addAnnotation(annotation)
            added.append(annotation)
        }
        recordAnnotationsAdded(added)
    }

    private func tintedAnnotations(cardID: UUID) -> [PDFAnnotation] {
        var found: [PDFAnnotation] = []
        for index in 0..<count {
            guard let page = document.page(at: index) else { continue }
            found += page.annotations.filter { ($0.value(forAnnotationKey: Workspace.cardKey) as? String) == cardID.uuidString }
        }
        return found
    }

    /// Takes the colour off the document when its card is deleted (undoable).
    func removeTint(cardID: UUID) {
        let found = tintedAnnotations(cardID: cardID)
        guard !found.isEmpty else { return }
        let edits = beginAnnotationEdit(found)
        found.forEach { $0.page?.removeAnnotation($0) }
        commitAnnotationEdit(edits)
    }

    func recolorTint(cardID: UUID, color: CardColor) {
        let found = tintedAnnotations(cardID: cardID)
        guard !found.isEmpty else { return }
        let edits = beginAnnotationEdit(found)
        found.forEach { $0.color = color.nsColor.withAlphaComponent(0.4) }
        commitAnnotationEdit(edits)
    }

    /// The card a highlight belongs to, if it colours an excerpt.
    func cardID(of annotation: PDFAnnotation) -> UUID? {
        (annotation.value(forAnnotationKey: Workspace.cardKey) as? String).flatMap(UUID.init(uuidString:))
    }

    /// Clicking an excerpt's colour in the document shows its card in the workspace.
    func focusCard(_ id: UUID) {
        if let store, store.journal.record(id) != nil { store.readingRecordID = id; store.openReadingDesk(.excerpts); return }
        guard let board = store?.board, board.card(id) != nil else { return }
        showBoardPane()
        board.focus(id)
    }

    // MARK: Going to a place in the document

    /// Check the recorded page first and keep reader navigation bounded on large PDFs.
    func locate(anchor: String, near index: Int) -> (page: Int, rects: [CGRect])? {
        guard count > 0, !anchor.isEmpty else { return nil }
        let start = max(0,min(index,count - 1))
        let candidates = [start] + (1...min(6,count)).flatMap { [start - $0,start + $0] }
        for index in candidates where (0..<count).contains(index) {
            guard let page = document.page(at:index) else { continue }
            let rects = ReadingSourceRecovery.passageRects(page,anchor:anchor)
            if !rects.isEmpty { return (index,rects) }
        }
        return nil
    }

    /// Scrolls to a place in the document and marks it for a moment.
    func go(to position: ViewPosition, highlighting rects: [CGRect] = [], anchor: String? = nil, keep: Bool = false) {
        guard count > 0 else { pendingView = position; return }
        showsPageThumbnails = false
        rememberJump()
        var target = position
        var marks = rects
        if rects.isEmpty, let anchor, let found = locate(anchor:anchor,near:position.selection), let first = found.rects.first {
            target = ViewPosition(selection:found.page,x:Double(first.minX),y:Double(first.maxY + 36),scale:position.scale)
            marks = found.rects
        }
        selection = max(0, min(target.selection, count - 1))
        selectedPages = [selection]
        readingPoint = target.point
        navigationToken = UUID()
        (pdfView as? ReadingSourceHighlighting)?.clearSourceHighlight()
        flash(marks, on: selection, keep: keep)
    }

    /// For a tab that is still loading: shows the source once the document is on screen.
    func revealWhenReady(_ source: SourceRef) {
        Task { @MainActor [weak self] in
            for _ in 0..<12 {
                if let self, self.pdfView?.document === self.document, self.count > 0 {
                    self.go(to: source.position, highlighting: source.rects, anchor: source.anchor, keep: source.keep == true)
                    return
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            self?.go(to: source.position, highlighting: source.rects, anchor: source.anchor, keep: source.keep == true)
        }
    }

    private func flash(_ rects: [CGRect], on index: Int, keep: Bool = false) {
        guard !rects.isEmpty, let page = document.page(at:index) else { return }
        let token = navigationToken
        DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self,weak page] in
            guard let self, let page, self.navigationToken == token,
                  let view = self.pdfView, view.document === self.document,
                  self.document.index(for:page) == index else { return }
            (view as? ReadingSourceHighlighting)?.showSourceHighlight(rects,on:page,keep:keep)
        }
    }

}

extension WorkspaceStore {
    func appendablePDFExcerpt(_ id: UUID) -> ReadingRecord? {
        guard !journal.unreadable, let record = journal.record(id), record.removed == nil,
              record.kind == .excerpt || record.kind == .image else { return nil }
        return record
    }

    func togglePDFExcerptAppend(_ id: UUID) {
        guard let workspace = commandWorkspace else { return }
        if workspace.pdfExcerptAppendTarget == id {
            workspace.endPDFExcerptSelection()
            return
        }
        guard workspace.canQuickPDFExcerpt, let record = appendablePDFExcerpt(id) else { return }
        if readingExcerptFeedback?.recordID == id { readingExcerptFeedback?.selectionWorkspaceID = nil }
        if record.kind == .image {
            startReadingRegionCapture(from: workspace, continuous: true, appendTo: id)
        } else {
            workspace.preparePDFExcerpt()
            workspace.pdfExcerptAppendTarget = id
            workspace.awaitsPDFExcerptText = true
            workspace.pdfView?.clearSelection()
            if let view = workspace.pdfView { view.window?.makeFirstResponder(view) }
            workspace.status = "拖选文字即可追加到当前摘录；按 Esc 完成"
        }
    }

    func startReadingRegionCapture(ocr: ReadingImageOCRMode? = nil, from source: Workspace? = nil, continuous: Bool = false,
                                   appendTo: UUID? = nil, previewBeforeSaving: Bool = false) {
        guard let workspace = source ?? commandWorkspace, workspace.store === self, workspace.canQuickPDFExcerpt else { return }
        workspace.preparePDFExcerpt()
        workspace.pdfView?.clearSelection()
        if let view = workspace.pdfView { view.window?.makeFirstResponder(view) }
        readingMode = true
        workspace.tool = .region
        workspace.keepsReadingRegionCapture = continuous
        workspace.previewsPDFImageExcerpt = previewBeforeSaving
        workspace.readingRegionOCRMode = ocr
        workspace.pdfExcerptAppendTarget = appendTo
        if previewBeforeSaving {
            if readingExcerptFeedback?.selectionWorkspaceID == workspace.id { readingExcerptFeedback?.selectionWorkspaceID = nil }
            workspace.status = "在 PDF 中框选图片，然后选择摘录或增加选区"
        } else if appendTo != nil {
            workspace.status = "框选图片即可追加到当前摘录；按 Esc 完成"
        } else {
            workspace.status = ocr == nil ? "在 PDF 页面上拖动框选图片，按 Esc 结束" : "在 PDF 页面上拖动框选，保存图片后识别文字"
        }
    }

    /// Takes the reader to a card's source. By default (setting `cardsBeside`) the source document is shown in the right
    /// pane next to the document in front, so the reader keeps their place; otherwise the tab that already shows the file
    /// is brought to the front, or a new tab opens it. Returns false when the file cannot be found.
    @discardableResult func reveal(_ source: SourceRef, beside: Bool? = nil) -> Bool {
        guard source.invalidPage053 != true else { present(FolioError(message:"这条记录的原页已被删除；摘录仍保留，请在资料库重新核对出处"));return false }
        var source = source
        source.path=ReadingDocumentRegistry053.shared(storage).resolve(source.path)
        source.path = library.resolve(ReadingShortcut(path: source.path, title: source.fileName, position: source.position)).path
        guard !source.path.isEmpty else {
            present(FolioError(message: "这张卡片的来源文档没有保存为文件，无法跳转。"))
            return false
        }
        if TextImport.handles(URL(fileURLWithPath: source.path)) {
            openNote(URL(fileURLWithPath: source.path))
            if let note = activeNote, let anchor = source.anchor {
                var cache: [String: String] = [:]
                let body = TextSearchBody.make(note.text, format: note.format)
                if let found = ReadingServices.matches(in: body.text, query: anchor, cache: &cache, limit: 1).first { note.revealSearch(TextSearchBody.sourceRange(found, spans: body.spans)) }
            }
            if activeNote != nil { NotificationCenter.default.post(name:.shelfReadingSourceOpened,object:self) }
            return activeNote != nil
        }
        let wantsBeside = beside ?? (UserDefaults.standard.object(forKey: LayoutKeys.cardsBeside) as? Bool ?? true)
        let position = source.position
        if let workspace = tabs.compactMap(\.workspace).first(where: { $0.matches(path: source.path) }) {
            workspace.beginReadingReference()
            if wantsBeside, let front = activeWorkspace, front.count > 0, front.id != workspace.id {
                showBeside(workspace, source: source, in: front)
                NotificationCenter.default.post(name:.shelfReadingSourceOpened,object:self)
                return true
            }
            if workspace.count == 0 { workspace.pendingView = position; workspace.pendingReveal = source }
            select(workspace.id)
            if workspace.count > 0 { workspace.go(to: position, highlighting: source.rects, anchor: source.anchor, keep: source.keep == true) }
            NotificationCenter.default.post(name:.shelfReadingSourceOpened,object:self)
            return true
        }
        guard FileManager.default.fileExists(atPath: source.path) else {
            present(FolioError(message: "找不到原文件：\(source.path)"))
            return false
        }
        let front = activeWorkspace
        let besideFront = wantsBeside && (front?.count ?? 0) > 0
        let target: Workspace
        if !besideFront, let current = front, current.count == 0, !current.busy, current.sourceURL == nil, current.projectURL == nil { target = current } else { target = addWorkspace() }
        let url = URL(fileURLWithPath: source.path)
        if url.pathExtension.lowercased() == "kongfolio" { target.projectURL = url } else { target.sourceURL = url }
        target.beginReadingReference()
        target.pendingView = position
        target.pendingReveal = source
        if besideFront, let front {
            // The new tab opens in the background; the document in front stays in front.
            select(front.id)
            showBeside(target, source: source, in: front)
            target.load([url])
        } else {
            select(target.id)
            target.load([url])
        }
        NotificationCenter.default.post(name:.shelfReadingSourceOpened,object:self)
        return true
    }

    /// Shows `workspace` in the right pane of `front` and takes it to the card's place.
    private func showBeside(_ workspace: Workspace, source: SourceRef, in front: Workspace) {
        workspace.lastActive = Date()
        front.splitPartner = workspace
        focus(workspace)
        if workspace.count == 0 {
            workspace.pendingView = source.position
            workspace.pendingReveal = source
            workspace.ensureLoaded()
        } else {
            // The pane may have been created just now; wait until its view shows the document, then go to the place.
            workspace.revealWhenReady(source)
        }
    }

    /// Wires the workspace to the documents: deleting or recolouring a card follows in the document's highlight.
    /// Every loaded document is asked, because a document that is not a file (a merged one) cannot be found by path;
    /// a document without that card's colour simply does nothing.
    func connectBoardToDocuments() {
        board.onRemove = { [weak self] card in
            guard card.kind != .note else { return }
            self?.loadedWorkspaces.forEach { $0.removeTint(cardID: card.id) }
        }
        board.onColorChange = { [weak self] card in
            guard card.kind != .note else { return }
            self?.loadedWorkspaces.forEach { $0.recolorTint(cardID: card.id, color: card.color) }
        }
    }

    private var loadedWorkspaces: [Workspace] { tabs.compactMap(\.workspace).filter { $0.count > 0 } }
}
