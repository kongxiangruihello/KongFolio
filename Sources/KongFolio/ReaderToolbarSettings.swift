import SwiftUI

struct ReaderToolbarSettings: View {
    @Binding var profile:ReaderToolbarProfile
    var width:Double=800
    var context:ReaderToolbarContext = .pdf
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                FolioTitle("具","工具栏排列与显示")
                Spacer()
                Button("恢复默认") { profile = ReaderToolbarProfile(); profile.save() }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("勾选的工具才显示在工具栏。可直接在工具栏拖动图标，也可用这里的上移／下移调整顺序。窄窗口优先保留已勾选的 OCR、页面缩略图和搜索，其余入口见“更多”。").font(.caption)
            Text("当前窗口显示 \(profile.visible(width:width,context:context).count) 项，另有 \(profile.hidden(width:width,context:context).filter { context.supports($0) }.count) 项收在“更多”中").font(.caption).foregroundStyle(.secondary)
            PanelRow(spacing:8) {
                ForEach(profile.visible(width:width,context:context)) { action in
                    action.label(action.title).font(.caption).fixedSize().frame(height:25)
                }
            }.padding(8).environment(\.toolbarIconTone,Brand.accent).background(Brand.accent.opacity(0.06),in:RoundedRectangle(cornerRadius:6)).accessibilityLabel("当前工具栏排列预览")
            List { ForEach(profile.actions.filter { context.supports($0) }) { action in HStack {
                Toggle(isOn:Binding(get:{profile.pins(in: context).contains(action)},set:{profile.pin(action, enabled: $0, context: context);profile.save()})) { action.label(action.title) }
                Spacer();Button("上移") { profile.move(action,by:-1);profile.save() }.disabled(profile.actions.first == action).accessibilityLabel("上移"+action.title)
                Button("下移") { profile.move(action,by:1);profile.save() }.disabled(profile.actions.last == action).accessibilityLabel("下移"+action.title)
            } } }.environment(\.toolbarIconTone,Brand.accent)
        }.padding(20).adaptiveSheet(width:650,height:600,minimumWidth:400)
    }
}
