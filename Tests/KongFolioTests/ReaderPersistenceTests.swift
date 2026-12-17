import Foundation
import PDFKit
import XCTest
@testable import KongFolio

final class ReaderPersistenceTests: XCTestCase {
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderPersistence-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @MainActor func testClose487WithoutReplacingOriginal() async throws {
        let folder = try root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = Release038Tests()
        let file = try fixture.pdf(folder, pages: 487)
        let original = try Data(contentsOf: file)
        let marker = Date(timeIntervalSince1970: 1600000000)
        try FileManager.default.setAttributes([.modificationDate:marker], ofItemAtPath:file.path)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)
        for pass in 0..<3 {
            let w = try fixture.open(file,storage:folder,slot:"reader-\(pass)")
            w.selectPage(486)
            if pass == 1 {
                w.bookmarkName = "第487页"
                w.addBookmark()
                _ = w.readingCitation(page: 486,trackVisual:false)
            }
            if pass == 2 {
                XCTAssertEqual(w.bookmarks.first?.page,486)
                XCTAssertNotNil(w.readingPageIDs053[486])
            }
            let start = ProcessInfo.processInfo.systemUptime
            let ready = await w.finishPendingSave()
            XCTAssertTrue(ready)
            XCTAssertTrue(w.closeDocument())
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            print("KF487 pass=\(pass) close_ms=\(Int(elapsed*1000))")
            XCTAssertTrue(elapsed < 5)
            let after = try FileManager.default.attributesOfItem(atPath:file.path)
            XCTAssertEqual(before[.systemFileNumber] as? NSNumber, after[.systemFileNumber] as? NSNumber)
            XCTAssertEqual(after[.modificationDate] as? Date, marker)
            XCTAssertEqual(try Data(contentsOf:file),original)
        }
        XCTAssertTrue(try DocumentHistory.list(source:file,storage:folder).isEmpty)
    }

    @MainActor func testRealEditAfterBookmarkStillWritesPDF() async throws {
        let folder = try root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = Release038Tests(), file = try fixture.pdf(folder)
        let w = try fixture.open(file,storage:folder)
        w.addBookmark()
        _ = fixture.annotate(w,text:"仍须保存的批注")
        let ready = await w.finishPendingSave()
        XCTAssertTrue(ready)
        XCTAssertTrue(w.closeDocument())
        let reopened = try fixture.open(file,storage:folder,slot:"after")
        XCTAssertEqual(reopened.currentAnnotations.first?.contents,"仍须保存的批注")
        XCTAssertEqual(reopened.bookmarks.count,1)
    }

    @MainActor func testSimulatedFullDiskKeepsDirtyAndOriginal() async throws {
        let folder = try root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = Release038Tests(), file = try fixture.pdf(folder)
        let original = try Data(contentsOf:file)
        let w = try fixture.open(file,storage:folder)
        w.addBookmark()
        w.savePreparation = { throw CocoaError(.fileWriteOutOfSpace) }
        let failed = await w.finishPendingSave()
        XCTAssertFalse(failed)
        XCTAssertTrue(w.dirty)
        XCTAssertEqual(try Data(contentsOf:file),original)
        w.savePreparation = nil
        let saved = await w.finishPendingSave()
        XCTAssertTrue(saved)
        XCTAssertEqual(try ReadingDocumentStore.read(source:file,pdf:original,storage:folder)?.reading?.bookmarks.count,1)
    }

    func testMissingTailAndUnreadableTransactionDirectoryFailClosed() throws {
        let folder = try root()
        defer { try? FileManager.default.removeItem(at: folder) }
        var state = ReadingJournalState(records:[ReadingRecord(kind:.note,note:"一")])
        try ReadingDeltaStorage.checkpoint(state,folder:folder)
        state.records[0].note = "二"
        _ = try ReadingDeltaStorage.append(state,folder:folder)
        let directory = try ReadingDeltaStorage.active(folder).appendingPathComponent("Transactions")
        let tail = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys:nil).first)
        try FileManager.default.removeItem(at:tail)
        XCTAssertThrowsError(try ReadingDeltaStorage.read(folder))
        try FileManager.default.removeItem(at:directory)
        XCTAssertThrowsError(try ReadingDeltaStorage.read(folder))
        try Data("blocked".utf8).write(to:directory)
        XCTAssertThrowsError(try ReadingDeltaStorage.read(folder))
    }

    @MainActor func testStaleFullAndIncrementalSavesCannotOverwriteAndCleanCloseIsIdle() async throws {
        let folder = try root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = ReadingJournal(storage:folder)
        let id = a.add(ReadingRecord(kind:.note,note:"初稿"))
        try await a.flush()
        let b = ReadingJournal(storage:folder), c = ReadingJournal(storage:folder)
        a.editRecord(id) { $0.note = "新稿" }
        try await a.flush(compatibilityCheckpoint:false)
        let pointer = a.folder.appendingPathComponent("head053.json")
        let before = try Data(contentsOf:pointer)
        try await b.flushForClose()
        XCTAssertEqual(try Data(contentsOf:pointer),before)
        b.editRecord(id) { $0.note = "旧副本" }
        do { try await b.flush(); XCTFail("旧副本不应覆盖新稿") } catch {}
        c.editRecord(id) { $0.note = "旧增量" }
        do { try await c.flush(compatibilityCheckpoint:false); XCTFail("必须拒绝旧增量") } catch {}
        XCTAssertTrue(b.dirty && c.dirty)
        XCTAssertEqual(try ReadingDeltaStorage.read(a.folder).state.records.first?.note,"新稿")
    }

    @MainActor func testReadFailureDoesNotBlockSafeCloseOrOverwriteTheCatalog() async throws {
        let folder = try root()
        defer { try? FileManager.default.removeItem(at:folder) }
        let dir = folder.appendingPathComponent("ReadingJournal")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let data = Data("损坏".utf8), url = dir.appendingPathComponent("catalog.json")
        try data.write(to:url)
        let j = ReadingJournal(storage:folder)
        XCTAssertTrue(j.unreadable)
        try await j.flushForClose()
        XCTAssertEqual(try Data(contentsOf:url),data)
    }

    func testBackupLimitReadbackAndInvalidEntryReport() throws {
        let folder = try root()
        defer { try? FileManager.default.removeItem(at:folder) }
        let state = ReadingJournalState(records:[ReadingRecord(kind:.note,note:"原件")])
        let backup = try ReadingBackupStorage.capture(state,folder:folder,kind:.manual)
        XCTAssertEqual(try ReadingBackupStorage.read(backup.id,folder:folder).state,state)
        XCTAssertThrowsError(try ReadingBackupStorage.commitVerified(backup,folder:folder,limit:8))
        let url = try ReadingBackupStorage.file(backup.id,folder:folder)
        try Data("损坏".utf8).write(to:url,options:.atomic)
        XCTAssertEqual(try ReadingBackupStorage.inventory(folder).errors.count,1)
        XCTAssertTrue(FileManager.default.fileExists(atPath:url.path))
    }

    func testRetentionProtectsSharedImagesAndPrunesExclusiveImages() throws {
        let folder = try root()
        defer { try? FileManager.default.removeItem(at:folder) }
        let assets = folder.appendingPathComponent("Assets")
        try FileManager.default.createDirectory(at:assets,withIntermediateDirectories:true)
        let shared = Data("共享".utf8), old = Data("过期".utf8)
        try shared.write(to:assets.appendingPathComponent("shared.png"))
        try old.write(to:assets.appendingPathComponent("old.png"))
        let a = ReadingRecord(kind:.image,imageAsset:"shared.png"), b = ReadingRecord(kind:.image,imageAsset:"old.png")
        for index in 0...30 {
            let state = ReadingJournalState(records:index == 0 ? [a,b] : [a])
            _ = try ReadingBackupStorage.capture(state,folder:folder,kind:.daily,date:Date(timeIntervalSince1970:Double(index)*86400))
        }
        let blobs = ReadingBackupStorage.root(folder).appendingPathComponent("Assets")
        XCTAssertEqual(try Data(contentsOf:blobs.appendingPathComponent(OCRPageCache.digest(shared))),shared)
        XCTAssertFalse(FileManager.default.fileExists(atPath:blobs.appendingPathComponent(OCRPageCache.digest(old)).path))
    }
}
