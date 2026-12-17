import SwiftUI
import PDFKit
import UniformTypeIdentifiers

extension Workspace {
    // MARK: Export entry points

    func saveURL(type: UTType, suffix: String, name: String? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = (name ?? title) + "." + suffix
        return panel.runModal() == .OK ? panel.url : nil
    }

    func checkDraftsForExport() -> Bool {
        // Whatever is exported, hidden annotation types come back first: a layer is only a view setting.
        showAllLayers()
        return true
    }

    func exportPDF(currentOnly: Bool = false) { openExport(format: .pdf, scope: currentOnly ? .selected : .all) }

    func exportText(markdown: Bool) {
        guard checkDraftsForExport() else { return }
        let text = (0..<count).map { index in
            // Vertical pages read from their recognition record (right-to-left columns); others from the text layer.
            let body = ReplacementRules.apply(applyReplacements ? ReplacementRules.parse(replacementText) : [],
                to: OrderedText.verticalColumns(meta(index).ocrRegions ?? []).map { $0.map { ReadingServices.repairIdeographs($0) }.joined() }
                    ?? ReadingServices.repairIdeographs(document.page(at: index)?.string ?? ""))
            return (markdown ? "## 第 \(index + 1) 页\n\n" : "") + body
        }.joined(separator: "\n\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { error = "未发现文本，请先运行 OCR。"; return }
        guard let url = saveURL(type: markdown ? (UTType(filenameExtension: "md") ?? .plainText) : .plainText, suffix: markdown ? "md" : "txt") else { return }
        report { try text.write(to: url, atomically: true, encoding: .utf8); status = "已导出文本" }
    }

    // MARK: Annotations

    func find() { startSearch() }

    /// Marks the selected text with the chosen style and color, attaching the note text.
    func highlight() {
        guard pdfView?.currentSelection != nil else { error = "请先在 PDF 中选中文字。扫描页需先 OCR。"; return }
        mark(style: markupStyle, color: markupColor, note: note)
    }

    /// Marks the current selection (floating toolbar, menu, shortcuts) and clears the selection.
    /// With `annotate`, the new mark is selected so its note can be typed in the inspector.
    @discardableResult
    func mark(style: MarkupStyle, color: MarkupColor, note text: String = "", annotate: Bool = false) -> [PDFAnnotation] {
        guard !readingLocked else { status = "请先切换到编辑模式";return [] }
        guard let selected = pdfView?.currentSelection, !(selected.string ?? "").isEmpty else { error = "请先在 PDF 中选中文字。扫描页需先 OCR。"; return [] }
        let added = addMarkup(selected, style: style, color: color, note: text)
        recordAnnotationsAdded(added)
        pdfView?.clearSelection()
        if annotate, let first = added.first {
            selectAnnotation(first)
            status = "已标记，可在右侧输入批注"
        }
        return added
    }

    func addMarkup(_ selected: PDFSelection, style: MarkupStyle, color: MarkupColor, note text: String) -> [PDFAnnotation] {
        var added: [PDFAnnotation] = []
        for line in selected.selectionsByLine() {
            for page in line.pages {
                guard page.document === document else { continue }
                let annotation = PDFAnnotation(bounds: line.bounds(for: page), forType: style.subtype, withProperties: nil)
                annotation.color = style == .highlight ? color.nsColor.withAlphaComponent(0.4) : color.nsColor
                annotation.contents = text
                annotation.setValue(line.string ?? "", forAnnotationKey: ReadingServices.quoteKey)
                page.addAnnotation(annotation)
                added.append(annotation)
            }
        }
        return added
    }

    func compare() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        report { comparison = try DocumentServices.load(url) }
    }

    func quick(_ item: QuickTool) {
        guard !readingLocked else { status = "请先切换到编辑模式";return }
        showTools = false
        switch item {
        case .merge: open(insert: count > 0)
        case .compress: compress()
        case .ocr: ocr()
        case .ocrCorrection: DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.showOCRBatchCorrection = true }
        case .sign: beginHandwrittenSignature()
        case .compare: compare()
        }
    }
}
