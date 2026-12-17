import Foundation
import PDFKit
import XCTest
@testable import KongFolio

final class ReaderScaleTests: XCTestCase {
    @MainActor func testIndexedShelfAndCoalescedEdits() async throws {
        let root = try Release027Tests().folder()
        defer { try? FileManager.default.removeItem(at:root) }
        let folder = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let books = (0..<10000).map { LibraryBook(path:"/史料/第\($0)卷.pdf", title:"卷\($0)") }
        try JSONEncoder().encode(BookLibrary.Catalog(books:books)).write(to:folder.appendingPathComponent("catalog.json"))
        let library = BookLibrary(storage:root)
        for i in stride(from:0,to:books.count,by:31) {
            XCTAssertEqual(library.book(id:books[i].id)?.path, books[i].path)
            XCTAssertEqual(library.book(path:books[i].path)?.id,books[i].id)
        }
        let first = Task { try await library.editShelfBooksInBackground([books[5].id],name:"分类") { $0.category = "经学" } }
        let second = Task { try await library.editShelfBooksInBackground([books[6].id],name:"收藏") { $0.favorite = true } }
        try await first.value
        try await second.value
        let restored = BookLibrary(storage:root)
        XCTAssertEqual(restored.books[5].category,"经学")
        XCTAssertTrue(restored.books[6].favorite)
    }

    func testLargeJournalOneEditAndReorder() throws {
        let size = min(500000,max(10000,Int(ProcessInfo.processInfo.environment["KF_RECORDS"] ?? "") ?? 10000))
        let old = (0..<size).map { ReadingRecord(kind:.excerpt,quote:"经学史料第\($0)条") }
        var new = old
        new[size-1].note = "末条校改"
        let diff = ReadingDeltaStorage.changes(old,new)
        XCTAssertEqual(diff.changed.count,1)
        XCTAssertNil(diff.order)
        new.removeFirst()
        new.swapAt(0,1)
        let next = ReadingDeltaStorage.changes(old,new)
        XCTAssertEqual(next.removed,[old[0].id])
        XCTAssertEqual(next.order?.first,old[2].id)
        XCTAssertEqual(next.changed.count,1)
        print("KFScale records=\(size) residentMB=\(RuntimeMemory.residentMB())")
    }

    @MainActor func testRepeatedOpenCloseReleasesDocumentAndBoundsCache() async throws {
        let root = try Release027Tests().folder()
        defer { try? FileManager.default.removeItem(at:root) }
        let fixture = Release038Tests(), file = try fixture.pdf(root,pages:487)
        let rounds = min(5000,max(8,Int(ProcessInfo.processInfo.environment["KF_CLOSE_ROUNDS"] ?? "") ?? 8))
        let start = RuntimeMemory.residentMB()
        var peak = start
        let hours = Int(ProcessInfo.processInfo.environment["KF_SOAK_HOURS"] ?? "") ?? 0
        let soak = [8,24,72].contains(hours)
        let until = ProcessInfo.processInfo.systemUptime + Double(soak ? hours : 0) * 3600
        var i = 0
        while i < rounds || ProcessInfo.processInfo.systemUptime < until {
            try Task.checkCancellation()
            try autoreleasepool {
                let w = try fixture.open(file,storage:root,slot:"scale-\(i)")
                w.thumbnails.constrain(true,shareMB:2)
                XCTAssertEqual(w.thumbnails.limitMB,2)
                w.selectPage(i % 487)
                _ = w.pageDisplayImage(maxDimension:128)
                w.releaseDisplayCaches()
                XCTAssertTrue(w.closeDocument())
                XCTAssertNil(w.cachedPDF)
                XCTAssertTrue(w.history.isEmpty && w.signatureLayers.isEmpty && w.pageMeta.isEmpty)
                XCTAssertEqual(w.count,0)
            }
            await Task.yield()
            peak = max(peak,RuntimeMemory.residentMB())
            i += 1
            if soak {
                if i % 120 == 0 {
                    print("KFSoak cycles=\(i) residentMB=\(RuntimeMemory.residentMB())")
                    XCTAssertTrue(RuntimeMemory.residentMB() < start + 256)
                }
                try await Task.sleep(nanoseconds:2_000_000_000)
            }
        }
        let end = RuntimeMemory.residentMB()
        print("KFMemory rounds=\(i) startMB=\(start) peakMB=\(peak) endMB=\(end)")
        XCTAssertTrue(end < start + 256)
    }

    @MainActor func testLegacyHeadWithTransactionsIsBackedUpBeforeUpgrade() async throws {
        let root = try Release027Tests().folder()
        defer { try? FileManager.default.removeItem(at:root) }
        let folder = root.appendingPathComponent("ReadingJournal")
        var old = ReadingJournalState(records:[ReadingRecord(kind:.note,note:"旧目录")])
        try ReadingDeltaStorage.checkpoint(old,folder:folder)
        old.records[0].note = "旧版末条增量"
        _ = try ReadingDeltaStorage.append(old,folder:folder)
        let url = folder.appendingPathComponent("head053.json")
        var head = try JSONDecoder().decode(ReadingDeltaStorage.Head.self, from:Data(contentsOf:url))
        head.sequence = nil
        head.tail = nil
        try JSONEncoder().encode(head).write(to:url,options:.atomic)
        let journal = ReadingJournal(storage:root)
        journal.editRecord(old.records[0].id) { $0.note = "新版" }
        try await journal.flush()
        let copies = try ReadingBackupStorage.list(folder)
        XCTAssertTrue(copies.contains { $0.kind == .beforeRestore && $0.state == old })
        XCTAssertEqual(try ReadingDeltaStorage.read(folder).state.records.first?.note,"新版")
    }
}
