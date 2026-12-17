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
