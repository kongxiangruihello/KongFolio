import AppKit
import UniformTypeIdentifiers

// Keep the legacy text editors available to existing tabs and files.
extension WorkspaceStore {
    // MARK: Notes

    @discardableResult func newNote(format: TextDocumentFormat = .markdown) -> MarkdownNote {
        let note = MarkdownNote(storage: storage, format: format)
        note.focusNewEditor = true
        note.showPreview = false
        attachTextTab(note)
        return note
    }

    func openNote(_ url: URL) {
        if let existing = tabs.compactMap(\.note).first(where: { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }) {
            select(existing.id)
            return
        }
        do {
            let note = try MarkdownNote.open(url, storage: storage)
            attachTextTab(note)
        } catch {
            present(error)
        }
    }

    func editMarkdownFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = TextImport.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(openNote)
    }
}
