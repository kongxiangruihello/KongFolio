import SwiftUI
import PDFKit
import UniformTypeIdentifiers

extension Workspace {
    // MARK: Per-page metadata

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
