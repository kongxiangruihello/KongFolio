import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import KongFolio

final class ShelfAppearanceTests: XCTestCase {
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
