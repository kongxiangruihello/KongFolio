import Foundation
import PDFKit
import XCTest
@testable import KongFolio

final class Reader0642Tests: XCTestCase {
    @MainActor func testBookmarkUndoPreserves487PageDocumentAndOriginal() async throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try f.pdf(root,pages:487)
        let original = try Data(contentsOf:file)
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath:file.path)
        let store = WorkspaceStore(storage:root)
        store.bootstrap()
        let w = try XCTUnwrap(store.activeWorkspace)
        w.load([file],prepared:.documents([original]))
        let doc = w.document
        let ids = w.readingPageIDs053
        w.selectPage(486)
        w.bookmarkName = "史料"
        w.addBookmark()
        let added = try XCTUnwrap(w.bookmarks.first)
        XCTAssertTrue(w.renameBookmark(added,to:"  晚清史料  "))
        let renamed = try XCTUnwrap(w.bookmarks.first)
        XCTAssertEqual(renamed.id,added.id)
        XCTAssertEqual(renamed.label,"晚清史料")
        w.deleteBookmark(renamed.id)
        w.undo()
        XCTAssertEqual(w.bookmarks,[renamed])
        w.undo()
        XCTAssertEqual(w.bookmarks,[added])
        w.undo()
        XCTAssertTrue(w.bookmarks.isEmpty)
        w.redo()
        w.redo()
        XCTAssertEqual(w.bookmarks,[renamed])
        XCTAssertTrue(w.document === doc)
        XCTAssertEqual(w.readingPageIDs053,ids)
        XCTAssertTrue(w.canSaveCompanionOnly)
        XCTAssertTrue(w.history.allSatisfy { $0.isBookmark && $0.snapshotBytes == 0 })
        let done = await w.finishPendingSave()
        XCTAssertTrue(done)
        store.close(w.id)
        XCTAssertEqual(w.count,0)
        let after = try fm.attributesOfItem(atPath:file.path)
        XCTAssertEqual(attrs[.systemFileNumber] as? NSNumber,after[.systemFileNumber] as? NSNumber)
        XCTAssertEqual(attrs[.modificationDate] as? Date,after[.modificationDate] as? Date)
        XCTAssertEqual(try Data(contentsOf:file),original)
        let reopened = try f.open(file,storage:root,slot:"again")
        XCTAssertEqual(reopened.bookmarks,[renamed])
    }

    @MainActor func testStaleAndEmptyRenameDoNotTouchHistory() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let w = try f.open(f.pdf(root),storage:root)
        w.bookmarkName = "甲"
        w.addBookmark()
        let first = try XCTUnwrap(w.bookmarks.first)
        XCTAssertFalse(w.renameBookmark(first,to:"   "))
        XCTAssertFalse(w.renameBookmark(first,to:"甲"))
        w.deleteBookmark(UUID())
        XCTAssertEqual(w.history.count,1)
        XCTAssertTrue(w.renameBookmark(first,to:"乙"))
        XCTAssertFalse(w.renameBookmark(first,to:"过期"))
        w.undo()
        w.addBookmark()
        XCTAssertFalse(w.canRedo)
        XCTAssertEqual(w.bookmarks.first,first)
    }

    @MainActor func testReadingLockKeepsPDFUndoBlockedUnderBookmark() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let w = try f.open(f.pdf(root),storage:root)
        w.rotate()
        let rotation = w.document.page(at:0)?.rotation
        w.readingLocked = true
        w.addBookmark()
        XCTAssertTrue(w.canUndo)
        w.undo()
        XCTAssertTrue(w.bookmarks.isEmpty)
        XCTAssertFalse(w.canUndo)
        w.undo()
        XCTAssertEqual(w.document.page(at:0)?.rotation,rotation)
        XCTAssertTrue(w.pdfNeedsWrite)
        w.redo()
        XCTAssertEqual(w.bookmarks.count,1)
        XCTAssertFalse(w.canSaveCompanionOnly)
    }

    @MainActor func testUndoCacheRestoresSingleBookmarkAndRetainsSamePageOrder() throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let w = try f.open(f.pdf(root),storage:root)
        for name in ["甲","乙","丙"] { w.bookmarkName = name; w.addBookmark() }
        let entries = w.bookmarks
        w.deleteBookmark(entries[1].id)
        let cache = root.appendingPathComponent("tab.plist")
        let session = try TabMemoryStore.Session(archive:w.snapshot(), history:w.history.map { try TabMemoryStore.Entry($0) }, future:[])
        try TabMemoryStore.write(session,to:cache)
        let (restored,history,_,_) = try TabMemoryStore.read(cache)
        let other = Workspace(storage:root,slot:"restored")
        try other.restore(restored.archive)
        other.history = history
        other.undo()
        XCTAssertEqual(other.bookmarks,entries)
        other.redo()
        XCTAssertEqual(other.bookmarks,[entries[0],entries[2]])
    }

    func testBookmarkSearchAndDisplayOrder() {
        let a = PageBookmark(page:486,label:"萬國公報")
        let b = PageBookmark(page:0,label:"卷487")
        let c = PageBookmark(page:0,label:"OCR 史料")
        let items = [a,b,c]
        XCTAssertEqual(BookmarkListOrder.page.rows(items,query:""),[b,c,a])
        XCTAssertEqual(BookmarkListOrder.added.rows(items,query:"万国"),[a])
        XCTAssertEqual(BookmarkListOrder.added.rows(items,query:"487"),[a,b])
        XCTAssertEqual(BookmarkListOrder.page.rows(items,query:"＃４８７"),[a])
        XCTAssertEqual(BookmarkListOrder.page.rows(items,query:"ocr"),[c])
        XCTAssertEqual(BookmarkListOrder.page.rows(items,query:"#1"),[b,c])
        XCTAssertTrue(BookmarkListOrder.page.rows(items,query:"#0").isEmpty)
    }

    @MainActor func testTurnPageWhileSavingDoesNotInvalidateCompanion() async throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try f.pdf(root)
        let w = try f.open(file,storage:root)
        w.addBookmark()
        let gate = DispatchSemaphore(value:0)
        w.savePreparation = { _ = gate.wait(timeout:.now()+5) }
        let task = Task { await w.saveInBackground() }
        let deadline = Date().addingTimeInterval(3)
        while !w.saving && Date() < deadline { try await Task.sleep(nanoseconds:1_000_000) }
        XCTAssertTrue(w.saving)
        let generation = w.privateDataGeneration
        w.selectPage(1)
        gate.signal()
        let saved = await task.value
        XCTAssertTrue(saved)
        XCTAssertEqual(w.privateDataGeneration,generation)
        XCTAssertTrue(w.closePrepared)
        XCTAssertTrue(w.closeDocument())
        XCTAssertEqual(ReadingProgress.load(path:file.path,defaults:w.readingDefaults).last,1)
    }

    @MainActor func testNewBookmarkDuringWriteStillRequiresSecondSave() async throws {
        let f = Release038Tests(), root = try f.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = try f.pdf(root)
        let w = try f.open(file,storage:root)
        w.bookmarkName = "一"
        w.addBookmark()
        let gate = DispatchSemaphore(value:0)
        w.savePreparation = { _ = gate.wait(timeout:.now()+5) }
        let task = Task { await w.saveInBackground() }
        let deadline = Date().addingTimeInterval(3)
        while !w.saving && Date() < deadline { try await Task.sleep(nanoseconds:1_000_000) }
        XCTAssertTrue(w.saving)
        w.savePreparation = nil
        w.selectPage(1)
        w.bookmarkName = "二"
        w.addBookmark()
        gate.signal()
        let first = await task.value
        XCTAssertTrue(first)
        XCTAssertTrue(w.dirty)
        let ready = await w.finishPendingSave()
        XCTAssertTrue(ready)
        XCTAssertTrue(w.closeDocument())
        let reopened = try f.open(file,storage:root,slot:"verify")
        XCTAssertEqual(reopened.bookmarks.map(\.label),["一","二"])
        XCTAssertEqual(reopened.bookmarks.map(\.page),[0,1])
    }
}
