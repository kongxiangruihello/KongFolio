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
        func archive(pdf: Data, source: URL) throws -> ProjectArchive {
            var value = ProjectArchive(sourcePath: source.path, pdf: pdf, title: source.deletingPathExtension().lastPathComponent,
                selection: 0, selectedPages: [0], mode: .document, recipes: [:], drafts: [:], dirty: false, projectPath: nil)
            value.reading = reading; value.signatureEdits = signatures; value.ocrOriginals = originals
            value.ocrRegions = regions; value.wordDraft = word; value.tableDrafts = tables
            value.readingPageIDs053=readingPageIDs053
            try value.validate()
            let count = PDFDocument(data: pdf)?.pageCount ?? 0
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
        if FileManager.default.fileExists(atPath:target.path) {
            let oldBytes = try Data(contentsOf: target)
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
        try JSONEncoder().encode(next).write(to: target, options: .atomic)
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
    /// A changed original must not receive page-specific records belonging to an older version.
    static func read(source: URL, pdf: Data, storage: URL, verifiedDigest: String? = nil) throws -> ProjectArchive? {
        let target = location(source, storage: storage), digest = verifiedDigest ?? OCRPageCache.digest(pdf)
        if FileManager.default.fileExists(atPath: target.path) {
            var record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: target))
            guard record.digest == digest else { throw FolioError(message: "原 PDF 已有变化，旧书签和校对资料已保留，未套用到新页面；可在版本历史中查看。") }
            try hydrate(&record, at:target)
            return try record.archive(pdf: pdf, source: source)
        }
        // Recover metadata saved by 0.37 and earlier, but only when the exact on-disk version matches.
        if let entry = try DocumentHistory.list(source: source, storage: storage).first(where: { $0.diskDigest == digest }) {
            let archive = try DocumentHistory.read(entry, source: source, storage: storage)
            guard archive.pdf == pdf else { return nil }
            try write(archive, source: source, storage: storage)
            return archive
        }
        return nil
    }
}
