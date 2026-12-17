import Foundation

extension ReadingBackupStorage {
    static let maximumBytes = 512 * 1024 * 1024
    struct Summary: Codable, Identifiable {
        let id: String
        let date: Date
        let kind: ReadingBackup.Kind
        let bytes: Int
        let modified: Date
        let records: Int
        let essays: Int
        let images: Int
    }
    struct Inventory {
        var entries: [Summary] = []
        var errors: [String] = []
    }

    static func summaryURL(_ file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("summary")
    }

    private static func summarize(_ value: ReadingBackup, file: URL) throws -> Summary {
        let meta = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let summary = Summary(id: value.id, date: value.date, kind: value.kind,
                              bytes: meta.fileSize ?? -1, modified: meta.contentModificationDate ?? .distantPast,
                              records: value.state.records.count, essays: value.state.essays.count,
                              images: value.assets.count)
        let index = summaryURL(file)
        try checked(index)
        try JSONEncoder().encode(summary).write(to: index, options: .atomic)
        return summary
    }

    // Summaries are disposable. The verified JSON is always authoritative on selection.
    static func inventory(_ folder: URL) throws -> Inventory {
        var result = Inventory()
        let base = root(folder)
        try checked(base)
        guard FileManager.default.fileExists(atPath: base.path) else { return result }
        let files = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.fileSizeKey,.contentModificationDateKey])
        for url in files where url.pathExtension == "json" {
            try Task.checkCancellation()
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent)?.uuidString else { continue }
            do {
                let index = summaryURL(url)
                try checked(url)
                try checked(index)
                let meta = try url.resourceValues(forKeys: [.contentModificationDateKey,.fileSizeKey])
                if let data = try? Data(contentsOf: index), let summary = try? JSONDecoder().decode(Summary.self, from: data),
                   summary.id == id, summary.modified == meta.contentModificationDate, summary.bytes == meta.fileSize {
                    result.entries.append(summary)
                } else {
                    let value = try read(id, folder: folder)
                    result.entries.append(try summarize(value, file: url))
                }
            } catch {
                result.errors.append(url.lastPathComponent + " · " + error.localizedDescription)
            }
        }
        result.entries.sort { $0.date > $1.date }
        return result
    }

    static func commitVerified(_ value: ReadingBackup, folder: URL, limit: Int = maximumBytes) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= min(limit,maximumBytes) else { throw JournalFailure.sizeLimit(min(limit,maximumBytes)) }
        let url = try file(value.id, folder: folder)
        try data.write(to: url, options: .atomic)
        let restored = try read(value.id,folder: folder)
        guard restored.state == value.state, restored.assets == value.assets,
              Set(restored.assets.keys) == value.state.assetNames053 else { throw JournalFailure.invalidBackup }
        for hash in Set(restored.assets.values) {
            let blob = root(folder).appendingPathComponent("Assets").appendingPathComponent(hash)
            try checked(blob)
            guard OCRPageCache.digest(try Data(contentsOf: blob, options: .mappedIfSafe)) == hash else { throw JournalFailure.invalidBackup }
        }
        _ = try summarize(restored, file: url)
    }

    /// Run under the backup writer lock. Never guess reachability when any manifest is unreadable.
    static func pruneDaily(_ folder: URL) throws {
        let fm = FileManager.default
        let index = try inventory(folder)
        let expired = index.entries.filter { $0.kind == .daily }.dropFirst(30)
        guard !expired.isEmpty, index.errors.isEmpty else { return }
        var retained = Set<String>(), candidates = Set<String>()
        let dropping = Set(expired.map(\.id))
        for entry in index.entries {
            let verified = try read(entry.id, folder: folder)
            if dropping.contains(entry.id) {
                guard verified.kind == .daily else { throw JournalFailure.invalidBackup }
                candidates.formUnion(verified.assets.values)
            } else { retained.formUnion(verified.assets.values) }
        }
        for entry in expired {
            let url = try file(entry.id,folder:folder)
            try fm.removeItem(at: url)
            try? fm.removeItem(at: summaryURL(url))
        }
        for hash in candidates.subtracting(retained) {
            let file = root(folder).appendingPathComponent("Assets").appendingPathComponent(hash)
            try checked(file)
            if fm.fileExists(atPath: file.path), OCRPageCache.digest(try Data(contentsOf: file,options:.mappedIfSafe)) == hash {
                try fm.removeItem(at: file)
            }
        }
    }
}
