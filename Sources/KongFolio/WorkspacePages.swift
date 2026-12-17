import SwiftUI
import PDFKit
import UniformTypeIdentifiers

extension Workspace {
    // MARK: Pages

    func selectPage(_ index: Int, modifiers: NSEvent.ModifierFlags = [], readingReference: Bool = false, rangeAnchor: Int? = nil) {
        guard index >= 0, index < count else { return }
        if showsPageThumbnails, !readingReference, index == selection, selectedPages == [index],
           modifiers.intersection([.shift, .command]).isEmpty { return }
        if modifiers.isEmpty && (index != selection || readingReference) { rememberJump() }
        if readingReference { beginReadingReference() }
        else { browsingReadingReference = false }
        if modifiers.contains(.shift) {
            let anchor = rangeAnchor ?? selection
            selectedPages = Set(min(anchor, index)...max(anchor, index))
        } else if modifiers.contains(.command) {
            if selectedPages.contains(index) && selectedPages.count > 1 { selectedPages.remove(index) } else { selectedPages.insert(index) }
        } else {
            selectedPages = [index]
        }
        readingPoint = nil
        navigationToken = UUID()
        selection = index
        if showsPageThumbnails { scheduleReadingRecord() }
        else { saveReadingRecord(capture: false) }
        selectedAnnotation = nil
        schedulePositionRecovery()
    }

    func selectRange() {
        report {
            readingPoint = nil
            navigationToken = UUID()
            selectedPages = Set(try PageRange.parse(rangeText, count: count))
            selection = effectivePages.first ?? 0
            scheduleRecovery()
        }
    }

    /// Rebuilds the document in a new page order. All per-page state follows through one remap.
    func rebuild(order: [Int], selected: Set<Int>) {
        if let path=readingJournalPath { store?.journal.remapSources053(path:path,order:order) }
        alignMeta()
        let oldSignatures = signatureEditArchives
        let oldMeta = pageMeta, oldBookmarks = bookmarks, oldOutline = outlineEntries
        let byPage = Dictionary(grouping: oldBookmarks, by: { $0.page })
        let byDestination = Dictionary(grouping: oldOutline, by: { $0.page })
        bookmarks = []
        outlineEntries = []
        for (index, old) in order.enumerated() {
            bookmarks += (byPage[old] ?? []).map { var b = $0; b.id = UUID(); b.page = index; return b }
            outlineEntries += (byDestination[old] ?? []).map { var e = $0; e.id = UUID(); e.page = index; return e }
        }
        readingPoint = nil
        navigationToken = UUID()
        if isMakingPDF {
            arrangeMakingPages(order)
        } else {
            document = DocumentServices.subset(document, indexes: order)
        }
        var remappedSignatures: [Int: SignatureEditArchive] = [:]
        for (index, old) in order.enumerated() { remappedSignatures[index] = oldSignatures[old] }
        restoreSignatureEdits(remappedSignatures)
        pageMeta = order.map { oldMeta.indices.contains($0) ? oldMeta[$0] : PageMeta() }
        ReadingServices.applyOutline(outlineEntries, to: document)
        selectedPages = selected
        selection = selected.sorted().first ?? 0
        changed()
        status = "页面操作完成，共 \(count) 页"
    }

    private func arrangeMakingPages(_ order: [Int]) {
        var seen: Set<Int> = []
        var originals: [Int] = []
        var duplicatePositions: [(target: Int, index: Int)] = []
        for (target, index) in order.enumerated() {
            if seen.insert(index).inserted { originals.append(index) }
            else { duplicatePositions.append((target, index)) }
        }
        guard !duplicatePositions.isEmpty else { arrangeLivePages(originals); return }
        guard let data = cachedPDF, let source = PDFDocument(data: data) else {
            document = DocumentServices.subset(document, indexes: order)
            return
        }
        // Detached pages from the serialized checkpoint retain the fonts used by newly written text.
        let copies = duplicatePositions.compactMap { target, index in
            source.page(at: index).map { (target, $0) }
        }
        guard copies.count == duplicatePositions.count else {
            document = DocumentServices.subset(document, indexes: order)
            return
        }
        arrangeLivePages(originals)
        for (target, page) in copies {
            source.removePage(at: source.index(for: page))
            document.insert(page, at: target)
        }
    }

