import AppKit
import PDFKit

/// The background PDFKit instance never shares live pages with the editor.
actor ReaderPageRenderer {
    private var lastRevision: UUID?
    private var cached: PDFDocument?
    func image(bytes: Data, revision: UUID, page: Int, dimension: CGFloat) throws -> CGImage {
        try Task.checkCancellation()
        if revision != lastRevision || cached == nil {
            cached = PDFDocument(data:bytes)
            lastRevision = revision
        }
        guard let source = cached?.page(at:page) else { throw FolioError(message:"缩略图页码无效") }
        let result = try autoreleasepool { try DocumentServices.render(source,maxDimension:dimension) }
        try Task.checkCancellation()
        return result
    }
}
extension Workspace {
    func renderThumbnail(_ index:Int) async throws -> CGImage {
        guard index >= 0, index < count else { throw CancellationError() }
        let low = store?.constrainedMemory == true || thumbnails.limitMB <= 2
        if let bytes = cachedPDF, hiddenKinds.isEmpty, !low, count >= 80 {
            let reader = pageRenderer ?? ReaderPageRenderer()
            pageRenderer = reader
            return try await reader.image(bytes:bytes,revision:revision,page:index,dimension:310)
        }
        guard let data = autoreleasepool(invoking:{ DocumentServices.subset(document,indexes:[index]).dataRepresentation() }) else {
            throw FolioError(message:"缩略图读取失败")
        }
        return try await ThumbnailRenderer.shared.render(data,maxDimension:low ? 180 : 310)
    }
    func warmThumbnails(near index:Int) {
        guard count >= 80, cachedPDF != nil, hiddenKinds.isEmpty, store?.constrainedMemory != true else { return }
        thumbnailWarmup?.cancel()
        let version = revision
        let offsets = thumbnails.limitMB <= 4 ? [1] : (thumbnails.limitMB < 16 ? [1,-1] : [1,2,-1,3])
        thumbnailWarmup = Task(priority:.utility) { [weak self] in
            do {
                try await Task.sleep(nanoseconds:110_000_000)
                for offset in offsets {
                    try Task.checkCancellation()
                    guard let self, self.revision == version, self.store?.constrainedMemory != true else { return }
                    let i = index + offset
                    guard (0..<self.count).contains(i) else { continue }
                    let key = self.thumbnailKey(i)
                    guard self.thumbnails.image(for:key) == nil else { continue }
                    let cg = try await self.renderThumbnail(i)
                    try Task.checkCancellation()
                    guard self.revision == version, key == self.thumbnailKey(i) else { return }
                    self.thumbnails.put(NSImage(cgImage:cg,size:.zero),key:key,cost:cg.bytesPerRow * cg.height)
                }
            } catch { /* Prefetch is optional. Visible pages can render on demand. */ }
        }
    }
}
