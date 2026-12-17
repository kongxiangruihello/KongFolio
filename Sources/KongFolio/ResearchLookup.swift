import Foundation

/// Owned by the main-actor store. Exact paths need no filesystem lookup.
/// Build aliases lazily, only when a document is addressed by another path.
struct ResearchPathIndex {
    private var aliases: [String:String]?
    mutating func key<Value>(_ path: String, in values: [String:Value]) -> String? {
        guard !values.isEmpty else { return nil }
        if values[path] != nil { return path }
        let canonical = ReadingProgress.canonicalPath(path)
        if values[canonical] != nil { return canonical }
        if let aliases {
            guard let match = aliases[canonical] else { return nil }
            if ReadingProgress.canonicalPath(match) == canonical { return match }
        }
        var next = [String:String]()
        for key in values.keys {
            let name = ReadingProgress.canonicalPath(key)
            if next[name] == nil { next[name] = key }
        }
        aliases = next
        return next[canonical]
    }
}

/// Older catalogues may have overlapping or unordered ranges. Preserve first-match
/// behavior in those cases instead of silently changing the page printed in citations.
struct PrintedPageLookup {
    let ranges: [PrintedPageSegment]
    let ordered: Bool
    init(_ ranges: [PrintedPageSegment]) {
        self.ranges = ranges
        ordered = ranges.allSatisfy { $0.start <= $0.end } &&
            zip(ranges,ranges.dropFirst()).allSatisfy { $0.0.end < $0.1.start }
    }
    func find(_ page: Int) -> PrintedPageSegment? {
        if !ordered { return ranges.first { $0.start <= page && $0.end >= page } }
        var lo = 0, hi = ranges.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if ranges[mid].end < page { lo = mid + 1 } else { hi = mid }
        }
        return lo < ranges.count && ranges[lo].start <= page ? ranges[lo] : nil
    }
}

extension PrintedPageLookup {
    static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// Resolve each range arithmetically. Do not visit thousands of PDFKit pages.
    /// A final forward check rejects invalid Roman numerals and shadowed legacy ranges.
    func pages(label: String, count: Int) -> [Int] {
        let text = Self.normalized(label).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty, count > 0 else { return [] }
        var result = Set<Int>()
        for range in ranges where range.style != .none && range.start >= 0 && range.start < count && range.first > 0 {
            let prefix = Self.normalized(range.prefix)
            guard text.hasPrefix(prefix) else { continue }
            let suffix = String(text.dropFirst(prefix.count))
            guard !suffix.isEmpty else { continue }
            let number: Int
            if let n = Int(suffix) { number = n }
            else if range.style == .roman, suffix.utf8.count <= 15 {
                let digits: [Character:Int] = ["i":1,"v":5,"x":10,"l":50,"c":100,"d":500,"m":1000]
                var sum = 0, previous = 0
                for char in suffix.reversed() {
                    guard let digit = digits[char] else { sum = 0; break }
                    sum += digit < previous ? -digit : digit
                    previous = digit
                }
                number = sum
            } else { continue }
            guard number >= range.first, number - range.first < count - range.start else { continue }
            let index = range.start + (number - range.first)
            guard index <= range.end, let actual = find(index)?.label(index),
                  Self.normalized(actual) == text else { continue }
            result.insert(index)
        }
        return result.sorted()
    }
}
