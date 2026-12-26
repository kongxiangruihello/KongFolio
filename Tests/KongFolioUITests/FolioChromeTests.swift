import AppKit
import XCTest
import SwiftUI
@testable import KongFolio

final class FolioChromeTests: XCTestCase {
    @MainActor func testContrastAndToolbarCoverage() throws {
        for dark in [false,true] {
            func luminance(_ color:NSColor) -> Double {
                let rgb = color.usingColorSpace(.sRGB)!
                let c = [rgb.redComponent,rgb.greenComponent,rgb.blueComponent].map { component -> Double in
                    let v = Double(component)
                    return v <= 0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4)
                }
                return c[0]*0.2126 + c[1]*0.7152 + c[2]*0.0722
            }
            let a = luminance(FolioAppearance.ink(dark))
            let b = luminance(FolioAppearance.sheet(dark))
            XCTAssertGreaterThan((max(a,b)+0.05)/(min(a,b)+0.05),4.5)
        }
        let profile = ReaderToolbarProfile()
        for width in [380.0,560,800,1100,1440] {
            let visible = profile.visible(width:width,context:.pdf)
            let hidden = profile.hidden(width:width,context:.pdf)
            XCTAssertTrue(Set(visible).isDisjoint(with:hidden))
            XCTAssertTrue(Set(profile.actions.filter{ReaderToolbarContext.pdf.supports($0)}).isSubset(of:Set(visible+hidden)))
        }
    }

    @MainActor func testWorkspaceAndToolbarSettings() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let store = WorkspaceStore(storage:folder)
        store.addWorkspace()
        let workspace = store.newPDF()
        workspace.isMakingPDF = false
        workspace.title = "论语导读 · 学而篇"
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1100,height:700),
                              styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.applyFolioAppearance()
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let host = NSHostingView(rootView:RootView(store:store))
        window.contentView = host
        for appearance in [NSAppearance.Name.aqua,.darkAqua] {
            window.appearance = NSAppearance(named:appearance)
            for width in [380,700,1100] {
                window.setContentSize(CGSize(width:CGFloat(width),height:700))
                try await Task.sleep(nanoseconds:160_000_000)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(workspace.count,1)
                XCTAssertEqual(store.activeWorkspace?.id,workspace.id)
                try snapshot(host,"reader-\(width)-"+appearance.rawValue)
            }
        }
        let settings = NSHostingView(rootView:ReaderToolbarSettings(profile:.constant(ReaderToolbarProfile())))
        window.contentView = settings
        for appearance in [NSAppearance.Name.aqua,.darkAqua] {
            window.appearance = NSAppearance(named:appearance)
            window.setContentSize(CGSize(width:650,height:600))
            try await Task.sleep(nanoseconds:120_000_000)
            settings.layoutSubtreeIfNeeded()
            try snapshot(settings,"tools-"+appearance.rawValue)
        }
    }

    @MainActor private func snapshot(_ view:NSView,_ name:String) throws {
        guard let folder = ProcessInfo.processInfo.environment["KF_HOME_PREVIEW"],
              let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { return }
        view.cacheDisplay(in:view.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:folder).appendingPathComponent(name+".png"))
    }
}
