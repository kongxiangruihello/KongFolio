import SwiftUI

struct QuickReadingNote: View {
    @ObservedObject var store:WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var text = ""
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            RecordMasthead(seal:"记",title:"随手记一句") { EmptyView() }
            if let workspace = store.commandWorkspace,workspace.count>0 { Text(workspace.displayName+" · "+workspace.readingCitation(trackVisual:false).source.pageDescription).font(.caption).lineLimit(2) }
            StableTextEditor(text:$text,label:"随手笔记").frame(width:360,height:150)
            HStack { Button("取消") { dismiss() };Spacer();Button("记下并继续") {
                let citations = store.commandWorkspace.flatMap{$0.count>0 ? [$0.readingCitation()] : nil} ?? []
                store.journal.add(ReadingRecord(kind:.note,note:text,citations:citations));dismiss()
            }.disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || store.journal.unreadable) }
        }.padding(16).background(ShelfInk.paper(scheme)).tint(ShelfInk.jade(scheme))
    }
}
