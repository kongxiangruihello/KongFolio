import SwiftUI
import PDFKit
import UniformTypeIdentifiers

extension Workspace {
    // MARK: Per-page metadata

    /// Start with the requested page. Sparse books should not pay three
    /// full passes over blank pages. Page metadata follows structural edits.
    func installReadingPages(_ archive: ProjectArchive, deferred:[Int:String] = [:]) {
        let target = pendingView?.selection ?? pendingReveal?.page ?? selection
        let originals = archive.ocrOriginals ?? [:]
        let regions = archive.ocrRegions ?? [:]
        let ids = archive.readingPageIDs053 ?? [:]
        var pages = Array(repeating:PageMeta(),count:count)
        if pages.indices.contains(target) {
            pages[target] = PageMeta(ocrOriginal:originals[target],ocrRegions:regions[target],readingID053:ids[target])
        }
        for (i,encoded) in deferred where pages.indices.contains(i) {
            pages[i] = PageMeta(ocrRegions:regions[i],readingID053:ids[i],deferredOriginal:encoded)
        }
        for (i,data) in originals where i != target && pages.indices.contains(i) { pages[i].ocrOriginal = data }
        for (i,lines) in regions where i != target && pages.indices.contains(i) { pages[i].ocrRegions = lines }
        for (i,id) in ids where i != target && pages.indices.contains(i) { pages[i].readingID053 = id }
        pageMeta = pages
    }

    func alignMeta() {
        if pageMeta.count < count { pageMeta += Array(repeating: PageMeta(), count: count - pageMeta.count) }
        else if pageMeta.count > count { pageMeta.removeLast(pageMeta.count - count) }
    }

    func meta(_ index: Int) -> PageMeta { pageMeta.indices.contains(index) ? pageMeta[index] : PageMeta() }

    func updateMeta(_ index: Int, _ change: (inout PageMeta) -> Void) {
        alignMeta()
        guard pageMeta.indices.contains(index) else { return }
        change(&pageMeta[index])
    }

    var ocrOriginals: [Int: Data] {
        get { metaDictionary(\.ocrOriginal) }
        set { setMetaDictionary(\.ocrOriginal, newValue) }
    }
    var ocrRegions: [Int: [RecognizedLine]] {
        get { metaDictionary(\.ocrRegions) }
        set { setMetaDictionary(\.ocrRegions, newValue) }
    }

    private func metaDictionary<T>(_ key: KeyPath<PageMeta, T?>) -> [Int: T] {
        var result: [Int: T] = [:]
        for (index, meta) in pageMeta.enumerated() { if let value = meta[keyPath: key] { result[index] = value } }
        return result
    }

    private func setMetaDictionary<T>(_ key: WritableKeyPath<PageMeta, T?>, _ values: [Int: T]) {
        let needed = max(count, (values.keys.max() ?? -1) + 1)
        if pageMeta.count < needed { pageMeta += Array(repeating: PageMeta(), count: needed - pageMeta.count) }
        for index in pageMeta.indices { pageMeta[index][keyPath: key] = values[index] }
    }
}
