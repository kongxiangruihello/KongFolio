import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import KongFolio

final class ShelfAppearanceTests: XCTestCase {
    @MainActor func testFavoritesAreLiveAndLeaveTheShelfIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root.appendingPathComponent("Library"))
        let files = ["甲.pdf","乙.pdf"].map { root.appendingPathComponent($0) }
        let document = PDFDocument()
        document.insert(PDFPage(),at:0)
        // The shelf deduplicates by content. Use distinct one- and two-page PDFs.
        try XCTUnwrap(document.dataRepresentation()).write(to:files[0])
        document.insert(PDFPage(),at:1)
        try XCTUnwrap(document.dataRepresentation()).write(to:files[1])
        try store.library.add(files)
        let original = Set(store.library.books.map(\.id))
        XCTAssertEqual(original.count,2)
        store.libraryTab = ReadingHistoryPage.history.rawValue
        store.openFavorites()
        XCTAssertTrue(store.showReadingHistory && store.showingFavorites)
        let view = BookLibraryView(store:store,library:store.library,favoritesOnly:true)
        XCTAssertTrue(view.catalogBooks.isEmpty)
        try await store.library.setDocumentFavorite(true,url:files[0])
        XCTAssertEqual(view.catalogBooks.map { URL(fileURLWithPath:$0.path).lastPathComponent },["甲.pdf"])
        let defaults = try XCTUnwrap(UserDefaults(suiteName:UUID().uuidString))
        defaults.set("乙",forKey:"KongFolio.shelf.query")
        for width in [360,680,1102] {
            let host = NSHostingView(rootView:view.defaultAppStorage(defaults)
                .frame(width:CGFloat(width),height:580))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width,CGFloat(width),accuracy:1)
        }
        XCTAssertEqual(defaults.string(forKey:"KongFolio.shelf.query"),"乙")
        try await store.library.setDocumentFavorite(false,url:files[0])
        XCTAssertTrue(view.catalogBooks.isEmpty)
        XCTAssertEqual(Set(store.library.books.map(\.id)),original)
        store.showReadingHistory = false
        XCTAssertFalse(store.showingFavorites)
        XCTAssertEqual(store.libraryTab,ReadingHistoryPage.history.rawValue)
    }

    @MainActor func testShelfLayoutWithLongTitle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root.appendingPathComponent("Library"))
        let url = root.appendingPathComponent(String(repeating:"晚清思想史与经典诠释",count:5)+".pdf")
        let document = PDFDocument()
        document.insert(PDFPage(),at:0)
        try XCTUnwrap(document.dataRepresentation()).write(to:url)
        try store.library.add([url])
        let book = try XCTUnwrap(store.library.books.first)
        let defaults = try XCTUnwrap(UserDefaults(suiteName:UUID().uuidString))
        defaults.set(book.id.uuidString,forKey:"KongFolio.shelf.focused")
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            for width in [360, 680, 720, 940, 1102] {
                let view = BookLibraryView(store:store,library:store.library)
                    .environment(\.colorScheme,scheme).defaultAppStorage(defaults)
                    .frame(width:CGFloat(width),height:580)
                let host = NSHostingView(rootView:view)
                host.setFrameSize(NSSize(width:CGFloat(width),height:580))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.fittingSize.width,CGFloat(width),accuracy:1)
                XCTAssertEqual(store.library.books.first?.id,book.id)
            }
        }
    }
}