    private func arrangeLivePages(_ order: [Int]) {
        let retained = Set(order)
        var indices = Array(0..<count)
        for index in indices.reversed() where !retained.contains(index) {
            document.removePage(at: index)
            indices.remove(at: index)
        }
        for (target, index) in order.enumerated() {
            guard let source = indices.firstIndex(of: index), source != target,
                  let page = document.page(at: source) else { continue }
            // PDFKit cannot exchange a page with a newly inserted blank page on every macOS version.
            document.removePage(at: source)
            document.insert(page, at: target)
            indices.remove(at: source)
            indices.insert(index, at: target)
        }
    }

    func move(_ delta: Int) {
        guard !readingLocked else { status = "请先切换到编辑模式";return }
        let selected = Set(effectivePages)
        guard !selected.isEmpty, (delta < 0 ? selected.min()! > 0 : selected.max()! < count - 1) else { return }
        var order = Array(0..<count)
        for index in (delta < 0 ? effectivePages : effectivePages.reversed()) { order.swapAt(index, index + delta) }
        checkpoint()
        rebuild(order: order, selected: Set(selected.map { $0 + delta }))
    }

    @discardableResult func movePages(_ pages: [Int], before target: Int) -> Bool {
        guard !readingLocked, !busy, placingSignature == nil else { return false }
        let moving = pages.sorted()
        let chosen = Set(moving)
        let original = Array(0..<count)
        guard (0...count).contains(target), !moving.isEmpty, chosen.count == moving.count,
              moving.allSatisfy({ (0..<count).contains($0) }) else { return false }
        var order = original.filter { !chosen.contains($0) }
        let insertion = target - moving.prefix(while: { $0 < target }).count
        order.insert(contentsOf: moving, at: insertion)
        guard order != original else { return false }
        checkpoint()
        rebuild(order: order, selected: Set(insertion..<(insertion + moving.count)))
        return true
    }

    func duplicatePages() {
        guard !readingLocked else { status = "请先切换到编辑模式";return }
        guard count > 0 else { return }
        let chosen = effectivePages
        let at = (chosen.last ?? selection) + 1
        var order = Array(0..<count)
        order.insert(contentsOf: chosen, at: at)
        checkpoint()
        rebuild(order: order, selected: Set(at..<(at + chosen.count)))
    }

    func remove() {
        guard !readingLocked else { status = "请先切换到编辑模式";return }
        let chosen = Set(effectivePages)
        guard chosen.count < count else { error = "文档至少保留一页。"; return }
        let next = min(chosen.min() ?? 0, count - chosen.count - 1)
        checkpoint()
        rebuild(order: (0..<count).filter { !chosen.contains($0) }, selected: [next])
    }

    func rotate() {
        guard !readingLocked else { status = "请先切换到编辑模式";return }
        guard count > 0 else { return }
        checkpoint()
        for i in effectivePages {
            updateMeta(i) { meta in
                if let data = meta.ocrOriginal, let source = PDFDocument(data: data), let page = source.page(at: 0) {
                    page.rotation = (page.rotation + 90) % 360
                    meta.ocrOriginal = source.dataRepresentation()
                }
                meta.ocrRegions = meta.ocrRegions?.map { line in
                    var rotated = line
                    rotated.box = CGRect(x: line.box.minY, y: 1 - line.box.maxX, width: line.box.height, height: line.box.width)
                    return rotated
                }
            }
            if let page = document.page(at: i) { page.rotation = (page.rotation + 90) % 360 }
        }
        changed()
    }
}
