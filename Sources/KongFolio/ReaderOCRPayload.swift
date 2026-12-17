import Foundation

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
    static func evictOCR() { payloads.removeAllObjects() }
    static func blobURL(_ target: URL, _ key: String) throws -> URL {
        guard key.utf8.count == 64, key.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw FolioError(message: "OCR 资料索引无效，原文件已保留")
        }
        return target.deletingPathExtension().appendingPathComponent(key + ".ocr")
    }
    static func payload(_ target: URL, key: String) throws -> OCRPayload {
        let url = try blobURL(target, key)
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard OCRPageCache.digest(bytes) == key else { throw FolioError(message:"OCR 资料校验未通过，请从备份恢复") }
        if let cached = payloads.object(forKey: key as NSString) { return cached.value }
        let value = try JSONDecoder().decode(OCRPayload.self, from: bytes)
        if bytes.count < 8_388_608 { payloads.setObject(CachedOCR(value), forKey:key as NSString, cost:bytes.count) }
        return value
    }
    static func separateOCR(_ record: inout Record, at target: URL, previous: Record?) throws {
        let value = OCRPayload(originals: record.originals, regions: record.regions)
        guard !value.empty else { return }
        let key: String
        if let existing = previous?.ocrKey, try payload(target, key:existing) == value {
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
