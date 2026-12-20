import SwiftUI

enum ShelfInk {
    static let title = Font.custom("STSongti-SC-Bold", size: 21)
    static let book = Font.custom("STSongti-SC-Bold", size: 15)
    static let seal = Color(red: 0.68, green: 0.22, blue: 0.16)
    static func jade(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.55, green: 0.82, blue: 0.76) : Color(red: 0.09, green: 0.33, blue: 0.30)
    }
    static func paper(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.12, green: 0.14, blue: 0.14) : Color(red: 0.983, green: 0.977, blue: 0.953)
    }
}

struct ShelfLandscape: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let ink = ShelfInk.jade(scheme)
            context.fill(Path(ellipseIn: CGRect(x: w * 0.64, y: h * 0.16, width: 19, height: 19)),
                         with: .color(ShelfInk.seal.opacity(0.72)))
            for layer in 0..<3 {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: h))
                for i in 0...240 {
                    let t = Double(i) / 240
                    let phase = Double(layer) * 2.3
                    let peak = 0.45 + 0.18 * sin(t * 14 + phase) + 0.10 * sin(t * 32 - phase)
                    let brush = 0.033 * sin(t * 91 + phase) + 0.014 * cos(t * 211)
                    let height = (peak + brush) * min(1, t * 2) * (1 - Double(layer) * 0.26)
                    ridge.addLine(to: CGPoint(x: w * t, y: h * (1 - height)))
                }
                ridge.addLine(to: CGPoint(x: w, y: h))
                ridge.closeSubpath()
                let wash = ink.opacity(0.13 + Double(layer) * 0.09)
                context.fill(ridge, with: .linearGradient(Gradient(colors: [wash, ink.opacity(0.025)]),
                    startPoint: CGPoint(x: 0, y: h * 0.35), endPoint: CGPoint(x: 0, y: h)))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct ShelfSearch: View {
    let prompt: String
    @Binding var query: String
    @Environment(\.colorScheme) private var scheme
    @FocusState private var active: Bool
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $query).textFieldStyle(.plain).focused($active)
            if !query.isEmpty {
                Button { query = ""; active = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
        }.padding(.horizontal, 10).frame(height: 32)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(active ? ShelfInk.jade(scheme) : Color.primary.opacity(0.10)) }
    }
}
