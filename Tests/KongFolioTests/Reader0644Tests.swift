import XCTest
import AppKit
import PDFKit
@testable import KongFolio

final class Reader0644Tests: XCTestCase {
    @MainActor func testShelfStagesWithoutReadingFileOnMainThread() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root)
        store.bootstrap()
        let file = try f.pdf(root)
        try store.openLibraryBook(LibraryBook(path:file.path,title:"原书"),resolvedFile:file)
        let w = try XCTUnwrap(store.activeWorkspace)
        XCTAssertEqual(w.sourceURL?.path,file.path)
        XCTAssertTrue(w.isImporting)
        XCTAssertNil(w.fileBaseline)
        w.cancelImport()
        XCTAssertFalse(w.busy)
        XCTAssertNil(w.openingPreview)
    }

    @MainActor func testOnlyCurrentRequestedPreviewCanAppear() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try f.pdf(root,pages:3)
        let data = try PDFImportProbe053.preview(file,page:2)
        XCTAssertNotNil(NSImage(data:data))
        XCTAssertThrowsError(try PDFImportProbe053.preview(file,page:3))
        let w = Workspace(storage:root)
        w.pendingView = ViewPosition(selection:2)
        w.isImporting = true
        let id = w.importGeneration
        let start = ReaderCloseSample.now()
        w.receivePreview(data,page:0,generation:id,start:start)
        XCTAssertNil(w.openingPreview)
        w.receivePreview(data,page:2,generation:id,start:start)
        XCTAssertEqual(w.openingPreview?.page,2)
        XCTAssertEqual(w.count,0)
        w.cancelImport()
        XCTAssertNil(w.openingPreview)
        w.isImporting = true
        w.receivePreview(data,page:2,generation:id,start:start)
        XCTAssertNil(w.openingPreview)
        w.cancelImport()
    }

    @MainActor func testParallelCompanionStillChecksDigestManifestAndBounds() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root); ReadingDocumentStore.evictOCR() }
        let file = try f.pdf(root,pages:3)
        let w = try f.open(file,storage:root)
        let bytes = try Data(contentsOf:file)
        w.bookmarks = [PageBookmark(page:2,label:"末页")]
        w.ocrRegions = [2:[RecognizedLine(text:"末页文字",box:CGRect(x:0,y:0,width:1,height:1))]]
        try ReadingDocumentStore.write(w.makeArchive(pdf:bytes),source:file,storage:root)
        let prefetch = try XCTUnwrap(ReadingDocumentStore.prefetch(file,storage:root))
        let valid = try PreparedReading.read(file,bytes:bytes,storage:root,verifiedPages:3,prefetched:prefetch)
        XCTAssertEqual(valid.companion?.reading?.bookmarks.first?.label,"末页")
        XCTAssertEqual(valid.companion?.ocrRegions?[2]?.first?.text,"末页文字")
        let wrong = try PreparedReading.read(file,bytes:bytes + Data([0]),storage:root,verifiedPages:3,prefetched:prefetch)
        XCTAssertNil(wrong.companion)
        XCTAssertNotNil(wrong.warning)
        let badPage = try PreparedReading.read(file,bytes:bytes,storage:root,verifiedPages:2,prefetched:prefetch)
        XCTAssertNil(badPage.companion)
        XCTAssertNotNil(badPage.warning)
        w.bookmarks = [PageBookmark(page:1,label:"新书签")]
        try ReadingDocumentStore.write(w.makeArchive(pdf:bytes),source:file,storage:root)
        let changed = try PreparedReading.read(file,bytes:bytes,storage:root,verifiedPages:3,prefetched:prefetch)
        XCTAssertEqual(changed.companion?.reading?.bookmarks.first?.label,"新书签")
        let blob = try ReadingDocumentStore.blobURL(prefetch.target,XCTUnwrap(prefetch.record.ocrKey))
        try Data([1,2]).write(to:blob)
        XCTAssertNil(ReadingDocumentStore.prefetch(file,storage:root))
        let broken = try PreparedReading.read(file,bytes:bytes,storage:root,verifiedPages:3)
        XCTAssertNil(broken.companion)
        XCTAssertNotNil(broken.warning)
    }
}
