import Foundation
import PDFKit

/// Local companion to a plain PDF. It never modifies the original and is accepted only for the saved bytes.
enum ReadingDocumentStore {
    struct Record: Codable {
        var version = 1
        var ocrKey: String?
        var digest: String
        var reading: ReadingState?
        var signatures: [Int: SignatureEditArchive]?
        var originals: [Int: Data]?
        var regions: [Int: [RecognizedLine]]?
        var word: WordDraftArchive?
        var tables: [TableDraftRecord]?
        var readingPageIDs053:[Int:String]? = nil
        init(_ archive: ProjectArchive, verifiedDigest: String? = nil) {
            digest = verifiedDigest ?? OCRPageCache.digest(archive.pdf); reading = archive.reading
            signatures = archive.signatureEdits; originals = archive.ocrOriginals; regions = archive.ocrRegions
            word = archive.wordDraft; tables = archive.tableDrafts
            readingPageIDs053=archive.readingPageIDs053
        }
        func archive(pdf: Data, source: URL, verifiedPages: Int? = nil) throws -> ProjectArchive {
            var value = ProjectArchive(sourcePath: source.path, pdf: pdf, title: source.deletingPathExtension().lastPathComponent,
                selection: 0, selectedPages: [0], mode: .document, recipes: [:], drafts: [:], dirty: false, projectPath: nil)
            value.reading = reading; value.signatureEdits = signatures; value.ocrOriginals = originals
            value.ocrRegions = regions; value.wordDraft = word; value.tableDrafts = tables
            value.readingPageIDs053=readingPageIDs053
            let count: Int
            if let verifiedPages, verifiedPages > 0 {
                try value.validateContents(pageCount:verifiedPages)
                count = verifiedPages
            } else { count = try value.validatedPageCount() }
            guard (reading?.bookmarks ?? []).allSatisfy({ (0..<count).contains($0.page) }),
                  (reading?.outline ?? []).allSatisfy({ (0..<count).contains($0.page) }) else { throw FolioError(message: "阅读资料的页码无效，原记录已保留") }
            return value
        }
    }
    static func location(_ source: URL, storage: URL) -> URL {
        storage.appendingPathComponent("ReadingDocuments", isDirectory: true)
            .appendingPathComponent(OCRPageCache.digest(Data(source.resolvingSymlinksInPath().standardizedFileURL.path.utf8)) + ".json")
    }
    static func write(_ archive: ProjectArchive, source: URL, storage: URL, verifiedDigest: String? = nil) throws {
        let target = location(source, storage: storage)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var next = Record(archive, verifiedDigest: verifiedDigest)
        var previousRecord: Record?
        var previousBytes: Data?
        if FileManager.default.fileExists(atPath:target.path) {
            let oldBytes = try Data(contentsOf: target)
            previousBytes = oldBytes
            let old = try? JSONDecoder().decode(Record.self, from: oldBytes)
            previousRecord = old
            if let old, old.version > 2 { throw FolioError(message:"阅读资料由更高版本保存，已暂停写入") }
            if let old, old.version == 2 && (next.originals?.isEmpty ?? true) && (next.regions?.isEmpty ?? true) {
                var checked = old
                try hydrate(&checked,at:target)
            }
            if old?.digest != next.digest {
                let previous = old == nil
                    ? target.deletingLastPathComponent().appendingPathComponent(target.deletingPathExtension().lastPathComponent + "-损坏记录-" + UUID().uuidString + ".json")
                    : target.deletingPathExtension().appendingPathExtension("previous.json")
                try oldBytes.write(to: previous, options: .atomic)
            }
        }
        try separateOCR(&next, at:target, previous:previousRecord)
        let encoded = try ReaderBookmarkBlocks.encode(next)
        if encoded != previousBytes { try encoded.write(to:target,options:.atomic) }
    }
    static func relink(from old: URL, to new: URL, storage: URL) throws {
        guard new.pathExtension.lowercased() == "pdf" else { return }
        let target = location(new, storage: storage), previous = location(old, storage: storage)
        guard target != previous, !FileManager.default.fileExists(atPath: target.path),
              let bytes = try? Data(contentsOf: previous), let value = try? JSONDecoder().decode(Record.self, from: bytes),
              value.digest == OCRPageCache.digest(try Data(contentsOf: new, options:.mappedIfSafe)) else { return }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let key = value.ocrKey {
            _ = try payload(previous,key:key)
            let blob = try blobURL(target,key)
            try FileManager.default.createDirectory(at:blob.deletingLastPathComponent(),withIntermediateDirectories:true)
            if !FileManager.default.fileExists(atPath:blob.path) { try FileManager.default.copyItem(at:blobURL(previous,key),to:blob) }
            _ = try payload(target,key:key)
        }
        try bytes.write(to: target, options: .atomic)
    }
    /// Speculative work is read-only. No data is attached or migrated until
    /// both the original and the current companion have been checked.
    struct Prefetch {
        let target: URL
        let manifest: Data
        let record: Record
        let metadataMS: Int
        let ocrMS: Int
        var deferred: [Int:String] = [:]
    }
    // Bound the transient string representation. Very large blobs and older
    // formats use the ordinary decoder. Search text is always immediately available.
    private struct PageSources: Decodable {
        let originals: [Int:String]?
        let regions: [Int:[RecognizedLine]]?
    }
    static func canonicalBase64(_ value:String) -> Bool {
        guard value.utf8.count.isMultiple(of:4) else { return false }
        let padding = value.hasSuffix("==") ? 2 : (value.hasSuffix("=") ? 1 : 0)
        return value.utf8.dropLast(padding).allSatisfy {
            switch $0 {
            case 65...90,97...122,48...57,43,47: return true
            default: return false
            }
        }
    }
    private static func deferImages(_ record:inout Record, at target:URL, page:Int) throws -> [Int:String]? {
        guard record.version == 2, let key = record.ocrKey else { return nil }
        let url = try blobURL(target,key)
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              (262_144...16_777_216).contains(size) else { return nil }
        let bytes = try verifiedBytes(target,key:key)
        let payload = try JSONDecoder().decode(PageSources.self,from:bytes)
        guard var sources = payload.originals, sources.count > 1 else { return nil }
        for encoded in sources.values {
            try Task.checkCancellation()
            guard canonicalBase64(encoded) else { return nil }
        }
        var decoded = [Int:Data]()
        if let first = sources.removeValue(forKey:page) {
            guard let data = Data(base64Encoded:first) else { return nil }
            decoded[page] = data
        }
        record.originals = decoded
        record.regions = payload.regions
        return sources
    }
    static func prefetch(_ source: URL, storage: URL, priorityPage:Int? = nil) -> Prefetch? {
        let start = ReaderCloseSample.now()
        let target = location(source,storage:storage)
        guard !Task.isCancelled, let raw = try? Data(contentsOf:target),
              var record = try? JSONDecoder().decode(Record.self,from:raw) else { return nil }
        let metadataMS = ReaderCloseSample.ms(start)
        let ocr = ReaderCloseSample.now()
        do {
            try Task.checkCancellation()
            if let priorityPage, let pending = try deferImages(&record,at:target,page:priorityPage) {
                return Prefetch(target:target,manifest:raw,record:record,metadataMS:metadataMS,
                                ocrMS:ReaderCloseSample.ms(ocr),deferred:pending)
            }
            try hydrate(&record,at:target)
            try Task.checkCancellation()
            return Prefetch(target:target,manifest:raw,record:record,metadataMS:metadataMS,ocrMS:ReaderCloseSample.ms(ocr))
        } catch { return nil } // The normal path reports the precise error.
    }

