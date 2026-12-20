import SwiftUI

struct RecordMasthead<Actions: View>: View {
    let seal: String
    let title: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 7) {
            Text(seal).font(ShelfInk.book).foregroundStyle(.white)
                .frame(width: 24, height: 26)
                .background(ShelfInk.seal, in: RoundedRectangle(cornerRadius: 3))
                .overlay { RoundedRectangle(cornerRadius: 2).inset(by: 1.5).stroke(.white.opacity(0.78)) }
                .accessibilityHidden(true)
            Text(title).font(.custom("STSongti-SC-Bold",size:17)).fixedSize()
                .accessibilityAddTraits(.isHeader)
            ShelfLandscape().frame(minWidth:0,maxWidth:.infinity,maxHeight:36)
                .clipped().accessibilityHidden(true)
            actions().controlSize(.small).layoutPriority(1)
        }.frame(height:36)
    }
}

struct RecordHeading: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        HStack(spacing:8) {
            Text(title).font(ShelfInk.book).accessibilityAddTraits(.isHeader)
            Rectangle().fill(Color.accentColor.opacity(0.22)).frame(height:1)
        }.foregroundStyle(Color.accentColor)
    }
}

struct RecordQuote: View {
    let text: String
    init(_ text:String) { self.text = text }
    var body: some View {
        Text(text).textSelection(.enabled)
            .font(.custom("STSongti-SC-Regular",size:17)).lineSpacing(5)
            .fixedSize(horizontal:false,vertical:true)
            .frame(maxWidth:.infinity,alignment:.leading).padding(12)
            .background(Color.accentColor.opacity(0.065),in:RoundedRectangle(cornerRadius:5))
            .overlay(alignment:.leading) {
                Capsule().fill(Color.accentColor.opacity(0.7)).frame(width:2).padding(.vertical,6)
                    .allowsHitTesting(false)
            }
    }
}

struct QuoteActions: View {
    @Binding var editing: Bool
    @Binding var comparing: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            RecordHeading("摘录原文")
            PanelRow(spacing:6) {
                Button("原文与校订对照…") { comparing = true }
                Button(editing ? "完成文字校正" : "校正摘录文字") { editing.toggle() }
            }.controlSize(.small)
        }
    }
}
