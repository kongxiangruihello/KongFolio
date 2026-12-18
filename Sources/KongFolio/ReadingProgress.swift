import Foundation

extension Notification.Name {
    static let shelfReadingProgressChanged = Notification.Name("KongFolio.shelfReadingProgressChanged")
    static let shelfReadingSourceOpened = Notification.Name("KongFolio.shelfReadingSourceOpened")
}

/// Which pages of a book have been read, kept per file, so the reader can see how far they are and where to go on.
struct ReadingProgress: Equatable, Codable {
    var visited: Set<Int> = []
    var last = 0
    /// When a page was last counted as read (0.34), so KongSeek can list recently read books.
    var date: Date? = nil
    /// Pages in the document at that time (0.34), for “读到第 N 页 / 共 M 页” in KongSeek.
    var pages = 0
    var x: Double? = nil
    var y: Double? = nil
    var scale: Double? = nil
    var layout: ReadingLayout? = nil
    var title: String? = nil
    var bookmark: Data? = nil
    var pageLabel: String? = nil
    var sidebar: String? = nil
    var panelWidth: Double? = nil

    struct Chapter: Equatable {
        var title: String
        var depth: Int
        var firstPage: Int
        var pageCount: Int
        var visitedCount: Int
        var fraction: Double { pageCount == 0 ? 0 : Double(visitedCount) / Double(pageCount) }
    }

    func fraction(pageCount: Int) -> Double {
        pageCount == 0 ? 0 : Double(visited.filter { $0 < pageCount }.count) / Double(pageCount)
    }

    /// The first page after `page` that has not been read (wrapping round to the start), or nil when all have been.
    func nextUnread(after page: Int, pageCount: Int) -> Int? {
        guard pageCount > 0 else { return nil }
        for offset in 1...pageCount {
            let candidate = (page + offset) % pageCount
            if !visited.contains(candidate) { return candidate }
        }
        return nil
    }

    /// Each chapter of the table of contents (to the next entry of the same or a higher level) with how much of it has been read.
    static func chapters(outline: [OutlineEntry], visited: Set<Int>, pageCount: Int) -> [Chapter] {
        let entries = outline.enumerated().sorted { ($0.element.page, $0.offset) < ($1.element.page, $1.offset) }.map(\.element)
        var result: [Chapter] = []
        for (index, entry) in entries.enumerated() {
            let end = entries[(index + 1)...].first { $0.depth <= entry.depth }?.page ?? pageCount
            let count = max(0, min(end, pageCount) - entry.page)
            let read = visited.filter { $0 >= entry.page && $0 < min(end, pageCount) }.count
            result.append(Chapter(title: entry.label, depth: entry.depth, firstPage: entry.page, pageCount: count, visitedCount: read))
        }
        return result
    }

    // MARK: Storage

    /// {0,1,2,3,7} → "0-3,7"
    static func encode(_ pages: Set<Int>) -> String {
        var parts: [String] = []
        var run: (start: Int, end: Int)?
        for page in pages.sorted() {
            if let current = run, page == current.end + 1 { run = (current.start, page); continue }
            if let current = run { parts.append(current.start == current.end ? "\(current.start)" : "\(current.start)-\(current.end)") }
            run = (page, page)
        }
        if let current = run { parts.append(current.start == current.end ? "\(current.start)" : "\(current.start)-\(current.end)") }
        return parts.joined(separator: ",")
    }

    static func decode(_ text: String) -> Set<Int> {
        var pages = Set<Int>()
        for part in text.split(separator: ",") {
            let bounds = part.split(separator: "-").compactMap { Int($0) }
            if bounds.count == 1 { pages.insert(bounds[0]) }
            else if bounds.count == 2, bounds[0] <= bounds[1], bounds[1] - bounds[0] < 100_000 { pages.formUnion(bounds[0]...bounds[1]) }
        }
        return pages
    }

    private static func key(_ path: String) -> String { "KongFolio.progress." + path }
    static func canonicalPath(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path }

