import Foundation
import PDFKit

struct ReadingGroup: Codable, Identifiable {
    struct Book: Codable {
        var path: String
        var position: ViewPosition
        var layout: ReadingLayout
        var partner: Int?
        var sync = false
        var query: String?
        var matchPage: Int?
        var range: NSRange?
        var strips: [CGRect]?
        var pane: String?
        var panelWidth: Double?
    }
    var id = UUID()
    var name: String
    var books: [Book]
    var selected = 0
}
struct PrintedPageSegment: Codable, Identifiable, Equatable {
    enum Style: String, Codable, CaseIterable { case decimal = "数字", roman = "罗马数字", none = "无页码" }
    var id = UUID()
    var start: Int
    var end: Int
    var first = 1
    var prefix = ""
    var style = Style.decimal
    func label(_ page: Int) -> String? {
        guard start >= 0, end >= start, (start...end).contains(page), first > 0, first < 1_000_000, page-start < 1_000_000, style != .none else { return nil }
        let n = first + (page - start)
        return prefix + (style == .roman ? Self.roman(n) : String(n))
    }
    static func roman(_ n: Int) -> String {
        guard (1...3999).contains(n) else { return String(n) }
        var n = n, result = ""
        for (value, text) in [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),(50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")] {
            while n >= value { result += text; n -= value }
        }
        return result.lowercased()
    }
    static func validate(_ values: [Self], count: Int) throws {
        var last = -1
        for value in values.sorted(by: { $0.start < $1.start }) {
            guard value.start > last, value.end >= value.start, value.end < count, value.first > 0, value.first < 1_000_000 else { throw FolioError(message: "页码段重叠、超出文档或起始号码无效") }
            last = value.end
        }
    }
}
struct PeriodicalRecord: Codable, Equatable {
    var journal = ""
    var year = ""
    var volume = ""
    var issue = ""
    var date = ""
    var edition = ""
    func validate() throws {
        if citation.isEmpty { return }
        guard !journal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FolioError(message: "请填写刊名") }
        if !date.isEmpty {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
            guard let parsed = formatter.date(from: date), formatter.string(from: parsed) == date else { throw FolioError(message: "日期请使用有效的 YYYY-MM-DD") }
        }
    }
    var citation: String { [journal,year,volume,issue,date,edition].filter { !$0.isEmpty }.joined(separator: "，") }
}
struct ScopedCorrection: Codable, Identifiable, Equatable {
    var id = UUID()
    var from: String
    var to: String
    var scope = "全局"
    var enabled = true
    func applies(path: String, project: String) -> Bool { enabled && (scope == "全局" || scope == path || (scope.hasPrefix("/") && ReadingProgress.canonicalPath(scope) == ReadingProgress.canonicalPath(path)) || (!project.isEmpty && scope == project)) }
}
struct ResearchAnnotation: Codable, Identifiable {
    var id: String { key }
    var key: String
    var path: String
    var page: Int
    var quote: String
    var comment: String
    var kind: String
    var color: String
    var tags: [String]
    var modified: Date
}
struct ResearchFilter: Codable, Identifiable {
    var id = UUID()
    var name: String
    var text = ""
    var kind = ""
    var color = ""
    var tag = ""
    var after: Date?
    var before: Date?
    var windowDays: Int? = nil
    func matches(_ note: ResearchAnnotation) -> Bool {
        let lower = windowDays.map { Date().addingTimeInterval(-Double(max(0,$0))*86400) } ?? after
        return (text.isEmpty || AnnotationFilter.folded(note.quote + note.comment).contains(AnnotationFilter.folded(text))) &&
        (kind.isEmpty || note.kind == kind) && (color.isEmpty || note.color == color) &&
        (tag.isEmpty || note.tags.contains(tag)) && (lower == nil || note.modified >= lower!) && (before == nil || note.modified <= before!)
    }
}
struct EditionCorrespondence: Codable, Identifiable {
    struct Pair: Codable, Equatable { var left: Int; var right: Int; var title = "" }
    var id = UUID()
    var name: String
    var leftPath: String
    var rightPath: String
    var pairs: [Pair]
    func validate(leftCount: Int, rightCount: Int) throws {
        let sorted = pairs.sorted { $0.left < $1.left }
        guard !pairs.isEmpty, ReadingProgress.canonicalPath(leftPath) != ReadingProgress.canonicalPath(rightPath),
              pairs.allSatisfy({ (0..<leftCount).contains($0.left) && (0..<rightCount).contains($0.right) }),
              Set(pairs.map(\.left)).count == pairs.count, Set(pairs.map(\.right)).count == pairs.count,
              zip(sorted,sorted.dropFirst()).allSatisfy({ $0.right < $1.right }) else { throw FolioError(message: "版本对应页重复、越界、顺序不一致，或选择了同一文件") }
    }
    func isLeft(_ path: String?) -> Bool { path.map { ReadingProgress.canonicalPath($0) == ReadingProgress.canonicalPath(leftPath) } ?? false }
    func contains(_ path: String?) -> Bool { isLeft(path) || (path.map { ReadingProgress.canonicalPath($0) == ReadingProgress.canonicalPath(rightPath) } ?? false) }
    func mapped(_ page: Int, fromLeft: Bool) -> Int? {
        let entries = pairs.filter { $0.left >= 0 && $0.right >= 0 && $0.left < 1_000_000 && $0.right < 1_000_000 }.sorted { (fromLeft ? $0.left : $0.right) < (fromLeft ? $1.left : $1.right) }
        guard let anchor = entries.last(where: { (fromLeft ? $0.left : $0.right) <= page }) else { return nil }
        return (fromLeft ? anchor.right : anchor.left) + page - (fromLeft ? anchor.left : anchor.right)
    }
}
struct CitationTemplate: Codable {
    var text = "{author}：《{title}》，{periodical}，第{page}页。\n{quote}\n{link}"
    func render(author: String, title: String, periodical: String, page: String, quote: String, link: String) -> String {
        var result = text
        for (key,value) in [("author",author),("title",title),("periodical",periodical),("page",page),("quote",quote),("link",link)] { result = result.replacingOccurrences(of: "{" + key + "}", with: value) }
        return result
    }
}
@MainActor final class ResearchStore: ObservableObject {
    struct State: Codable {
        var version = 1
        var groups: [ReadingGroup] = []
        var identities: [String: String]? = nil
        var labels: [String: [PrintedPageSegment]] = [:]
        var periodicals: [String: PeriodicalRecord] = [:]
        var dictionary: [ScopedCorrection] = []
        var filters: [ResearchFilter] = []
        var annotations: [ResearchAnnotation] = []
        var editions: [EditionCorrespondence] = []
        var citation = CitationTemplate()
        var topics: [ResearchTopic]? = nil
        var bindings: [String:ResearchSourceBinding]? = nil
    }
    let storage: URL
    private var labelPaths = ResearchPathIndex()
    private var periodicalPaths = ResearchPathIndex()
    var warningPaths = ResearchPathIndex()
    private var pageLookups = [String:PrintedPageLookup]()
    @Published private(set) var state = State() {
        didSet {
            labelPaths = ResearchPathIndex()
            periodicalPaths = ResearchPathIndex()
            pageLookups.removeAll()
        }
    }
    @Published private(set) var error: String?
    @Published var sourceWarnings: [String:String] = [:] {
        didSet { warningPaths = ResearchPathIndex() }
    }
    var url: URL { storage.appendingPathComponent("Research/catalog.json") }
    init(storage: URL) {
        self.storage = storage
        if FileManager.default.fileExists(atPath: url.path) {
            do { let value = try JSONDecoder().decode(State.self, from: Data(contentsOf: url)); guard value.version == 1 else { throw FolioError(message: "研究资料版本不受支持") }; state = value }
            catch { self.error = "研究资料未能读取，原文件保留：" + error.localizedDescription }
        }
    }
    func update(_ change: (inout State) throws -> Void) throws {
        guard error == nil else { throw FolioError(message: error!) }
        var next = state; try change(&next)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: url, options: .atomic); state = next
    }
    func merge(_ other: State) throws {
        try update { next in
            for var group in other.groups { if next.groups.contains(where: { $0.id == group.id }) { group.id = UUID() }; next.groups.append(group) }
            if next.identities == nil { next.identities = [:] }
            next.identities?.merge(other.identities ?? [:]) { current, _ in current }
            if next.topics == nil { next.topics = [] }; next.topics! += (other.topics ?? []).filter { topic in !next.topics!.contains { $0.id == topic.id } }
            if next.bindings == nil { next.bindings = [:] }; next.bindings?.merge(other.bindings ?? [:]) { current,_ in current }
            next.labels.merge(other.labels) { current, _ in current }
            next.periodicals.merge(other.periodicals) { current, _ in current }
            next.dictionary += other.dictionary.filter { old in !next.dictionary.contains(where: { $0.id == old.id }) }
            next.filters += other.filters.filter { old in !next.filters.contains(where: { $0.id == old.id }) }
            next.annotations += other.annotations.filter { old in !next.annotations.contains(where: { $0.key == old.key }) }
            next.editions += other.editions.filter { old in !next.editions.contains(where: { $0.id == old.id }) }
        }
    }
    func relink(from old: String, to new: URL) throws {
        let oldKey = state.labels.keys.first { ReadingProgress.canonicalPath($0) == ReadingProgress.canonicalPath(old) } ?? old
        let identity = state.identities?[oldKey]
        let confirmed = identity != nil && identity == (try? FileBaseline.capture(new).digest)
        try update { value in
            for key in value.periodicals.keys.filter({ ReadingProgress.canonicalPath($0) == ReadingProgress.canonicalPath(old) }) {
                if let periodical = value.periodicals.removeValue(forKey: key), value.periodicals[new.path] == nil { value.periodicals[new.path] = periodical }
            }
            for i in value.groups.indices { for j in value.groups[i].books.indices where ReadingProgress.canonicalPath(value.groups[i].books[j].path) == ReadingProgress.canonicalPath(old) { value.groups[i].books[j].path = new.path } }
            if confirmed {
                if let labels = value.labels.removeValue(forKey: oldKey), value.labels[new.path] == nil { value.labels[new.path] = labels }
                if value.identities == nil { value.identities = [:] }; value.identities?[new.path] = identity
                for i in value.annotations.indices where value.annotations[i].path == oldKey { value.annotations[i].path = new.path; value.annotations[i].key = new.path + ":" + value.annotations[i].key.dropFirst(oldKey.count+1) }
                for i in value.editions.indices { if value.editions[i].leftPath == oldKey { value.editions[i].leftPath = new.path }; if value.editions[i].rightPath == oldKey { value.editions[i].rightPath = new.path } }
            }
        }
    }
    func segment(path: String, page: Int) -> PrintedPageSegment? {
        guard let key = labelPaths.key(path, in:state.labels), let values = state.labels[key] else { return nil }
        if pageLookups[key] == nil { pageLookups[key] = PrintedPageLookup(values) }
        return pageLookups[key]?.find(page)
    }
    func label(path: String, page: Int) -> String? { warning(path:path) == nil ? segment(path:path,page:page)?.label(page) : nil }
    func displayLabel(path: String, page: Int, fallback: String) -> String {
        if warning(path:path) != nil { return fallback }
        if let segment = segment(path: path, page: page) { return segment.label(page) ?? "无印刷页码" }
        return fallback
    }
    func periodical(path: String) -> PeriodicalRecord? {
        guard let key = periodicalPaths.key(path, in:state.periodicals) else { return nil }
        return state.periodicals[key]
    }
    func pageMappingKey(_ path: String) -> String {
        labelPaths.key(path,in:state.labels) ?? path
    }
    func pages(path: String, label: String, count: Int) -> [Int] {
        guard warning(path:path) == nil, let key = labelPaths.key(path,in:state.labels),
              let values = state.labels[key] else { return [] }
        if pageLookups[key] == nil { pageLookups[key] = PrintedPageLookup(values) }
        return pageLookups[key]?.pages(label:label,count:count) ?? []
    }
    func page(path: String, label: String, count: Int) -> Int? {
        let hits = pages(path:path,label:label,count:count)
        return hits.count == 1 ? hits.first : nil
    }
    func rules(path: String, project: String) -> [ReplacementRule] { state.dictionary.filter { $0.applies(path: path, project: project) }.map { ReplacementRule(from: $0.from, to: $0.to) } }
    func periodicalProblems() -> [String] {
        let grouped = Dictionary(grouping: state.periodicals.map { ($0.key,$0.value) }, by: { $0.1.journal + "/" + $0.1.year + "/" + $0.1.volume })
        var result: [String] = []
        for (name, books) in grouped where !name.replacingOccurrences(of: "/", with: "").isEmpty {
            let numbers = books.compactMap { Int($0.1.issue) }.sorted()
            for n in Set(numbers) where numbers.filter({ $0 == n }).count > 1 { result.append(name + " 重复第 \(n) 期") }
            if let low = numbers.first, let high = numbers.last, high - low < 10000 {
                let missing = (low...high).filter { !numbers.contains($0) }; if !missing.isEmpty { result.append(name + " 范围内缺期：" + missing.map(String.init).joined(separator: "、")) }
            }
        }
        return result.sorted()
    }
}
