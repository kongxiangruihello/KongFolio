import SwiftUI
import AppKit

struct BookmarkSidebar: View {
    @ObservedObject var workspace: Workspace
    @State private var query = ""
    @State private var order: BookmarkListOrder = .added
    @State private var editing: PageBookmark?
    @State private var proposed = ""
    @State private var matches: [PageBookmark] = []
    @State private var completed: Request?
    @State private var visibleCount = 128

    private struct Request: Equatable {
        let items: [PageBookmark]
        let query: String
        let order: BookmarkListOrder
        let printed: Set<Int>?
    }

    var body: some View {
        let request = Request(items:workspace.bookmarks,query:query,order:order,
                              printed:workspace.bookmarkPrintedPages(query))
        let direct = query.isEmpty && order == .added
        VStack(alignment:.leading,spacing:8) {
            controls.padding(.horizontal,10)
            if request.items.isEmpty {
                Text("还没有书签。可为当前页添加书签。").foregroundStyle(.secondary).padding(10)
            } else if direct || completed == request {
                rows(direct ? request.items : matches)
            } else {
                ProgressView().controlSize(.small).padding(10)
            }
            Spacer(minLength:0)
        }
        .task(id:request) {
            visibleCount = 128
            guard !direct else { completed = nil; matches = []; return }
            if !request.query.isEmpty {
                do { try await Task.sleep(nanoseconds:120_000_000) } catch { return }
            }
            let worker = Task.detached(priority:.userInitiated) {
                if let pages = request.printed {
                    return request.order.rows(request.items.filter { pages.contains($0.page) },query:"")
                }
                return request.order.rows(request.items,query:request.query)
            }
            let result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled else { return }
            matches = result
            completed = request
        }
        .sheet(item:$editing) { item in
            VStack(alignment:.leading,spacing:14) {
                Text("重命名书签").font(.headline)
                TextField("书签名称",text:$proposed)
                HStack {
                    Spacer()
                    Button("取消") { editing = nil }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        if workspace.renameBookmark(item,to:proposed) { query = "" }
                        editing = nil
                    }.keyboardShortcut(.defaultAction)
                    .disabled(!workspace.canEditBookmarks || !workspace.bookmarks.contains(item) ||
                              proposed.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                              proposed.trimmingCharacters(in:.whitespacesAndNewlines) == item.label)
                }
            }.padding(20).frame(width:360)
        }
    }

    private var controls: some View {
        VStack(spacing:8) {
            TextField("书签名称（可选）",text:$workspace.bookmarkName)
                .onSubmit { add() }
            HStack {
                Button("添加当前页") { add() }.disabled(!workspace.canEditBookmarks)
                Spacer(minLength:2)
                Menu {
                    Picker("书签排序",selection:$order) {
                        ForEach(BookmarkListOrder.allCases,id:\.self) { item in Text(item.rawValue).tag(item) }
                    }
                } label: { Image(systemName:"arrow.up.arrow.down") }
                .fixedSize().help(order.rawValue).accessibilityLabel("书签排序")
            }
            HStack(spacing:4) {
                TextField("搜名称或页码",text:$query)
                    .help("名称支持简繁通查。#12 查 PDF 第 12 页，@12 查手动设置的印刷页码")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("清除书签筛选")
                }
            }
        }
    }

    private func add() {
        guard workspace.canEditBookmarks else { return }
        workspace.addBookmark()
        query = ""
    }

    @ViewBuilder private func rows(_ items: [PageBookmark]) -> some View {
        Text("\(items.count) / \(workspace.bookmarks.count) 条书签 · \(order.rawValue)")
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal,10)
        if items.isEmpty {
            Text(workspace.bookmarkPrintedPages(query) == nil ? "没有匹配的书签" : "没有符合该印刷页码的书签，请核对已保存的页码段。")
                .foregroundStyle(.secondary).padding(10)
        } else {
            List(items.prefix(visibleCount)) { item in
                HStack(spacing:6) {
                    Button { workspace.selectPage(item.page) } label: {
                        VStack(alignment:.leading,spacing:3) {
                            Text(item.label).lineLimit(2)
                            Text(pageText(item.page)).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(item.label)
                    .contextMenu {
                        Button("复制此页完整出处") { workspace.copyBookReference(page:item.page) }
                        Button("复制书签名称") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(item.label,forType:.string)
                        }
                    }
                    Button { proposed = item.label; editing = item } label: { AppIcon("pencil") }
                        .buttonStyle(.plain).disabled(!workspace.canEditBookmarks)
                        .help("重命名").accessibilityLabel("重命名书签")
                    Button { workspace.deleteBookmark(item.id) } label: { AppIcon("trash") }
                        .buttonStyle(.plain).disabled(!workspace.canEditBookmarks)
                        .help("删除书签，可撤销").accessibilityLabel("删除书签")
                }.onAppear {
                    if visibleCount < items.count, item.id == items[visibleCount - 1].id {
                        visibleCount = min(items.count,visibleCount + 128)
                    }
                }.listRowBackground(item.page == workspace.selection ? Color.accentColor.opacity(0.12) : Color.clear)
            }
        }
    }

    private func pageText(_ index: Int) -> String {
        let physical = "第 \(index + 1) 页"
        guard let label = workspace.printedPageLabel(index) else { return physical }
        return physical + " · " + (label == "无印刷页码" ? label : "印刷页码 " + label)
    }
}
