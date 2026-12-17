import AppKit
import PDFKit

struct ReadingTrail {
    private(set) var back = [ViewPosition]()
    private(set) var forward = [ViewPosition]()
    mutating func push(_ position: ViewPosition) {
        if back.last != position { back.append(position) }
        if back.count > 100 { back.removeFirst() }
        forward.removeAll()
    }
    mutating func step(from current: ViewPosition, backward: Bool) -> ViewPosition? {
        if backward {
            guard let previous = back.popLast() else { return nil }
            forward.append(current)
            return previous
        }
        guard let next = forward.popLast() else { return nil }
        back.append(current)
        return next
    }
}
extension Workspace {
    func rememberJump() {
        guard count > 0, !busy, !showsPageThumbnails else { return }
        captureReadingPosition(scheduleSave:false)
        trail.push(ViewPosition(selection:selection, x:readingPoint.map{Double($0.x)}, y:readingPoint.map{Double($0.y)}, scale:readingScale))
    }
    func followTrail(backward: Bool) {
        guard !busy, count > 0 else { return }
        let current = currentViewPosition()
        guard let target = trail.step(from:current,backward:backward) else { return }
        showsPageThumbnails = false
        browsingReadingReference = false
        selection = min(max(0,target.selection),count-1)
        selectedPages = [selection]
        readingPoint = target.point
        readingScale = target.scale
        selectedAnnotation = nil
        navigationToken = UUID()
        saveReadingRecord(capture:false)
    }
    func copyBookReference(page: Int? = nil, pasteboard: NSPasteboard = .general) {
        let index = page ?? selection
        guard (0..<count).contains(index) else { status = "当前页已失效"; return }
        let source = readingCitation(page:index,trackVisual:false,trackIdentity:false)
        let text = ReadingExportOrdering.citation(source)
        pasteboard.clearContents()
        guard pasteboard.setString(text,forType:.string) else { status = "无法写入剪贴板"; return }
        status = source.source.pageLabel == nil ? "已复制出处，仅含 PDF 页序，印刷页码待核对" : "已复制该页出处"
    }
    func restoreBookPanel() {
        guard let path = progressPath else { return }
        let saved = ReadingProgress.load(path:path,defaults:readingDefaults)
        let raw = pendingReaderPane ?? saved.sidebar
        sidebarTab = raw.flatMap(SidebarTab.init(rawValue:)) ?? .pages
        bookSidebarWidth = min(300,max(180,pendingReaderWidth ?? saved.panelWidth ?? 240))
        pendingReaderPane = nil
        pendingReaderWidth = nil
    }
    func restoreGroupSearch(_ book:ReadingGroup.Book) {
        pendingReaderPane = book.pane
        pendingReaderWidth = book.panelWidth
        if count > 0 { restoreBookPanel() }
        guard let query = book.query else { return }
        searchResume = PDFSearchResume(query:query,executedQuery:query,page:book.matchPage,range:book.range,strips:book.strips)
        if count > 0 { resumePDFSearchIfNeeded() }
    }
}
extension WorkspaceStore {
    func searchWholeShelf() {
        guard !folderSearch.running else { showFolderSearch = true; return }
        folderSearch.scope = .library
        folderSearch.libraryFiles = library.books.map{URL(fileURLWithPath:$0.path)}
        folderSearch.includeAnnotations = true
        showFolderSearch = true
    }
    func arrangeRestoredBooks(_ workspaces:[Workspace]) {
        let ids = Set(workspaces.map(\.id))
        let positions = tabs.indices.filter { ids.contains(tabs[$0].id) }
        guard ids.count == workspaces.count, positions.count == workspaces.count else { return }
        orderReaderTabs(positions,workspaces)
    }
}