    static func load(path: String, defaults: UserDefaults = .standard) -> ReadingProgress {
        guard let stored = defaults.dictionary(forKey: key(path)) ?? defaults.dictionary(forKey: key(canonicalPath(path))) else { return ReadingProgress() }
        return decodeStored(stored)
    }
    static func decodeStored(_ stored: [String:Any]) -> Self {
        return ReadingProgress(visited: decode(stored["visited"] as? String ?? ""), last: stored["last"] as? Int ?? 0,
                               date: (stored["date"] as? Double).map { Date(timeIntervalSince1970: $0) }, pages: stored["pages"] as? Int ?? 0,
                               x: finite(stored["x"] as? Double), y: finite(stored["y"] as? Double),
                               scale: validScale(stored["scale"] as? Double),
                               layout: (stored["layout"] as? String).flatMap(ReadingLayout.init(rawValue:)), title: stored["title"] as? String, bookmark: stored["bookmark"] as? Data, pageLabel: stored["pageLabel"] as? String, sidebar: stored["sidebar"] as? String, panelWidth:finite(stored["panelWidth"] as? Double))
    }

    /// Stored as a plain dictionary under "KongFolio.progress.<path>" in KongFolio's preferences; KongSeek reads
    /// the same keys (visited, last, date, pages), so keep them stable.
    func save(path: String, defaults: UserDefaults = .standard) {
        var stored: [String: Any] = ["visited": Self.encode(visited), "last": last]
        if let date { stored["date"] = date.timeIntervalSince1970 }
        if pages > 0 { stored["pages"] = pages }
        if let x = Self.finite(x), let y = Self.finite(y) { stored["x"] = x; stored["y"] = y }
        if let scale = Self.validScale(scale) { stored["scale"] = scale }
        if let layout { stored["layout"] = layout.rawValue }
        if let title { stored["title"] = title }
        if let bookmark { stored["bookmark"] = bookmark }
        if let pageLabel { stored["pageLabel"] = pageLabel }
        if let sidebar { stored["sidebar"] = sidebar }
        if let panelWidth, panelWidth.isFinite { stored["panelWidth"] = panelWidth }
        defaults.set(stored, forKey: Self.key(path))
        let canonical = Self.canonicalPath(path)
        if canonical != path { defaults.set(stored, forKey: Self.key(canonical)) }
    }

    /// The page to reopen at: the last page read, when it is past the first page and still in the document.
    func resumePage(pageCount: Int) -> Int? {
        last > 0 && last < pageCount ? last : nil
    }

    static func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
    static func validScale(_ value: Double?) -> Double? { value.flatMap { $0.isFinite && $0 > 0 && $0 <= 64 ? $0 : nil } }
    func resumePosition(pageCount: Int) -> ViewPosition? {
        guard pageCount > 0, last >= 0, last < pageCount, date != nil || !visited.isEmpty else { return nil }
        return ViewPosition(selection: last, x: Self.finite(x), y: Self.finite(y), scale: Self.validScale(scale))
    }
    struct HistoryItem: Identifiable {
        var path: String
        var progress: ReadingProgress
        var id: String { path }
        var title: String { progress.title ?? URL(fileURLWithPath: path).lastPathComponent }
    }
    static func history(defaults: UserDefaults = .standard) -> [HistoryItem] { history(snapshot:defaults.dictionaryRepresentation()) }
    private static let removedHistoryKey = "KongFolio.removedReadingHistory"

    static func setHistoryRemoved(_ paths:Set<String>, removed:Bool, defaults:UserDefaults) {
        var hidden = Set(defaults.stringArray(forKey:removedHistoryKey) ?? [])
        guard removed || !hidden.isEmpty else { return }
        let keys = Set(paths.map(canonicalPath))
        if removed { hidden.formUnion(keys) } else { hidden.subtract(keys) }
        defaults.set(hidden.sorted(),forKey:removedHistoryKey)
    }

    static func history(snapshot: [String:Any], includingRemoved:Bool = false) -> [HistoryItem] {
        let prefix = "KongFolio.progress."
        let hidden = includingRemoved ? [] : Set(snapshot[removedHistoryKey] as? [String] ?? [])
        var unique: [String:HistoryItem] = [:]
        for key in snapshot.keys.sorted() where key.hasPrefix(prefix + "/") {
            guard let stored = snapshot[key] as? [String:Any] else { continue }
            let path = String(key.dropFirst(prefix.count)), progress = decodeStored(stored)
            guard progress.last >= 0, progress.date != nil || !progress.visited.isEmpty else { continue }
            let identity = canonicalPath(path), record = HistoryItem(path:path,progress:progress)
            guard !hidden.contains(identity) else { continue }
            if let old = unique[identity], (old.progress.date ?? .distantPast) >= (record.progress.date ?? .distantPast) { continue }
            unique[identity] = record
        }
        return unique.values.sorted { a,b in
            if a.progress.date != b.progress.date { return (a.progress.date ?? .distantPast) > (b.progress.date ?? .distantPast) }
            return a.path < b.path
        }
    }
    static func clear(path: String, defaults: UserDefaults = .standard) {
        let prefix = "KongFolio.progress.", canonical = canonicalPath(path)
        for storedKey in defaults.dictionaryRepresentation().keys where storedKey.hasPrefix(prefix + "/") {
            if canonicalPath(String(storedKey.dropFirst(prefix.count))) == canonical { defaults.removeObject(forKey: storedKey) }
        }
    }
}

