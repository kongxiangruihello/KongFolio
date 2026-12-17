import AppKit
import PDFKit

extension Workspace {
    func searchHighlightRects(for hit: SearchHit, on page: PDFPage) -> [CGRect] {
        let crop = page.bounds(for: .cropBox)
        if let strips = hit.strips {
            return strips.map { OrderedText.pageRect(forFraction: $0, cropBox: crop, rotation: page.rotation) }
                .map { $0.intersection(crop) }.filter { !$0.isEmpty }
        }
        guard let match = page.selection(for: hit.range) else { return [] }
        let lines = match.selectionsByLine()
        return (lines.isEmpty ? [match] : lines).map { $0.bounds(for: page).intersection(crop) }
            .filter { !$0.isEmpty }
    }

    func resumePDFSearchIfNeeded() {
        guard count > 0, !busy, let previous = searchResume else { return }
        searchResume = nil
        search = previous.query
        if let executed = previous.executedQuery, executed == previous.query { startSearch(resuming:previous) }
    }

    func startSearch(resuming previous: PDFSearchResume? = nil) {
        searchResume = nil
        resetPDFSearch()
        let generation = searchGeneration
        guard !search.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,count>0 else { return }
        let query=search,version=revision;searchMessage="正在搜索…"
        if previous == nil { rememberHomePDFSearch(query:query) }
        var records:[Int:[RecognizedLine]]=[:]
        for i in 0..<count { if let lines=meta(i).ocrRegions,OrderedText.isVertical(lines) { records[i]=lines } }
        let job=Task { [weak self,records] () throws->[SearchHit] in
            guard let self else { throw CancellationError() }
            let data=try await self.snapshotForBackgroundSave().pdf
            try Task.checkCancellation()
            guard self.revision==version,self.search==query else { throw CancellationError() }
            let receive: @Sendable ([SearchHit],Int) -> Void = { [weak self] batch,page in
                Task { @MainActor [weak self] in
                    guard let self,self.searchTask != nil,self.searchGeneration == generation,
                          self.revision == version,self.search == query,batch.count > self.searchResults.count else { return }
                    self.searchResults = batch
                    self.searchMessage = "已搜索到第 \(page) 页，找到 \(batch.count) 处"
                }
            }
            let worker=Task.detached { try ReadingServices.search(data,query:query,records:records,partial:receive) }
            return try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
        };searchTask=job
        Task { [weak self] in
            do {
                let hits=try await job.value
                guard let self,self.searchGeneration == generation else { return }
                self.searchTask = nil
                guard !job.isCancelled,self.revision == version,self.search == query else {
                    self.searchMessage = ""
                    return
                }
                self.searchResults = hits
                if let previous, let page = previous.page {
                    self.searchCursor = hits.firstIndex { $0.page == page && $0.range == previous.range && $0.strips == previous.strips }
                    if previous.revealMatch, let index = self.searchCursor { self.goToSearch(hits[index],remember:false) }
                }
                self.searchMessage=hits.isEmpty ? "没有找到匹配文字。扫描件需先识别文字；请在快捷工具中使用 OCR。" : (hits.count==1000 ? "显示前 1000 处匹配，请缩小范围":"找到 \(hits.count) 处匹配；点击结果跳到原页")
            } catch {
                guard let self, self.searchGeneration == generation else { return }
                self.searchTask = nil
                self.searchMessage = FolioCancellation.matches(error) ? "" : error.localizedDescription
            }
        }
    }
    func resetPDFSearch(message: String = "") {
        revealedSearchHit = nil
        (pdfView as? DrawingPDFView)?.refreshSearchHighlight()
        searchGeneration = UUID()
        searchTask?.cancel()
        searchTask = nil
        searchResults = []
        searchCursor = nil
        searchMessage = message
    }

    func cancelSearch053() { resetPDFSearch(message:"已停止搜索") }
    func goToSearch(_ hit: SearchHit, remember: Bool = true) {
        guard let target = document.page(at: hit.page) else { return }
        searchCursor = searchResults.firstIndex { $0.id == hit.id }
        if remember, let index = searchCursor {
            rememberHomePDFSearch(query:hit.query ?? search,match:.init(page:hit.page,range:hit.range,strips:hit.strips,index:index))
        }
        revealedSearchHit = hit
        selectPage(hit.page, readingReference: true)
        let rects = searchHighlightRects(for: hit, on: target)
        let match = rects.reduce(CGRect.null) { $0.union($1) }
        if !match.isNull {
            readingPoint = CGPoint(x: match.minX, y: match.maxY + 20)
        }
        guard let view = pdfView, view.document === document else { return }
        (view as? DrawingPDFView)?.hideSelectionToolbar()
        view.clearSelection()
        if let readingPoint { view.go(to: PDFDestination(page: target, at: readingPoint)) }
        else { view.go(to: target) }
        (view as? DrawingPDFView)?.refreshSearchHighlight()
    }
    private func rememberHomePDFSearch(query: String, match: HomeReadingSearch.PDFMatch? = nil) {
        guard let path = displayPath else { return }
        HomeReadingSearch(scope:.pdf,query:query,path:path,pdfMatch:match).save(readingDefaults)
    }

    /// Copies the selected text (or the page being read, when nothing is selected) in reading order. On a vertical page
    /// that was recognised here that means a line per column, right to left; PDFKit's own copy would read the columns
    /// left to right. Other selections are copied as PDFKit gives them.
}
