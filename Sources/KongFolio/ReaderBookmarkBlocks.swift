import Foundation

/// Reuse unchanged groups across edits, but publish a single ordinary JSON
/// record. Readers and backups never have to replay a partial transaction.
enum ReaderBookmarkBlocks {
    private final class Block: NSObject {
        let items: [PageBookmark]
        let bytes: Data
        init(items: [PageBookmark], bytes: Data) {
            self.items = items
            self.bytes = bytes
        }
    }
    private static let cache: NSCache<NSString,Block> = {
        let cache = NSCache<NSString,Block>()
        cache.countLimit = 256
        cache.totalCostLimit = 4 * 1_048_576
        return cache
    }()
    static func clear() { cache.removeAllObjects() }

    static func encode(_ record: ReadingDocumentStore.Record) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let marks = record.reading?.bookmarks, marks.count >= 128 else {
            return try encoder.encode(record)
        }
        var header = record
        header.reading?.bookmarks = []
        let envelope = try encoder.encode(header)
        let key = Data(#""bookmarks":[]"#.utf8)
        guard let match = envelope.range(of:key),
              envelope.range(of:key, in:match.upperBound..<envelope.endIndex) == nil else {
            return try encoder.encode(record)
        }
        var result = Data(envelope.prefix(match.upperBound - 1))
        for start in stride(from:0,to:marks.count,by:128) {
            let group = marks[start..<min(start + 128,marks.count)]
            let id = marks[start].id.uuidString as NSString
            if start > 0 { result.append(44) }
            if let hit = cache.object(forKey:id), group.elementsEqual(hit.items) {
                result.append(hit.bytes)
            } else {
                let items = Array(group)
                let encoded = try encoder.encode(items)
                let bytes = Data(encoded.dropFirst().dropLast())
                cache.setObject(Block(items:items,bytes:bytes),forKey:id,cost:bytes.count * 3)
                result.append(bytes)
            }
        }
        result.append(envelope.suffix(from:match.upperBound - 1))
        return result
    }
}