extension Workspace {
    var progressPath: String? { (projectURL ?? sourceURL)?.path }

    func beginReadingReference() {
        if !browsingReadingReference { saveReadingRecord(updateDate:false) }
        readingSaveTask?.cancel()
        progressTask?.cancel()
        browsingReadingReference = true
    }

    /// Location is saved immediately; only the visited-page count waits for a deliberate pause.
    func noteVisit(_ index: Int) {
        guard !browsingReadingReference, index == selection, (0..<count).contains(index), let path = progressPath else { return }
        saveReadingRecord()
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, self.progressPath == path, self.selection == index, index < self.count else { return }
            self.saveReadingRecord(markVisited: true)
        }
    }
    func scheduleReadingRecord() {
        guard let path = progressPath, count > 0 else { return }
        readingSaveTask?.cancel()
        readingSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self, self.progressPath == path else { return }
            self.saveReadingRecord()
        }
    }
    func saveReadingRecord(capture: Bool = true, markVisited: Bool = false, updateDate:Bool = true, finishing: Bool = false) {
        guard !browsingReadingReference, let path = progressPath, count > 0, (0..<count).contains(selection) else { return }
        if finishing { readingSaveTask?.cancel(); readingSaveTask = nil }
        if capture { captureReadingPosition(scheduleSave: false, scheduleRecovery: !finishing) }
        var record = ReadingProgress.load(path: path, defaults: readingDefaults)
        let previous = record
        record.last = selection; record.pages = count; record.title = displayName
        record.pageLabel = printedPageLabel(selection)
        record.sidebar = sidebarTab.rawValue
        record.panelWidth = bookSidebarWidth
        record.x = readingPoint.map { Double($0.x) }; record.y = readingPoint.map { Double($0.y) }
        record.scale = readingScale; record.layout = readingLayout
        if !finishing, record.bookmark == nil, readingBookmarkTask == nil {
            readingBookmarkTask = Task { [weak self] in
                let bytes = await Task.detached(priority:.utility) { try? URL(fileURLWithPath:path).bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil) }.value
                guard let self else { return }; defer { self.readingBookmarkTask = nil }
                guard !Task.isCancelled, self.progressPath == path, self.count > 0, let bytes else { return }
                var latest = ReadingProgress.load(path:path,defaults:self.readingDefaults); latest.bookmark = bytes
                latest.save(path:path,defaults:self.readingDefaults); self.readingProgress = latest
            }
        }
        if markVisited { record.visited.insert(selection) }
        // Avoid re-encoding the visited-page set for duplicate scroll callbacks.
        if updateDate && (finishing || previous != record || (record.date?.timeIntervalSinceNow ?? -60) < -15) {
            record.date = Date()
        }
        readingProgress = record; progressLoadedFor = path
        if previous != record { record.save(path:path,defaults:readingDefaults) }
        if let store, let entry = store.readingBatchEntry(for:self) {
            let position = ViewPosition(selection:selection,x:record.x,y:record.y,scale:record.scale)
            store.updateBatchEntry(entry.id) {
                $0.position = position
                if finishing && $0.status == .pending { $0.status = .finished }
            }
        }
        NotificationCenter.default.post(name:.shelfReadingProgressChanged,object:self,userInfo:["path":path,"progress":record])
    }
    func refreshProgress() {
        guard let path = progressPath else { readingProgress = ReadingProgress(); return }
        readingProgress = ReadingProgress.load(path: path, defaults: readingDefaults)
        progressLoadedFor = path
    }
    func clearProgress() {
        progressTask?.cancel(); readingSaveTask?.cancel()
        if let path = progressPath { ReadingProgress.clear(path: path, defaults: readingDefaults) }
        readingProgress = ReadingProgress()
    }
    func prepareReadingResume(path: String, enabled: Bool = AppInterface.resumeReading) {
        guard pendingView == nil, pendingReveal == nil, enabled else { return }
        let progress = ReadingProgress.load(path: path, defaults: readingDefaults)
        guard let position = progress.resumePosition(pageCount: count) else { return }
        pendingView = position; pendingReadingLayout = progress.layout
    }
}
