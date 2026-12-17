import AppKit
import UniformTypeIdentifiers
import PDFKit

extension Workspace {
    func currentViewPosition() -> ViewPosition {
        captureReadingPosition()
        return ViewPosition(selection: selection, x: readingPoint.map { Double($0.x) }, y: readingPoint.map { Double($0.y) }, scale: readingScale)
    }

    /// Frees the memory of an unchanged document; the tab stays and reads the file again when it is selected.
    func unload() { beginUnload() }

    /// Reads the stored tab session first, preserving undo/redo and private reading data.
    func ensureLoaded() {
        guard needsLoad, count == 0, !busy, let url = projectURL ?? sourceURL else { return }
        if spilledSession != nil { restoreSpilledSession(); return }
        needsLoad = false
        load([url])
    }

    /// Drops what a waiting tab was going to load (closing it, or giving up on a file that cannot be read).
    func forgetSource() {
        if let spilledSession { try? FileManager.default.removeItem(at: spilledSession); self.spilledSession = nil; RecoveryWriter.shared.discard(recoveryURL) }
        projectURL = nil; sourceURL = nil; needsLoad = false; pendingView = nil; browsingReadingReference = false
        readingBatchEntryID = nil
    }

    func applyPendingView() {
        restoreBookPanel()
        if let layout = pendingReadingLayout { readingLayout = layout; pendingReadingLayout = nil }
        if let position = pendingView {
            pendingView = nil
            selection = max(0, min(position.selection, count - 1))
            selectedPages = [selection]
            readingPoint = position.point
            readingScale = position.scale
            navigationToken = UUID()
        }
        if searchResume != nil { resumePDFSearchIfNeeded() }
        if let reveal = pendingReveal {
            pendingReveal = nil
            revealWhenReady(reveal)
        }
    }

    /// How this tab is written to the session file; nil for a tab with nothing to restore.
    var sessionEntry: SessionEntry? {
        if count > 0 {
            guard canRestoreFromFile else { return SessionEntry(slot: slot, kind: .recovery, readingBatchEntryID:readingBatchEntryID) }
            if browsingReadingReference, let path = progressPath {
                let saved = ReadingProgress.load(path:path,defaults:readingDefaults)
                return fileEntry(position:saved.resumePosition(pageCount:count) ?? ViewPosition(selection:0))
            }
            return fileEntry(position: currentViewPosition())
        }
        if needsLoad, spilledSession != nil { return SessionEntry(slot: slot, kind: .recovery, readingBatchEntryID:readingBatchEntryID) }
        return (needsLoad || isImporting || error != nil) ? fileEntry(position: pendingView) : nil
    }

    private func fileEntry(position: ViewPosition?) -> SessionEntry? {
        if let url = projectURL { return SessionEntry(slot: slot, kind: .project, path: url.path, position: position, layout: pendingReadingLayout ?? readingLayout, readingBatchEntryID:readingBatchEntryID) }
        if let url = sourceURL { return SessionEntry(slot: slot, kind: .file, path: url.path, position: position, layout: pendingReadingLayout ?? readingLayout, readingBatchEntryID:readingBatchEntryID) }
        return nil
    }

    // MARK: Opening

    func open(insert: Bool = false, merge: Bool = false, imagesOnly: Bool = false) {
        if !insert,!merge,!imagesOnly,let store { store.open(); return }
        guard !DocumentOpenPanel.coordinator.revealExisting(),!busy else { return }
        let panel = DocumentOpenPanel.files(imagesOnly:imagesOnly)
        DocumentOpenPanel.coordinator.present(panel,preferred:pdfView?.window,presentation:insert || merge ? .sheet : .separate) { [weak self] _,urls in
            guard let self,!urls.isEmpty,!imagesOnly || (self.count > 0 && !self.readingLocked) else { return }
            self.openSelected(urls,insert:insert,merge:merge)
        }
    }

    /// Several files are opened side by side, one tab each. Only an explicit merge (or inserting pages into the
    /// current document) asks for an order and combines them.
    func openSelected(_ urls: [URL], insert: Bool, merge: Bool = false) {
        if !insert, !merge, let store {
            store.openEach(urls)
            return
        }
        if urls.count > 1 {
            pendingImports = urls
            importAsInsert = insert
            showImportOrder = true
        } else {
            load(urls, insert: insert)
        }
    }

    /// Opens dropped files through the same tab workflow as the file chooser.
    func openDropped(_ urls: [URL]) {
        let files = urls.filter {
            $0.isFileURL && (["pdf", "kongfolio"].contains($0.pathExtension.lowercased()) ||
                TextImport.handles($0) || ImageImport.handles($0) || ReadingShortcut.handles($0))
        }
        guard !files.isEmpty else {
            error = "支持拖入 PDF、图片、Markdown、HTML、TXT、阅读快捷方式或 KongFolio 项目。"
            return
        }
        openSelected(files, insert: false)
    }

    func finishImport() {
        let urls = pendingImports
        showImportOrder = false
        load(urls, insert: importAsInsert)
        pendingImports = []
    }

}
