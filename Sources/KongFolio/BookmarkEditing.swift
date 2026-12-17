import Foundation

/// A bookmark is a reader record. Editing it must not replace the PDF, even on undo.
struct BookmarkChange: Codable {
    let index: Int
    let before: PageBookmark?
    let after: PageBookmark?

    func apply(to items: inout [PageBookmark], undo: Bool, pageCount: Int) -> Bool {
        let old = undo ? after : before
        let new = undo ? before : after
        guard index >= 0, index <= items.count, old != nil || new != nil else { return false }
        if let old {
            guard items.indices.contains(index), items[index] == old else { return false }
        }
        if let new {
            guard (0..<pageCount).contains(new.page) else { return false }
            if let old {
                guard old.id == new.id else { return false }
                items[index] = new
            } else {
                guard !items.contains(where: { $0.id == new.id }) else { return false }
                items.insert(new, at:index)
            }
        } else {
            items.remove(at:index)
        }
        return true
    }
}

enum BookmarkListOrder: String, CaseIterable {
    case added = "添加顺序", page = "页码顺序"

    func rows(_ all: [PageBookmark], query: String) -> [PageBookmark] {
        let trimmed = query.trimmingCharacters(in:.whitespacesAndNewlines)
            .precomposedStringWithCompatibilityMapping
        let matches: [PageBookmark]
        if trimmed.isEmpty { matches = all }
        else if trimmed.first == "#", let number = Int(trimmed.dropFirst()) {
            matches = all.filter { $0.page + 1 == number }
        } else {
            let page = Int(trimmed)
            var cache = [String:String]()
            let token = FoldedText(trimmed, simplify:true, cache:&cache).text as String
            matches = all.filter { item in
                if Task.isCancelled { return false }
                if let page, item.page + 1 == page { return true }
                let label = FoldedText(item.label.precomposedStringWithCompatibilityMapping,
                                       simplify:true, cache:&cache).text as String
                return label.contains(token)
            }
        }
        // Swift's stable sort preserves insertion order for multiple entries on one page.
        return self == .page ? matches.sorted { $0.page < $1.page } : matches
    }
}

extension Workspace {
    func bookmarkPrintedPages(_ query: String) -> Set<Int>? {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCompatibilityMapping
        guard text.first == "@", text.count > 1 else { return nil }
        guard let path = displayPath, let research = store?.research else { return [] }
        return Set(research.pages(path:path,label:String(text.dropFirst()),count:count))
    }

    var canEditBookmarks: Bool {
        count > 0 && !busy && !closingInProgress && unloadWorker == nil && !drawingInProgress && placingSignature == nil
    }

    @discardableResult private func changeBookmark(_ change: BookmarkChange) -> Bool {
        guard canEditBookmarks, change.apply(to:&bookmarks, undo:false, pageCount:count) else { return false }
        pushUndo(.bookmark(change))
        edited(pdfChanged:false)
        return true
    }

    func addBookmark() {
        guard canEditBookmarks, (0..<count).contains(selection) else { return }
        let trimmed = bookmarkName.trimmingCharacters(in:.whitespacesAndNewlines)
        let item = PageBookmark(page:selection, label:trimmed.isEmpty ? "第 \(selection + 1) 页" : trimmed)
        if changeBookmark(BookmarkChange(index:bookmarks.count, before:nil, after:item)) {
            bookmarkName = ""
            sidebarTab = .bookmarks
        }
    }

    @discardableResult func renameBookmark(_ item: PageBookmark, to proposed: String) -> Bool {
        let title = proposed.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty, title != item.label, let index = bookmarks.firstIndex(of:item) else { return false }
        var renamed = item
        renamed.label = title
        return changeBookmark(BookmarkChange(index:index, before:item, after:renamed))
    }

    func deleteBookmark(_ id: UUID) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        changeBookmark(BookmarkChange(index:index, before:bookmarks[index], after:nil))
    }

    func replayBookmark(_ change: BookmarkChange, undo: Bool) -> Bool {
        guard canEditBookmarks else { return false }
        guard change.apply(to:&bookmarks, undo:undo, pageCount:count) else {
            status = "书签已变化，未覆盖当前记录"
            return false
        }
        edited(pdfChanged:false)
        return true
    }
}
