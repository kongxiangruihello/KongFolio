import SwiftUI
import Combine
import PDFKit

struct PDFCanvas: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        NativePDFCanvas(workspace: workspace)
            .overlay(alignment: .topLeading) {
                if !workspace.isMakingPDF, let store = workspace.store {
                    PDFExcerptSelectionPrompt(store: store, workspace: workspace)
                        .padding(12)
                }
            }
    }
}

private struct NativePDFCanvas: NSViewRepresentable {
    @ObservedObject var workspace: Workspace
    func makeNSView(context: Context) -> ReadingPDFContainer {
        let view = DrawingPDFView(); view.workspace = workspace; view.autoScales = true; view.displayMode = .singlePageContinuous; view.displayDirection = .vertical; view.backgroundColor = FolioAppearance.deskNS
        view.registerForDraggedTypes(view.registeredDraggedTypes + [.fileURL])
        workspace.pdfView = view
        let coordinator = context.coordinator
        coordinator.observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak view, weak coordinator] _ in
            MainActor.assumeIsolated { coordinator?.schedulePosition(view: view, workspace: view?.workspace) }
        }
        return ReadingPDFContainer(pdfView: view)
    }
    func updateNSView(_ container: ReadingPDFContainer, context: Context) {
        guard let view = container.pdfView else { return }
        if view.workspace !== workspace {
            view.dismissCommentEditor()
            if let previous = view.workspace, previous.pdfView === view { previous.pdfView = nil }
            context.coordinator.resetPosition()
            view.clearSourceHighlight()
            view.clearSearchHighlight()
            view.cancelExcerptSelections()
            view.cancelImageExcerptSelections()
        }
        workspace.pdfView = view
        if !workspace.placesPDFContentText { view.dismissPageTextEditor() }
        if workspace.showsPageThumbnails || (workspace.tool != .select && !workspace.previewsPDFImageExcerpt) {
            view.cancelExcerptSelections()
            view.cancelImageExcerptSelections()
            view.hideSelectionToolbar()
        }
        view.workspace = workspace
        let replaced = view.document !== workspace.document
        let display: PDFDisplayMode
        if workspace.isMakingPDF {
            display = .singlePage
        } else {
            switch workspace.readingLayout {
            case .single: display = .singlePage
            case .twoUp: display = .twoUp
            case .continuous: display = .singlePageContinuous
            }
        }
        view.backgroundColor = FolioAppearance.deskNS
        let layoutChanged = view.displayMode != display
        if replaced {
            view.clearSourceHighlight()
            view.clearSearchHighlight()
            view.cancelExcerptSelections()
            view.cancelImageExcerptSelections()
            view.dismissCommentEditor()
            view.dismissPageTextEditor()
            if layoutChanged { view.displayMode = display }
            view.document = workspace.document
            workspace.loadReadingRulerIfNeeded()
            context.coordinator.navigation = nil
        }
        // Keep PDFKit attached, but apply only the final page selection when the reader is visible.
        guard !workspace.showsPageThumbnails else { return }
        view.refreshReadingRuler()
        if layoutChanged && !replaced { view.displayMode = display }
        if replaced || layoutChanged || context.coordinator.navigation != workspace.navigationToken {
            if let scale = workspace.readingScale { view.autoScales = false; view.scaleFactor = scale } else { view.autoScales = true }
            if let page = workspace.page {
                if let point = workspace.readingPoint { view.go(to: PDFDestination(page: page, at: point)) }
                else { view.go(to: page) }
            }
            context.coordinator.navigation = workspace.navigationToken
        }
        if workspace.isMakingPDF {
            if !view.contentFilters.isEmpty { view.contentFilters = [] }
        } else if view.contentFilters.isEmpty == workspace.nightReading {
            workspace.applyNightReading()
        }
        if context.coordinator.revision != workspace.revision {
            // PDFKit already lays out an assigned document or a new display mode.
            let change = workspace.commentRevision
            let commentOnly = change?.before == context.coordinator.revision && change?.after == workspace.revision
            if !replaced && !layoutChanged && !commentOnly { view.layoutDocumentView() }
            view.refreshCommentText(invalidate: true)
            context.coordinator.revision = workspace.revision
        }
        context.coordinator.observeScroll(view: view)
        view.refreshPageTextSelection()
        view.refreshSearchHighlight()
        if replaced || layoutChanged { view.needsDisplay = true }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    static func dismantleNSView(_ container: ReadingPDFContainer, coordinator: Coordinator) {
        coordinator.stop()
        guard let view = container.pdfView else { return }
        if let workspace = view.workspace, workspace.pdfView === view { workspace.pdfView = nil }
        view.releaseReadingResources()
        view.removeFromSuperview(); container.pdfView = nil
    }
    // Notification callbacks run on the main queue; all mutable access is on MainActor.
    final class Coordinator: @unchecked Sendable {
        var navigation: UUID?
        var scrollObserver: NSObjectProtocol?
        var revision: UUID?
        var observer: NSObjectProtocol?
        weak var clip: NSClipView?
        private weak var visitedPage: PDFPage?
        private var positionTask: Task<Void, Never>?
        @MainActor func schedulePosition(view: DrawingPDFView?, workspace: Workspace?) {
            guard positionTask == nil else { return }
            positionTask = Task { @MainActor [weak self, weak view, weak workspace] in
                // Coalesce PDFKit's page and scroll notifications into one update per turn.
                await Task.yield()
                guard !Task.isCancelled, let self else { return }
                self.positionTask = nil
                guard let view, let workspace,
                      !workspace.showsPageThumbnails,
                      workspace.pdfView === view, view.document === workspace.document,
                      let page = view.currentPage else { return }
                workspace.recordFirstReaderLayout(view)
                let index = workspace.document.index(for: page)
                guard index != NSNotFound else { return }
                if index != workspace.selection {
                    workspace.selection = index
                    if workspace.selectedPages.count <= 1 { workspace.selectedPages = [index] }
                    workspace.schedulePositionRecovery()
                }
                if self.visitedPage !== page { self.visitedPage = page; workspace.noteVisit(index) }
                workspace.captureReadingPosition(); view.refreshReadingRuler()
            }
        }
        @MainActor func observeScroll(view: DrawingPDFView) {
            let current = view.documentView?.enclosingScrollView?.contentView
            guard current !== clip else { return }
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
            scrollObserver = nil; clip = current
            guard let current else { return }
            current.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: current, queue: .main) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    view?.refreshSourceHighlight()
                    self?.schedulePosition(view:view,workspace:view?.workspace)
                }
            }
        }
        func resetPosition() {
            positionTask?.cancel(); positionTask = nil; visitedPage = nil
            navigation = nil; revision = nil
        }
        func stop() {
            resetPosition()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
            observer = nil; scrollObserver = nil; clip = nil; visitedPage = nil
        }
        deinit { stop() }
    }
}
/// SwiftUI can cache a representable's root NSView. Keep the expensive PDFKit child detachable.
final class ReadingPDFContainer: NSView {
    var pdfView: DrawingPDFView?
    init(pdfView: DrawingPDFView) {
        self.pdfView = pdfView
        super.init(frame: .zero)
        pdfView.frame = bounds; pdfView.autoresizingMask = [.width, .height]
        addSubview(pdfView)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}
