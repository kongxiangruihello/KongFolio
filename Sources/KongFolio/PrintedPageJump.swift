import SwiftUI

/// Shared by both page-mapping editors. Require a choice for repeated page labels.
struct PrintedPageJump: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var research: ResearchStore
    @State private var query = ""
    @State private var choosing = false
    @State private var message = ""
    private var path: String { workspace.displayPath ?? "" }
    private var hits: [Int] { research.pages(path:path,label:query,count:workspace.count) }

    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                TextField("印刷页码，如 iv、卷一-12",text:$query).onSubmit { jump() }
                Button("跳转") { jump() }.disabled(query.isEmpty)
                    .popover(isPresented:$choosing) {
                        VStack(alignment:.leading,spacing:10) {
                            Text("有多个相同页码，请选择").font(.headline)
                            ScrollView {
                                LazyVStack(alignment:.leading,spacing:8) {
                                    ForEach(hits,id:\.self) { index in
                                        Button(option(index)) { select(index) }
                                    }
                                }
                            }
                        }.padding().frame(width:320,height:225)
                    }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .onChange(of:query) { _,_ in message = ""; choosing = false }
        .onChange(of:path) { _,_ in query = ""; choosing = false; message = "" }
    }

    private func option(_ page: Int) -> String {
        let title = "PDF 第 \(page+1) 页"
        guard let range = research.segment(path:path,page:page) else { return title }
        return title + "（分段 \(range.start+1)–\(min(range.end,workspace.count-1)+1)）"
    }
    private func jump() {
        let pages = hits
        if pages.count > 1 { choosing = true; message = "" }
        else if let page = pages.first { select(page) }
        else { message = research.warning(path:path) ?? "未在已保存的页码段中找到，请核对前缀和号码。" }
    }
    private func select(_ index: Int) {
        choosing = false
        guard hits.contains(index) else { message = "页码已变化，请重新查找。"; return }
        workspace.selectPage(index)
        message = "已定位至 PDF 第 \(index + 1) 页"
    }
}
