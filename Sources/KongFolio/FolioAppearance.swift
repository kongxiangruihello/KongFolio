import SwiftUI
import AppKit

/// UI surfaces only. PDF pages, authored colours and export rendering never use this palette.
enum FolioAppearance {
    static let panelTitle = Font.custom("STSongti-SC-Bold", size: 19, relativeTo: .title2)

    static func ink(_ dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed:0.55,green:0.82,blue:0.76,alpha:1)
             : NSColor(srgbRed:0.09,green:0.33,blue:0.30,alpha:1)
    }
    static func sheet(_ dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed:0.12,green:0.14,blue:0.14,alpha:1)
             : NSColor(srgbRed:0.983,green:0.977,blue:0.953,alpha:1)
    }
    static func isDark(_ appearance:NSAppearance) -> Bool {
        appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
    }
    static let accentNS = NSColor(name:nil) { ink(isDark($0)) }
    static let paperNS = NSColor(name:nil) { sheet(isDark($0)) }
    static let deskNS = NSColor(name:nil) { appearance in
        let dark = isDark(appearance)
        return dark ? NSColor(srgbRed:0.085,green:0.10,blue:0.10,alpha:1)
                    : NSColor(srgbRed:0.90,green:0.90,blue:0.87,alpha:1)
    }
    static let paper = Color(nsColor:paperNS)
    static let inkColor = Color(nsColor:accentNS)
    static let solidInk = Color(nsColor:ink(false))
}

private struct FolioSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content:Content) -> some View {
        let ink = ShelfInk.jade(scheme)
        content.tint(ink).accentColor(ink)
            .background(ShelfInk.paper(scheme))
    }
}

extension View {
    func folioSurface() -> some View { modifier(FolioSurface()) }
    func folioBar() -> some View {
        background(FolioAppearance.paper)
            .environment(\.toolbarIconTone,FolioAppearance.inkColor)
    }
}

/// A compact imprint used in utility windows, sized to fit existing title rows.
struct FolioTitle: View {
    let seal:String
    let title:String
    init(_ seal:String,_ title:String) { self.seal = seal;self.title = title }
    var body:some View {
        HStack(spacing:8) {
            Text(seal).font(ShelfInk.book).foregroundStyle(.white)
                .frame(width:24,height:25)
                .background(ShelfInk.seal,in:RoundedRectangle(cornerRadius:3))
                .overlay { RoundedRectangle(cornerRadius:2).inset(by:1.5).stroke(.white.opacity(0.8)) }
                .accessibilityHidden(true)
            Text(title).font(FolioAppearance.panelTitle).accessibilityAddTraits(.isHeader)
        }
    }
}

extension NSWindow {
    @MainActor func applyFolioAppearance() {
        backgroundColor = FolioAppearance.paperNS
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
    }
}

struct FolioNavigation: View {
    @Binding var selection: SidebarTab
    private let tabs:[SidebarTab] = [.pages,.outline,.bookmarks]
    var body:some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:6) {
                ForEach(tabs) { tab in
                    let selected = selection == tab
                    Button { selection = tab } label: {
                        Text(tab.title).font(.system(size:13,weight:selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Brand.accent : Color.primary)
                            .padding(.horizontal,4).frame(height:27)
                            .overlay(alignment:.bottom) {
                                Rectangle().fill(selected ? Brand.accent : Color.clear).frame(height:2)
                            }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.fixedSize()
            Picker("导航",selection:$selection) {
                ForEach(tabs) { Text($0.title).tag($0) }
            }.labelsHidden()
        }
    }
}
