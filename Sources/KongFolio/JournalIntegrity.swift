import Foundation

enum JournalFailure: LocalizedError {
    case stale, incomplete, invalidBackup, sizeLimit(Int)
    var errorDescription: String? {
        switch self {
        case .stale: return "其他程序已经更新阅读资料。当前修改仍保留，请先另存应急副本，再核对资料。"
        case .incomplete: return "阅读资料增量记录与最后一次提交不一致。已停止写入，请核对备份。"
        case .invalidBackup: return "备份回读校验失败，原资料仍保留。"
        case .sizeLimit(let bytes): return "备份记录超过 \(bytes / 1048576) MiB，未完成备份。请另存应急副本。"
        }
    }
}

extension ReadingDeltaStorage {
    /// Fast path for a normal edit. Reordering or deletion requires a full identity map.
    static func changes<T: Identifiable & Equatable>(_ old: [T], _ next: [T])
        -> (changed: [T], removed: [UUID], order: [UUID]?) where T.ID == UUID {
        if old.count == next.count && zip(old, next).allSatisfy({ $0.0.id == $0.1.id }) {
            return (next.indices.compactMap { old[$0] == next[$0] ? nil : next[$0] }, [], nil)
        }
        let previous = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        let order = next.map(\.id)
        let retained = Set(order)
        return (next.filter { previous[$0.id] != $0 }, old.map(\.id).filter { !retained.contains($0) }, order)
    }

    static func verifyCurrent(_ cached: Loaded, folder: URL) throws {
        let base = try active(folder)
        guard base.lastPathComponent == cached.generation else { throw JournalFailure.stale }
        if base != folder {
            let head = try JSONDecoder().decode(Head.self, from: Data(contentsOf: folder.appendingPathComponent("head053.json")))
            if let sequence = head.sequence {
                guard sequence == cached.sequence, head.tail == cached.digest else { throw JournalFailure.stale }
                let transactions = base.appendingPathComponent("Transactions")
                if sequence > 0 {
                    let files = try FileManager.default.contentsOfDirectory(atPath: transactions.path).filter { $0.hasSuffix(".json") }
                    guard files.count == sequence else { throw JournalFailure.incomplete }
                    let tail = transactions.appendingPathComponent(String(format: "%012d.json", sequence))
                    guard OCRPageCache.digest(try Data(contentsOf: tail)) == cached.digest else { throw JournalFailure.incomplete }
                }
                return
            }
        }
        let disk = try read(folder)
        guard disk.sequence == cached.sequence, disk.digest == cached.digest else { throw JournalFailure.stale }
    }

    static func requireSameGeneration(_ expected: Loaded?, disk: Loaded, folder: URL) throws {
        if let expected {
            guard expected.generation == disk.generation, expected.sequence == disk.sequence,
                  expected.digest == disk.digest else { throw JournalFailure.stale }
        } else if disk.generation != folder.lastPathComponent || disk.sequence != 0 ||
                    FileManager.default.fileExists(atPath: folder.appendingPathComponent("catalog.json").path) {
            throw JournalFailure.stale
        }
    }
}
