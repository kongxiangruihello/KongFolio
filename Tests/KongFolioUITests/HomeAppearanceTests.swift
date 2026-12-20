import AppKit
import SwiftUI
import XCTest
@testable import KongFolio

final class HomeAppearanceTests: XCTestCase {
    func testResumePosition() {
        XCTAssertEqual(HomeWorkspaceLayout.position(last:595,pages:677),596.0/677.0)
        XCTAssertEqual(HomeWorkspaceLayout.position(last:0,pages:1),1)
        XCTAssertNil(HomeWorkspaceLayout.position(last:0,pages:0))
        XCTAssertNil(HomeWorkspaceLayout.position(last:-1,pages:12))
        XCTAssertNil(HomeWorkspaceLayout.position(last:12,pages:12))
    }

    @MainActor func testHomeSizesAndAppearance() async throws {
        let suite = "KongFolio.HomeTest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer {
            defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
        }
        let store = WorkspaceStore(storage:root,readingDefaults:defaults)
        let workspace = store.addWorkspace()
        let window = NSWindow(contentRect:CGRect(x:0,y:0,width:980,height:690),
                              styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        for recent in [false,true] {
            if recent {
                var progress = ReadingProgress()
                progress.last = 595
                progress.pages = 677
                progress.date = Date()
                progress.title = "中国思想史研究：经典诠释与近代学术的转型"
                progress.save(path:root.appendingPathComponent("中国思想史研究.pdf").path,defaults:defaults)
                store.journal.add(ReadingRecord(kind:.note,title:"经学与思想史",note:"比较不同注本对为学的理解。"))
                try await store.journal.flush()
            }
            let host = NSHostingView(rootView:VStack(spacing:0) {
                FunctionToolbar(store:store,leftNavigationVisible:false)
                HomeReadingView(store:store,journal:store.journal,workspace:workspace)
            })
            window.contentView = host
            for appearance in [NSAppearance.Name.aqua,.darkAqua] {
                window.appearance = NSAppearance(named:appearance)
                for width in [360,519,520,759,760,980] {
                    window.setContentSize(CGSize(width:CGFloat(width),height:690))
                    try await Task.sleep(nanoseconds:40_000_000)
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(host.bounds.width,CGFloat(width),accuracy:1)
                    if width == 980, recent, let folder = ProcessInfo.processInfo.environment["KF_HOME_PREVIEW"],
                       let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds) {
                        host.cacheDisplay(in:host.bounds,to:bitmap)
                        let name = appearance == .aqua ? "home-light.png" : "home-dark.png"
                        try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:folder).appendingPathComponent(name))
                    }
                }
            }
            window.contentView = nil
        }
    }
}
