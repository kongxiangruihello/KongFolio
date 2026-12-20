import SwiftUI

/// Editing keeps its own space; a narrow panel navigates instead of stacking
/// a short list on top of an even shorter native text view.
struct ReadingBrowserLayout<Browser:View,Editor:View>:View {
    let hasEditor:Bool
    var compact = false
    @Environment(\.isReadingDesk) private var desk
    var backTitle = "返回记录列表"
    var onBack:()->Void
    @ViewBuilder var browser:()->Browser
    @ViewBuilder var editor:()->Editor
    var body:some View {
        GeometryReader { proxy in
            if proxy.size.width >= 820 && !compact {
                HSplitView {
                    browserArea.frame(minWidth:desk ? 300 : 260,idealWidth:desk ? 342 : 300,
                                      maxWidth:desk ? 410 : 370,maxHeight:.infinity,alignment:.topLeading)
                    editorArea.frame(minWidth:400,maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                }
            } else if hasEditor {
                VStack(alignment:.leading,spacing:10) {
                    Button(action:onBack) { Label(backTitle,appIcon:"chevron.left") }.buttonStyle(.borderless)
                    editorArea
                }
            } else { browserArea }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private var browserArea: some View {
        browser()
            .padding(desk && !compact ? 10 : 0)
            .background(desk && !compact ? Color.accentColor.opacity(0.042) : Color.clear,
                        in:RoundedRectangle(cornerRadius:8))
    }

    @ViewBuilder private var editorArea:some View {
        if hasEditor { VStack(alignment:.leading,spacing:8) { editor() }.padding(.leading,compact ? 0 : 8) }
        else if desk { DeskPlaceholder() }
        else {
            AppEmptyState("选择一条记录开始编辑",appIcon:"square.and.pencil",description:Text("在左侧查找摘录、标注、评论和笔记，或点“新增”开始记录。"))
                .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
}
