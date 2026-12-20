import AppKit
import SwiftUI
import XCTest
@testable import KongFolio

final class ReadingRecordAppearanceTests: XCTestCase {
    @MainActor func testReadingSidePanels() async throws {
        let suite = "KongFolio.RecordTest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer {
            defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
        }
        let store = WorkspaceStore(storage:root,readingDefaults:defaults)
        let source = SourceRef(path:root.appendingPathComponent("论语.pdf").path,fileName:"论语.pdf",page:2)
        let citation = ReadingCitation(source:source,title:"论语·学而")
        let excerpt = ReadingRecord(kind:.excerpt,title:"学与习的关系",quote:"学而时习之，不亦说乎？有朋自远方来，不亦乐乎？人不知而不愠，不亦君子乎？",citations:[citation])
        let note = ReadingRecord(kind:.note,title:"从为学到修身",note:"比较不同注本对“习”的解释。",citations:[citation])
        store.journal.add(excerpt)
        store.journal.add(note)
        try await store.journal.flush()
        let window = NSWindow(contentRect:CGRect(x:0,y:0,width:374,height:820),
                              styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let host = NSHostingView(rootView:RightReadingPanelLayout(store:store) { Color.clear })
        window.contentView = host
        for record in [excerpt,note] {
            let section:ReadingDeskSection = record.kind == .note ? .notes : .excerpts
            store.showReadingPanel(section)
            for detail in [false,true] {
                store.readingRecordID = detail ? record.id : nil
                try await Task.sleep(nanoseconds:400_000_000)
                for appearance in [NSAppearance.Name.aqua,.darkAqua] {
                    window.appearance = NSAppearance(named:appearance)
                    for width in [304,374,444] {
                        window.setContentSize(CGSize(width:CGFloat(width),height:820))
                        try await Task.sleep(nanoseconds:50_000_000)
                        host.layoutSubtreeIfNeeded()
                        XCTAssertEqual(host.bounds.width,CGFloat(width),accuracy:1)
                        if width == 374, let folder = ProcessInfo.processInfo.environment["KF_HOME_PREVIEW"],
                           let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds) {
                            host.cacheDisplay(in:host.bounds,to:bitmap)
                            let name = (section == .notes ? "note" : "excerpt") + (detail ? "-detail" : "-list") + (appearance == .aqua ? "-light.png" : "-dark.png")
                            try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:folder).appendingPathComponent(name))
                        }
                    }
                }
                XCTAssertEqual(store.journal.record(record.id)?.quote,record.quote)
                XCTAssertEqual(store.journal.record(record.id)?.note,record.note)
                XCTAssertEqual(store.journal.record(record.id)?.citations.first?.source.page,2)
            }
        }
    }
}
