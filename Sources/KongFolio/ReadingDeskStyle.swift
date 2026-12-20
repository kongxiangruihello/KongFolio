import SwiftUI

private struct DeskAppearanceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isReadingDesk: Bool {
        get { self[DeskAppearanceKey.self] }
        set { self[DeskAppearanceKey.self] = newValue }
    }
}

struct ReadingDeskHeader: View {
    @Binding var section: ReadingDeskSection
    @Environment(\.colorScheme) private var scheme
    private var ink: Color { ShelfInk.jade(scheme) }
    private let pages: [ReadingDeskSection] = [.search, .excerpts, .notes, .exports]

    var body: some View {
        HStack(spacing: 10) {
            Text("录").font(ShelfInk.title).foregroundStyle(.white)
                .frame(width: 32, height: 34)
                .background(ShelfInk.seal, in: RoundedRectangle(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 3).inset(by: 2).stroke(.white.opacity(0.78)) }
                .accessibilityHidden(true)
            Text("阅读资料库").font(ShelfInk.title).fixedSize()
            ShelfLandscape().frame(minWidth: 0, maxWidth: .infinity, maxHeight: 48)
                .mask(LinearGradient(colors: [.white, .white, .clear], startPoint: .leading, endPoint: .trailing))
            ViewThatFits(in: .horizontal) {
                navigation(icons: true)
                navigation(icons: false)
            }.layoutPriority(1)
        }.frame(height: 48)
            .overlay(alignment: .bottom) { Divider() }
    }

    private func navigation(icons: Bool) -> some View {
        HStack(spacing: icons ? 20 : 12) {
            ForEach(pages, id: \.self) { page in
                let active = section == page || (section == .essays && page == .notes)
                Button { section = page } label: {
                    HStack(spacing: 5) {
                        if icons { Image(systemName: symbol(page)) }
                        Text(page.rawValue)
                    }.font(.system(size: 14, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? ink : Color.primary)
                        .padding(.horizontal, 3).frame(height: 48)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(active ? ink : .clear).frame(height: 3)
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("desk-" + page.rawValue)
            }
        }.fixedSize()
    }

    private func symbol(_ page: ReadingDeskSection) -> String {
        switch page {
        case .search: return "tray.full"
        case .excerpts: return "text.quote"
        case .notes, .essays: return "square.and.pencil"
        case .exports: return "square.and.arrow.up"
        }
    }
}

struct DeskSearchStyle: ViewModifier {
    let focused: Bool
    @Environment(\.isReadingDesk) private var desk
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        if desk {
            content.textFieldStyle(.plain).padding(.horizontal, 9).frame(height: 31)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(focused ? ShelfInk.jade(scheme) : Color.primary.opacity(0.13))
                        .allowsHitTesting(false)
                }
        } else { content.textFieldStyle(.roundedBorder) }
    }
}

struct DeskPlaceholder: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "book.pages").font(.system(size: 36, weight: .light))
                .foregroundStyle(ShelfInk.jade(scheme))
            Text("选择一条资料开始阅读").font(ShelfInk.title)
            Text("在左侧查找记录，选中后可在这里查看和编辑。")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
