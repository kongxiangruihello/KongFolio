import SwiftUI

struct ReaderSearchEntry: Identifiable {
    let id: String
    let title: String
    let excerpt: String
    let item: ReadingLibraryID?
    let annotation: ResearchAnnotation?

    static func find(_ query:String, journal:ReadingJournalState, annotations:[ResearchAnnotation]) throws -> [Self] {
        let term = AnnotationFilter.folded(query.trimmingCharacters(in:.whitespacesAndNewlines))
        guard !term.isEmpty else { return [] }
        var rows = [Self]()
        for record in journal.records where record.removed == nil {
            try Task.checkCancellation()
            guard record.matches(query) else { continue }
            let text = [record.quote,record.note,record.excerptRemark ?? "",record.pdfOrigin?.contents ?? ""].filter{!$0.isEmpty}.joined(separator:" ")
            let heading = record.kind.rawValue + " · " + (record.citations.first.map(ReadingExportOrdering.citation) ?? record.displayTitle)
            rows.append(Self(id:record.id.uuidString,title:heading,excerpt:text,item:.record(record.id),annotation:nil))
            if rows.count >= 500 { break }
        }
        for mark in annotations {
            try Task.checkCancellation()
            let text = [mark.quote,mark.comment,mark.tags.joined(separator:" ")].joined(separator:" ")
            let title = mark.kind + " · " + URL(fileURLWithPath:mark.path).lastPathComponent + " · PDF 第 \(mark.page+1) 页"
            guard AnnotationFilter.folded(text + " " + title).contains(term) else { continue }
            rows.append(Self(id:"pdf-" + mark.id,title:title,excerpt:text,item:nil,annotation:mark))
            if rows.count >= 1000 { break }
        }
        return rows
    }
}
struct ReaderUnifiedSearch: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var journal: ReadingJournal
    @ObservedObject var research: ResearchStore
    @ObservedObject var vault: ReaderVault
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results = [ReaderSearchEntry]()
    @State private var message = ""
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                TextField("搜索批注、摘录、笔记、出处或标签",text:$query).textFieldStyle(.roundedBorder)
                Button("更新书架批注索引") {
                    vault.run {
                        try await store.indexResearchAnnotations()
                        return "批注索引已更新。暂时不可读的原书保留旧索引。"
                    }
                }.disabled(vault.running)
            }
            Text("当前批注索引 \(research.state.annotations.count) 条 · 匹配 \(results.count) 条 · 最多显示 1,000 条").font(.caption)
            if !message.isEmpty { Text(message).foregroundStyle(.red) }
            List(results) { row in
                HStack {
                    VStack(alignment:.leading) {
                        Text(row.title).bold().lineLimit(2)
                        Text(SearchResultHighlight.text(row.excerpt,query:query)).lineLimit(4)
                    }
                    Spacer()
                    Button(row.item == nil ? "定位原书" : "查看记录") { open(row) }
                }.padding(.vertical,4)
            }
        }.task(id:query + "|\(journal.revisionID)|\(vault.running)") {
            let q = query.trimmingCharacters(in:.whitespacesAndNewlines), state = journal.state, marks = research.state.annotations
            do {
                try await Task.sleep(nanoseconds:180_000_000)
                let job = Task.detached(priority:.userInitiated) { try ReaderSearchEntry.find(q,journal:state,annotations:marks) }
                let matches = try await withTaskCancellationHandler(operation:{try await job.value},onCancel:{job.cancel()})
                try Task.checkCancellation()
                results = matches
            } catch is CancellationError {} catch { message = error.localizedDescription }
        }
    }
    private func open(_ hit:ReaderSearchEntry) {
        if let id = hit.item { dismiss(); store.openReadingItem(id) }
        else if let mark = hit.annotation {
            do {
                let target = ReadingShortcut(path:mark.path,title:URL(fileURLWithPath:mark.path).lastPathComponent,mode:.fixed,position:ViewPosition(selection:mark.page))
                try store.openReadingShortcut(target)
                dismiss()
            } catch { message = error.localizedDescription }
        }
    }
}
struct ReaderPaginationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var research: ResearchStore
    @StateObject private var controller = ResearchController()
    @State private var first = "1"
    @State private var end = ""
    @State private var prefix = ""
    @State private var target = ""
    @State private var notice = ""
    private var path:String { workspace.displayPath ?? "" }
    private var segments:[PrintedPageSegment] { research.state.labels[path] ?? [] }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("当前 PDF 第 \(workspace.selection + 1) 页 · 共 \(workspace.count) 页").font(.headline)
            Text("从当前页开始设置一段印刷页码。新段不能与原有页码段重叠，可分卷设置不同前缀。")
            HStack {
                Text("印刷起始页");TextField("1",text:$first)
                Text("截止 PDF 页");TextField("末页",text:$end)
                Text("前缀");TextField("如 卷一",text:$prefix)
                Button("添加页码段") { add() }.disabled(controller.busy || path.isEmpty)
            }
            HStack {
                TextField("输入完整印刷页码",text:$target)
                Button("跳转") {
                    if !target.isEmpty, let page = research.page(path:path,label:target,count:workspace.count) {
                        workspace.selectPage(page); notice = "已定位至 PDF 第 \(page+1) 页"
                    } else { notice = "未找到对应页，请核对前缀或页码。" }
                }
                Button("复制当前页完整出处") { workspace.copyBookReference(); notice = "已复制" }
            }
            List(segments) { segment in
                HStack {
                    Text("PDF \(segment.start+1) – \(segment.end+1) · " + PrintedPageRow(segment).preview)
                    Spacer()
                    Button("移除此段") { save(segments.filter{$0.id != segment.id}) }.disabled(controller.busy)
                }
            }
            Text(notice.isEmpty ? controller.message : notice).textSelection(.enabled)
        }.textFieldStyle(.roundedBorder)
    }
    private func add() {
        guard let n = Int(first),let last = end.isEmpty ? workspace.count : Int(end),last > workspace.selection,last <= workspace.count,n > 0,n < 1_000_000 else {
            notice = "请检查起始页和截止页。";return
        }
        let item = PrintedPageSegment(start:workspace.selection,end:last-1,first:n,prefix:prefix)
        save(segments+[item])
    }
    private func save(_ values:[PrintedPageSegment]) {
        notice = ""
        controller.savePageRows(values.map { PrintedPageRow($0) },workspace:workspace,research:research)
    }
}