    static func read(source: URL, pdf: Data, storage: URL, verifiedDigest: String? = nil) throws -> ProjectArchive? {
        var details = ReadingLoadDetails()
        var deferred = [Int:String]()
        return try read(source:source,pdf:pdf,storage:storage,verifiedDigest:verifiedDigest,verifiedPages:nil,prefetched:nil,details:&details,deferred:&deferred)
    }

    /// A changed original must not receive page-specific records belonging to an older version.
    static func read(source: URL, pdf: Data, storage: URL, verifiedDigest: String?, verifiedPages: Int?,
                     prefetched: Prefetch?, details: inout ReadingLoadDetails, deferred: inout [Int:String]) throws -> ProjectArchive? {
        let target = location(source, storage: storage), digest = verifiedDigest ?? OCRPageCache.digest(pdf)
        if FileManager.default.fileExists(atPath: target.path) {
            let start = ReaderCloseSample.now()
            let raw = try Data(contentsOf:target)
            let record: Record
            if let cached = prefetched, cached.target == target, cached.manifest == raw {
                record = cached.record
                if !cached.deferred.isEmpty {
                    guard let verifiedPages, cached.deferred.keys.allSatisfy({ (0..<verifiedPages).contains($0) }) else {
                        throw FolioError(message:"OCR 原始页索引无效，原记录已保留")
                    }
                    deferred = cached.deferred
                }
                details.metadataMS = cached.metadataMS
                details.ocrMS = cached.ocrMS
            } else {
                var fresh = try JSONDecoder().decode(Record.self,from:raw)
                details.metadataMS = ReaderCloseSample.ms(start)
                if fresh.digest == digest {
                    let ocr = ReaderCloseSample.now()
                    try hydrate(&fresh,at:target)
                    details.ocrMS = ReaderCloseSample.ms(ocr)
                }
                record = fresh
            }
            guard record.digest == digest else { throw FolioError(message: "原 PDF 已有变化，旧书签和校对资料已保留，未套用到新页面；可在版本历史中查看。") }
            let validate = ReaderCloseSample.now()
            defer { details.validationMS = ReaderCloseSample.ms(validate) }
            return try record.archive(pdf:pdf,source:source,verifiedPages:verifiedPages)
        }
        let history = ReaderCloseSample.now()
        defer { details.historyMS = ReaderCloseSample.ms(history) }
        // Recover metadata saved by 0.37 and earlier, but only when the exact on-disk version matches.
        if let entry = try DocumentHistory.list(source: source, storage: storage).first(where: { $0.diskDigest == digest }) {
            let archive = try DocumentHistory.read(entry, source: source, storage: storage)
            guard archive.pdf == pdf else { return nil }
            try write(archive, source: source, storage: storage, verifiedDigest:digest)
            return archive
        }
        return nil
    }
}
