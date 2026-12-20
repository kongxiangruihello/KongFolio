import AppKit
import SwiftUI
import XCTest
@testable import KongFolio

final class ReadingDeskAppearanceTests: XCTestCase {
    @MainActor func testDeskSectionsAndAppearance() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = WorkspaceStore(storage:root)
        let excerpt = ReadingRecord(kind:.excerpt,quote:"学而时习之，不亦说乎？有朋自远方来，不亦乐乎？")
        let note = ReadingRecord(kind:.note,note:"从为学到修身，试比较《论语》不同注本对习字的解释。")
        store.journal.add(excerpt)
        store.journal.add(note)
        try await store.journal.flush()
        let window = NSWindow(contentRect:CGRect(x:0,y:0,width:940,height:760),
                              styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let host = NSHostingView(rootView:ReadingDeskView(store:store,journal:store.journal,
            section:.constant(.search))
            .environment(\.isReadingDesk,true))
        window.contentView = host
        for scheme in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named:scheme)
            for section in [ReadingDeskSection.search,.excerpts,.notes,.exports] {
                host.rootView = ReadingDeskView(store:store,journal:store.journal,section:.constant(section))
                    .environment(\.isReadingDesk,true)
                for size in [CGSize(width:600,height:460),CGSize(width:940,height:760)] {
                    window.setContentSize(size)
                    await Task.yield()
                    host.layoutSubtreeIfNeeded()
                    XCTAssertGreaterThan(host.bounds.width,0)
                    XCTAssertTrue(host.bounds.height.isFinite && host.bounds.height > 0)
                }
            }
        }
        XCTAssertEqual(store.journal.record(excerpt.id)?.quote,excerpt.quote)
        XCTAssertEqual(store.journal.record(note.id)?.note,note.note)
    }
}
