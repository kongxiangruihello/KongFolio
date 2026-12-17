import Foundation
import AppKit
import XCTest
@testable import KongFolio

final class Reader0643Tests: XCTestCase {
    func testExactContentCacheSurvivesRenameButRejectsReplacement() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try f.pdf(root)
        let copy = root.appendingPathComponent("copy.pdf")
        let cache = PDFCheckCache()
        let bytes = try Data(contentsOf:file)
        let first = try cache.read(file)
        XCTAssertFalse(first.reused)
        XCTAssertEqual(first.pages,2)
        try bytes.write(to:copy)
        let same = try cache.read(copy)
        XCTAssertTrue(same.reused)
        XCTAssertEqual(same.baseline.path,copy.standardizedFileURL.path)
        let date = Date(timeIntervalSince1970:1500000000)
        try FileManager.default.setAttributes([.modificationDate:date],ofItemAtPath:copy.path)
        try Data(repeating:0,count:bytes.count).write(to:copy,options:.atomic)
        try FileManager.default.setAttributes([.modificationDate:date],ofItemAtPath:copy.path)
        XCTAssertThrowsError(try cache.read(copy))
        XCTAssertThrowsError(try cache.read(copy))
        cache.clear()
        XCTAssertFalse(try cache.read(file).reused)
    }

    func testMismatchAndFailedProbeAreNotCached() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try f.pdf(root)
        let cache = PDFCheckCache()
        XCTAssertThrowsError(try cache.read(file,inspect:{ _ in
            PDFImportProbe053.Result(pages:2,digest:String(repeating:"0",count:64))
        }))
        XCTAssertThrowsError(try cache.read(file,inspect:{ _ in throw CancellationError() }))
        let actual = try cache.read(file)
        XCTAssertFalse(actual.reused)
        XCTAssertTrue(try cache.read(file).reused)
    }

    @MainActor func testDistinctPageNumberSystemsAndAmbiguity() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let store = ResearchStore(storage:root)
        let path = root.appendingPathComponent("多卷本.pdf").path
        try store.update {
            $0.labels[path] = [
                PrintedPageSegment(start:0,end:3,style:.none),
                PrintedPageSegment(start:4,end:11,style:.roman),
                PrintedPageSegment(start:12,end:40),
                PrintedPageSegment(start:41,end:75),
                PrintedPageSegment(start:76,end:426,first:11,prefix:"卷三-")
            ]
        }
        XCTAssertEqual(store.pages(path:path,label:" １２ ",count:427),[23,52])
        XCTAssertNil(store.page(path:path,label:"12",count:427))
        XCTAssertEqual(store.page(path:path,label:"Ⅳ",count:427),7)
        XCTAssertEqual(store.page(path:path,label:"卷三－１２",count:427),77)
        XCTAssertEqual(store.page(path:path,label:"卷三-361",count:427),426)
        XCTAssertNil(store.page(path:path,label:"卷三-362",count:427))
        XCTAssertNil(store.page(path:path,label:"IIII",count:427))
        XCTAssertNil(store.page(path:path,label:"无印刷页码",count:427))
        XCTAssertNil(store.page(path:path,label:String(Int.max),count:427))
        XCTAssertTrue(store.pages(path:path,label:"1",count:0).isEmpty)
        store.setWarning(path:path,message:"原件已变化")
        XCTAssertTrue(store.pages(path:path,label:"12",count:427).isEmpty)
    }

    @MainActor func testCopyBookmarkCitationDoesNotMoveOrEditDocument() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try f.pdf(root,pages:8)
        let store = WorkspaceStore(storage:root)
        store.bootstrap()
        let w = try XCTUnwrap(store.activeWorkspace)
        w.load([file],prepared:.documents([try Data(contentsOf:file)]))
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        let ids = w.readingPageIDs053
        let oldPage = w.selection
        w.copyBookReference(page:5,pasteboard:paste)
        let unmarked = try XCTUnwrap(paste.string(forType:.string))
        XCTAssertTrue(unmarked.contains("PDF 第 6 页"))
        XCTAssertFalse(unmarked.contains("印刷页码"))
        try store.research.update { $0.labels[file.path] = [
            PrintedPageSegment(start:0,end:1,style:.none),
            PrintedPageSegment(start:2,end:7,first:10,prefix:"卷二-")
        ] }
        w.copyBookReference(page:5,pasteboard:paste)
        let labeled = try XCTUnwrap(paste.string(forType:.string))
        XCTAssertTrue(labeled.contains("印刷页码 卷二-13"))
        XCTAssertEqual(w.bookmarkPrintedPages("@卷二-13"),Set([5]))
        XCTAssertNil(w.bookmarkPrintedPages("#6"))
        w.copyBookReference(page:0,pasteboard:paste)
        XCTAssertTrue(paste.string(forType:.string)?.contains("（无印刷页码）") == true)
        store.research.setWarning(path:file.path,message:"待核对")
        XCTAssertNil(w.printedPageLabel(5))
        XCTAssertTrue(w.bookmarkPrintedPages("@卷二-13")?.isEmpty == true)
        XCTAssertEqual(w.selection,oldPage)
        XCTAssertEqual(w.readingPageIDs053,ids)
        XCTAssertFalse(w.dirty)
    }

    @MainActor func testOpenSamplesBoundedAndIndependentOfCloseHistory() throws {
        let p = ReaderPerformance()
        for i in 0..<35 {
            p.recordOpen(ReaderOpenSample(pages:427,sizeMB:i,reused:true,prepareMS:1,fileMS:10,checkMS:0,recordsMS:2))
        }
        XCTAssertEqual(p.openings.count,30)
        XCTAssertTrue(p.recent.isEmpty)
        let row = try XCTUnwrap(p.openings.first)
        p.finishLayout(id:row.id,elapsed:120)
        p.finishLayout(id:row.id,elapsed:240)
        XCTAssertEqual(p.openings.first?.firstLayoutMS,120)
        let json = String(decoding:try JSONEncoder().encode(p.openings),as:UTF8.self)
        XCTAssertFalse(json.contains("digest") || json.contains("path") || json.contains("fileName"))
    }
}
