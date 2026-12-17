import Foundation
import XCTest
@testable import KongFolio

final class Reader0641Tests: XCTestCase {
    @MainActor func testEarlySaveRejectsExternalReplacementEvenWithSameTimestamp() async throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let url = try f.pdf(root,pages:401)
        let w = try f.open(url,storage:root)
        let fm = FileManager.default
        let original = try Data(contentsOf:url)
        let stamp = try XCTUnwrap(try fm.attributesOfItem(atPath:url.path)[.modificationDate] as? Date)
        w.addBookmark()
        XCTAssertTrue(w.earlyCompanionSave)
        var replacement = original
        replacement[10] ^= 1
        try replacement.write(to:url,options:.atomic)
        try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:url.path)
        w.enqueueDirectSave()
        await w.directSaveTask?.value
        XCTAssertTrue(w.saveConflict)
        XCTAssertTrue(w.dirty)
        XCTAssertEqual(try Data(contentsOf:url),replacement)
        XCTAssertFalse(fm.fileExists(atPath:ReadingDocumentStore.location(url,storage:root).path))
    }

    @MainActor func testFinalProgressAndBatchMatchAfterTabSwitch() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root)
        store.bootstrap()
        let file = try f.pdf(root), other = try f.pdf(root,name:"second.pdf")
        store.startReadingBatch([file,other])
        let w = try XCTUnwrap(store.activeWorkspace)
        w.load([file],prepared:.documents([try Data(contentsOf:file)]))
        w.selectPage(1)
        let next = store.addWorkspace(selectImmediately:false)
        store.close(w.id)
        XCTAssertEqual(store.selectedID,next.id)
        XCTAssertEqual(store.readingBatchEntry(file.path)?.status,.finished)
        XCTAssertEqual(store.readingBatchEntry(file.path)?.position?.selection,1)
        XCTAssertEqual(ReadingProgress.load(path:file.path,defaults:store.readingDefaults).last,1)
        XCTAssertNotNil(store.readerPerformance.recent.first?.tabMS)
        XCTAssertNil(w.readingSaveTask)
    }

    @MainActor func testIndexHonorsAliasesWarningsGapsEditsAndOverlaps() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let url = try f.pdf(root), link = root.appendingPathComponent("alias.pdf")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:url)
        let store = ResearchStore(storage:root)
        try store.update { state in
            state.labels[link.path] = (0..<1000).map { PrintedPageSegment(start:$0*2,end:$0*2,first:$0+1) }
        }
        XCTAssertEqual(store.label(path:url.path,page:1998),"1000")
        XCTAssertNil(store.label(path:url.path,page:1997))
        store.setWarning(path:link.path,message:"核对")
        XCTAssertNil(store.label(path:url.path,page:1998))
        store.setWarning(path:link.path,message:nil)
        try store.update { $0.labels[link.path] = [PrintedPageSegment(start:2,end:5,first:8),PrintedPageSegment(start:0,end:3)] }
        XCTAssertEqual(store.label(path:url.path,page:2),"8")
        XCTAssertEqual(store.label(path:url.path,page:0),"1")
    }

    @MainActor func testLargeOCRReuseChangeAndDamage() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root); ReadingDocumentStore.evictOCR() }
        let file = try f.pdf(root), w = try f.open(file,storage:root)
        let target = ReadingDocumentStore.location(file,storage:root)
        var archive = w.makeArchive(pdf:try Data(contentsOf:file))
        archive.ocrOriginals = [0:Data(repeating:1,count:7*1024*1024)]
        func save() throws -> String {
            try ReadingDocumentStore.write(archive,source:file,storage:root)
            let record = try JSONDecoder().decode(ReadingDocumentStore.Record.self,from:Data(contentsOf:target))
            return try XCTUnwrap(record.ocrKey)
        }
        let first = try save()
        XCTAssertEqual(try save(),first)
        archive.ocrOriginals?[0]?[1] = 3
        let second = try save()
        XCTAssertFalse(first == second)
        let blob = try ReadingDocumentStore.blobURL(target,second)
        let record = try Data(contentsOf:target)
        try Data([1,2]).write(to:blob)
        XCTAssertThrowsError(try save())
        XCTAssertEqual(try Data(contentsOf:target),record)
    }
}
