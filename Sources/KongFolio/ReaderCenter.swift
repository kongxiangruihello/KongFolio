import SwiftUI
import AppKit

struct ReaderCenter: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var vault: ReaderVault
    @ObservedObject var performance: ReaderPerformance
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var includeBooks = false
    @State private var diagnosticMessage = ""
    @State private var showOpening = true
    private var workspaces: [Workspace] { store.tabs.compactMap(\.workspace) }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("阅读工作台").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("功能",selection:$tab) {
                Text("运行状态").tag(0)
                Text("备份与检查").tag(1)
                Text("查找移动的原书").tag(2)
                Text("批注与摘录").tag(3)
                Text("页码与出处").tag(4)
            }.pickerStyle(.segmented).labelsHidden()
            Divider()
            if tab == 0 { runtime }
            if tab == 1 { backups }
            if tab == 2 { relocation }
            if tab == 3 { ReaderUnifiedSearch(store:store,journal:store.journal,research:store.research,vault:vault) }
            if tab == 4 {
                if let w = store.commandWorkspace, w.count > 0 { ReaderPaginationPanel(workspace:w,research:store.research) }
                else { Text("请先打开一本 PDF。"); Spacer() }
            }
            if vault.running || !vault.message.isEmpty {
                HStack {
                    if vault.running { ProgressView().controlSize(.small); Button("停止") { vault.cancel() } }
                    Text(vault.message).foregroundStyle(vault.failure ? Color.red : Color.secondary)
                        .font(.callout).textSelection(.enabled).lineLimit(4)
                }
            }
        }.padding(22).adaptiveSheet(width:880,height:630,minimumWidth:570)
    }
    private var runtime: some View {
        VStack(alignment:.leading,spacing:10) {
            let loaded = workspaces.filter{$0.count > 0}
            let sleeping = workspaces.filter{$0.spilledSession != nil || $0.needsLoad}
            let cache = loaded.reduce(0){$0+$1.thumbnails.limitMB}
            Text("文献 \(workspaces.count) 份    已载入 \(loaded.count)    休眠或等待读取 \(sleeping.count)    处理中 \(workspaces.filter{$0.busy || $0.saving || $0.searchTask != nil}.count)")
            Text("常驻内存 \(store.residentMemoryMB) MB    文献预算 \(store.effectiveReaderBudget) MB    缩略图缓存上限合计 \(cache) MB")
            if store.constrainedMemory { Text("内存紧张，已降低并发量和缓存上限").foregroundStyle(.orange) }
            HStack {
                Button("释放闲置缓存") { store.cleanReaderCaches() }
                Button("启动与内存设置…") { transition { store.showReadingSettings = true } }
                Button("导出诊断报告…") { export() }
            }
            Text(diagnosticMessage.isEmpty ? "仅记录耗时、页数、文件大小和资源状态。报告不含文件名、路径和原文。" : diagnosticMessage).font(.caption)
            if !warnings.isEmpty {
                ScrollView { Text(warnings.joined(separator:"\n")).foregroundStyle(.red).textSelection(.enabled) }.frame(maxHeight:78)
            }
            Divider()
            Picker("本次运行",selection:$showOpening) {
                Text("最近打开").tag(true)
                Text("最近关闭").tag(false)
            }.pickerStyle(.segmented).frame(maxWidth:260)
            if showOpening { openingList } else { closingList }
        }
    }
    private var openingList: some View {
        VStack(alignment:.leading) {
            if performance.openings.isEmpty { Text("单独打开 PDF 后，这里会显示各阶段耗时。").foregroundStyle(.secondary) }
            List(performance.openings) { row in
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text("\(row.pages) 页 · \(row.sizeMB) MB    载入 \(row.readyMS) ms").bold()
                        Spacer()
                        Text(row.reused ? "内容一致，复用检查" : "逐页检查").foregroundStyle(.secondary)
                    }
                    Text("准备及排队 \(row.prepareMS) ms    读取及指纹 \(row.fileMS) ms    继续检查 \(row.checkMS) ms")
                    Text("资料收尾 \(row.recordsMS) ms    载入文档 \(row.loadMS) ms    首次布局 " + (row.firstLayoutMS.map { "\($0) ms" } ?? "未记录"))
                    if let ms = row.previewMS { Text("预览就绪 \(ms) ms") }
                    if let d = row.details {
                        Text("书签等资料 \(d.metadataMS) ms    OCR \(d.ocrMS) ms    核对 \(d.validationMS) ms    历史 \(d.historyMS) ms    签名 \(d.signaturesMS) ms")
                    }
                }.font(.callout).monospacedDigit().padding(.vertical,3)
            }
            Text("预览就绪和首次布局均从打开请求计时。阅读资料可与文件检查并行，资料收尾只计检查后仍需等待的时间。").font(.caption)
        }
    }
    private var closingList: some View {
        VStack(alignment:.leading) {
            if performance.recent.isEmpty { Text("关闭文献后，这里会显示各阶段耗时。").foregroundStyle(.secondary) }
            List(performance.recent,id:\.stamp) { row in
                VStack(alignment:.leading) {
                    HStack {
                        Text(row.stamp,style:.time)
                        Text("\(row.pages) 页 · \(row.sizeMB) MB    关闭 \(row.totalMS) ms").bold()
                        Spacer()
                        Text(releaseText(row)).foregroundStyle(.secondary)
                    }
                    if let tab = row.tabMS {
                        Text("标签切换 \(tab) ms    从关闭请求到主线程首次空闲 " + (row.idleMS.map { "\($0) ms" } ?? "测量中"))
                            .font(.caption).monospacedDigit()
                    }
                    Text("准备及保存 \(row.saveMS) ms    进度 \(row.progressMS) ms    草稿 \(row.draftsMS) ms    清理 \(row.releaseMS) ms")
                        .font(.caption).monospacedDigit()
                }.padding(.vertical,3)
            }
        }
    }
    private var warnings:[String] {
        var items = [store.journal.error,store.library.error,store.research.error,store.readingDefaults.string(forKey:ReaderVault.errorKey)].compactMap{$0}
        for w in workspaces {
            if let error = w.error { items.append(w.displayName + " · " + error) }
            else if w.saveConflict || w.dirty { items.append(w.displayName + " · 尚未写入原件") }
        }
        return items
    }
    private func releaseText(_ sample:ReaderCloseSample) -> String {
        guard let retained = sample.retainedAfterDelay else { return "等待释放检查" }
        return retained ? "3 秒后仍被引用" : "已释放 PDF"
    }
    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "KongFolio-diagnostics.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            struct Report:Encodable {
                let version:String
                let residentMB:Int
                let loaded:Int
                let opening:[ReaderOpenSample]
                let closing:[ReaderCloseSample]
            }
            let report = Report(version:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "",residentMB:store.residentMemoryMB,loaded:workspaces.filter{$0.count>0}.count,opening:performance.openings,closing:performance.recent)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            try encoder.encode(report).write(to:url,options:.atomic)
            diagnosticMessage = "报告已导出"
        } catch { diagnosticMessage = error.localizedDescription }
    }
    private var backups: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("完整阅读资料").font(.headline)
            Text("包含书架、收藏、阅读进度、资料库、图片、草稿、文献附属记录和阅读设置。备份含私人资料，请选择可信目录。")
            HStack {
                Toggle("同时复制原书",isOn:$includeBooks)
                Button("备份到…") { if let url = choose("备份到此处") { vault.backup(store,directory:url,includeBooks:includeBooks) } }
                Button("检查资料完整性") { vault.inspect(store) }
                Button("恢复中心…") { transition { store.showRecoveryCenter = true } }
                Button("阅读组与备份…") { transition { store.showResearch = true } }.help("在阅读与史料研究中选择备份预览和恢复")
            }.disabled(vault.running)
            Divider()
            Text("每日自动备份").font(.headline)
            Text("仅在应用运行且空闲时执行，默认不含原书。可选择移动硬盘或 iCloud Drive 文件夹。每次创建新文件，旧文件由您管理。").font(.callout)
            if let path = store.readingDefaults.string(forKey:ReaderVault.directoryKey) {
                Text(path).lineLimit(2).textSelection(.enabled)
                if let date = store.readingDefaults.object(forKey:ReaderVault.dateKey) as? Date { Text("上次成功备份 " + date.formatted()) }
            } else { Text("未启用").foregroundStyle(.secondary) }
            HStack {
                Button("选择目录并启用…") { if let url = choose("启用每天备份") { vault.configure(store,directory:url) } }
                Button("停用自动备份") { vault.configure(store,directory:nil) }
            }.disabled(vault.running)
            if let error = store.readingDefaults.string(forKey:ReaderVault.errorKey) { Text(error).foregroundStyle(.red) }
            List(vault.issues.indices,id:\.self) { i in Text(vault.issues[i]).textSelection(.enabled) }
        }
    }
    private var relocation: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("选择原书现在所在的文件夹。仅列出内容指纹与失效书目相同的 PDF，确认后保留原来的书架记录和阅读位置。")
            Button("查找匹配文件…") { if let url = choose("查找原书") { vault.scan(store,folder:url) } }.disabled(vault.running)
            List(vault.candidates) { item in
                HStack {
                    VStack(alignment:.leading) {
                        Text(item.book.title).bold()
                        Text("原位置  " + item.book.path).font(.caption)
                        Text("新位置  " + item.url.path).textSelection(.enabled)
                    }
                    Spacer()
                    Button("确认关联") { vault.relink(item,store:store) }.disabled(vault.running)
                }
            }
        }
    }
    private func choose(_ prompt:String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func transition(_ action:@escaping @MainActor ()->Void) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.3) { action() }
    }
}

struct ReaderBackupWarning: View {
    @ObservedObject var store:WorkspaceStore
    @ObservedObject var vault:ReaderVault
    @State private var acknowledged = ""
    var body: some View {
        if let message = store.readingDefaults.string(forKey:ReaderVault.errorKey), !message.isEmpty, acknowledged != message {
            HStack {
                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("自动备份未完成").bold()
                Text(message).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("查看详情") { store.showReaderCenter = true }
                Button("知道了") { acknowledged = message }
            }.padding(.horizontal,12).padding(.vertical,5)
        }
    }
}
