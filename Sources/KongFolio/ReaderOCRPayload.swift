import Foundation
import CryptoKit

/// OCR data is immutable. Publish the small record only after its payload is durable.
/// Keep old payloads reachable by previous records and include them in per-book backups.
extension ReadingDocumentStore {
    struct OCRPayload: Codable, Equatable {
        var originals: [Int: Data]?
        var regions: [Int: [RecognizedLine]]?
        var empty: Bool { (originals?.isEmpty ?? true) && (regions?.isEmpty ?? true) }
    }

    private final class CachedOCR: NSObject {
        let value: OCRPayload
        init(_ value: OCRPayload) { self.value = value }
    }
    private static let payloads: NSCache<NSString, CachedOCR> = {
        let cache = NSCache<NSString, CachedOCR>()
        cache.countLimit = 3
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    // Large verified payloads retain only a fingerprint, never the decoded scans.
    private static let fingerprints: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 64
        return cache
    }()
    static func setOCRPressure(_ pressure: Bool) {
        payloads.totalCostLimit = (pressure ? 4 : 24) * 1_048_576
        payloads.countLimit = pressure ? 1 : 3
    }
    static func evictOCR() {
        ReaderBookmarkBlocks.clear()
        payloads.removeAllObjects()
        fingerprints.removeAllObjects()
    }
    static func fingerprint(_ value: OCRPayload) throws -> Data {
        var hash = SHA256()
        // Length-prefix every binary field. Distinguish nil from an empty map.
        func number(_ n: Int) {
            var field = Int64(n).bigEndian
            withUnsafeBytes(of:&field) { hash.update(bufferPointer:$0) }
        }
        number(value.originals?.count ?? -1)
        if let originals = value.originals {
            for page in originals.keys.sorted() {
                guard let data = originals[page] else { continue }
                number(page)
                number(data.count)
                hash.update(data:data)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        hash.update(data:try encoder.encode(value.regions))
        return Data(hash.finalize())
    }
    static func blobURL(_ target: URL, _ key: String) throws -> URL {
        guard key.utf8.count == 64, key.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw FolioError(message: "OCR 资料索引无效，原文件已保留")
        }
        return target.deletingPathExtension().appendingPathComponent(key + ".ocr")
    }
    static func verifiedBytes(_ target: URL, key: String) throws -> Data {
        let url = try blobURL(target, key)
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard OCRPageCache.digest(bytes) == key else { throw FolioError(message:"OCR 资料校验未通过，请从备份恢复") }
        return bytes
    }
    static func payload(_ target: URL, key: String) throws -> OCRPayload {
        let bytes = try verifiedBytes(target, key:key)
        if let cached = payloads.object(forKey: key as NSString) { return cached.value }
        let value = try JSONDecoder().decode(OCRPayload.self, from: bytes)
        let lines = value.regions?.values.reduce(0) { $0 + $1.count } ?? 0
        let cost = bytes.count + lines * 128
        if cost < min(8_388_608,payloads.totalCostLimit) {
            payloads.setObject(CachedOCR(value), forKey:key as NSString, cost:cost)
        }
        // Do not re-encode a large OCR payload just to open the book.
        // Compute a comparison fingerprint only if an edit actually needs it.
        return value
    }
    private static func matches(_ value: OCRPayload, at target: URL, key: String) throws -> Bool {
        if let known = fingerprints.object(forKey:key as NSString) {
            // Even on a cache hit, reject a missing or damaged archive.
            _ = try verifiedBytes(target, key:key)
            return try fingerprint(value) == (known as Data)
        }
        let old = try payload(target,key:key)
        guard old == value else { return false }
        if payloads.object(forKey:key as NSString) == nil {
            fingerprints.setObject(try fingerprint(old) as NSData,forKey:key as NSString)
        }
        return true
    }
    static func separateOCR(_ record: inout Record, at target: URL, previous: Record?) throws {
        let value = OCRPayload(originals: record.originals, regions: record.regions)
        guard !value.empty else { return }
        let key: String
        if let existing = previous?.ocrKey, try matches(value, at:target, key:existing) {
            key = existing
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let bytes = try encoder.encode(value)
            key = OCRPageCache.digest(bytes)
            let file = try blobURL(target,key)
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            if !FileManager.default.fileExists(atPath:file.path) { try bytes.write(to:file, options:.atomic) }
            guard try payload(target,key:key) == value else { throw FolioError(message:"OCR 资料回读失败") }
        }
        record.version = 2
        record.ocrKey = key
        record.originals = nil
        record.regions = nil
    }
    static func hydrate(_ record: inout Record, at target: URL) throws {
        if record.version == 1 && record.ocrKey == nil { return }
        guard record.version == 2, let key = record.ocrKey else { throw FolioError(message:"阅读资料版本不受支持") }
        let data = try payload(target,key:key)
        record.originals = data.originals
        record.regions = data.regions
    }
}
