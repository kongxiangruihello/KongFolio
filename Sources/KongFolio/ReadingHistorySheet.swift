import SwiftUI

enum ReadingHistoryPage: Int, CaseIterable, Identifiable {
    case bookshelf = 0, history = 2, shortcuts = 1
    var id: Self { self }

    var title: String {
        switch self {
        case .bookshelf: "个人书架"
        case .history: "阅读历史"
        case .shortcuts: "阅读快捷方式"
        }
    }

    var icon: String {
        switch self {
        case .bookshelf: "books.vertical"
        case .history: "clock"
        case .shortcuts: "link"
        }
    }

    var help: String {
        switch self {
        case .bookshelf: "浏览和整理你手动加入书架的文献"
        case .history: "查看最近打开的文献与上次阅读位置"
        case .shortcuts: "管理继续阅读或跳到指定页的快捷方式"
        }
    }
}

extension WorkspaceStore {
    func openReadingHistory(_ page: ReadingHistoryPage) {
        libraryTab = page.rawValue
        showReadingHistory = true
    }
}

struct ReadingHistorySheet: View {
    @ObservedObject var store: WorkspaceStore
    @Environment(\.colorScheme) private var scheme
    private var ink: Color { ShelfInk.jade(scheme) }
    private var page: ReadingHistoryPage { ReadingHistoryPage(rawValue:store.libraryTab) ?? .bookshelf }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("藏").font(ShelfInk.title).foregroundStyle(.white)
                    .frame(width: 32, height: 34)
                    .background(ShelfInk.seal, in: RoundedRectangle(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 3).inset(by: 2).stroke(.white.opacity(0.78)) }
                    .accessibilityHidden(true)
                Text(store.showingFavorites ? "我的收藏" : "个人书架与阅读记录").font(ShelfInk.title).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Button("完成") { store.showReadingHistory = false }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 18).frame(height: 60)
                .background {
                    GeometryReader { bounds in
                        if bounds.size.width > 505 {
                            ShelfLandscape().frame(width: bounds.size.width - 380, height: 60)
                                .padding(.leading, 270)
                        }
                    }
                }
            if !store.showingFavorites {
                HStack(spacing: 16) {
                    ForEach(ReadingHistoryPage.allCases) { destination in
                        navigationButton(destination)
                    }
                }.padding(.horizontal, 16)
            }
            Divider()
            pageContent
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }.tint(ink).accentColor(ink).environment(\.toolbarIconTone, ink)
            .background(ShelfInk.paper(scheme))
            .adaptiveSheet(width:1120,height:680,minimumWidth:360)
            .modifier(ShelfQueueProblemAlert(store:store,inShelf:true))
    }

    private func navigationButton(_ destination:ReadingHistoryPage) -> some View {
        let selected = page == destination
        return Button {
            store.libraryTab = destination.rawValue
        } label: {
            Label(destination.title,systemImage:destination.icon)
                .font(.callout.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal,2)
                .frame(minHeight:32)
                .foregroundStyle(selected ? ink : Color.secondary)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(selected ? ink : Color.clear).frame(height: 2)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(destination.help)
        .accessibilityLabel(destination.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reading-history-page-\(destination.rawValue)")
    }

    @ViewBuilder private var pageContent: some View {
        if store.showingFavorites {
            BookLibraryView(store:store,library:store.library,favoritesOnly:true)
        } else {
            historyContent
        }
    }

    @ViewBuilder private var historyContent: some View {
        switch page {
        case .bookshelf:
            BookLibraryView(store:store,library:store.library)
        case .history:
            ReadingHistoryOnlyView(store:store)
        case .shortcuts:
            ShortcutManagerView(store:store,library:store.library)
        }
    }
}
