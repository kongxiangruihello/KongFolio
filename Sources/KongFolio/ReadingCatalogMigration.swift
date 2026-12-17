import Foundation

/// Keep the 0.53–0.60.66 JSON layout readable. A legacy head can have transactions
/// newer than catalog.json, so materialize the entire verified chain before upgrading.
enum ReadingCatalogMigration {
    struct Receipt: Codable {
        let generation: String
        let sequence: Int
        let digest: String
        let backupID: String?
        let date: Date
    }
    static func prepareIfNeeded(_ folder: URL) throws {
        let fm = FileManager.default
        let head = folder.appendingPathComponent("head053.json")
        guard fm.fileExists(atPath:head.path) else { return }
        let value = try JSONDecoder().decode(ReadingDeltaStorage.Head.self,from:Data(contentsOf:head))
        guard value.sequence == nil else { return }
        let disk = try ReadingDeltaStorage.read(folder)
        let receiptURL = folder.appendingPathComponent("Upgrade-0.63.0-" + disk.generation + ".json")
        if let data = try? Data(contentsOf: receiptURL), let saved = try? JSONDecoder().decode(Receipt.self, from:data),
           saved.digest == disk.digest, let id = saved.backupID,
           (try? ReadingBackupStorage.read(id,folder:folder).state) == disk.state { return }
        var backupID: String?
        if !disk.state.records.isEmpty || !disk.state.essays.isEmpty {
            backupID = try ReadingBackupStorage.capture(disk.state,folder:folder,kind:.beforeRestore).id
        }
        let receipt = Receipt(generation:disk.generation,sequence:disk.sequence,digest:disk.digest,backupID:backupID,date:Date())
        try JSONEncoder().encode(receipt).write(to:receiptURL,options:.atomic)
    }
}
