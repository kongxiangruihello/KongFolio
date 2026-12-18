import AppKit
import PDFKit

extension Workspace {
    /// OCR source pages and reading metadata need a private recovery copy even when the PDF itself is saved.
    // Metadata read from the PDF is recoverable from that file; only reader edits need a private copy.
    var hasPrivateReadingData: Bool {
        !bookmarks.isEmpty || !signatureLayers.isEmpty || !tableDrafts.isEmpty || wordDraftArchive != nil ||
        pageMeta.contains { $0.readingID053 != nil || $0.hasOriginal || $0.ocrRegions != nil } ||
        bibliography != ReadingServices.bibliography(from: document)
    }
    // Start the ordinary verified companion write while the reader is still open.
    // Never accept an earlier digest in lieu of checking the file at write time.
    var earlyCompanionSave: Bool {
        canSaveCompanionOnly && (count >= 400 || (cachedPDF?.count ?? 0) >= 16 * 1_048_576)
    }
    func scheduleDirectSave() {
        guard !AppEnvironment.isTestRun else { directSaveTask?.cancel(); return }
        enqueueDirectSave()
    }
    func enqueueDirectSave() {
        directSaveTask?.cancel()
        guard !saveConflict, dirty, projectURL != nil || sourceURL?.pathExtension.lowercased() == "pdf" else { return }
        let early = earlyCompanionSave && !busy && !drawingInProgress && placingSignature == nil
        // Start a large companion write early, coalescing edits within one frame.
        let delay = early ? 0.025 : max(1.2, recoveryDelay)
        directSaveTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard let self, !Task.isCancelled, self.dirty else { return }
            if self.busy || self.drawingInProgress || self.placingSignature != nil || (early && !self.canSaveCompanionOnly) {
                self.scheduleDirectSave()
                return
            }
            _ = await self.saveInBackground()
        }
    }
    /// Existing documents save without confirmation. A new document asks for a destination only once.
    @discardableResult func saveDirectly(askForDestination: Bool = true) -> Bool {
        if askForDestination,!commitPendingSignatureForSave() { return false }
        guard !busy, !saving, !captureInProgress, count > 0, placingSignature == nil else { return false }
        directSaveTask?.cancel()
        if projectURL != nil { return saveProject(background: false, automatic: !askForDestination) }
        let target: URL
        if let sourceURL, sourceURL.pathExtension.lowercased() == "pdf" { target = sourceURL }
        else {
            guard askForDestination, let chosen = saveURL(type: .pdf, suffix: "pdf") else { return false }
            target = chosen
        }
        do {
            let metadataOnly = canSaveCompanionOnly && target == sourceURL
            let expected = try baseline(for: target)
            let archive = try snapshot()
            cancelScheduledRecovery()
            let request = DocumentSavePipeline.Request(archive: archive, target: target,
                expected: expected, storage: storage, recovery: recoveryURL, automatic: !askForDestination,
                restoringHistory: restoringHistory, recoveryGeneration: recoverySequence,
                companionOnly: metadataOnly, recordExplicitHistory: true)
            let result = try DocumentSavePipeline.write(request)
            fileBaseline = result.baseline
            if let failure = result.companionError {
                dirty = true
                error = "PDF 已保存，阅读资料仍在恢复副本中：" + failure.localizedDescription
                return false
            }
            sourceURL = target
            dirty = false
            pdfNeedsWrite = false
            saveConflict = false
            error = nil
            lastVerifiedDocumentSave = Date()
            if !metadataOnly { scheduleReadingAnnotationImport() }
            try persistWordDraft()
            try persistTableDrafts()
            remember([target])
            if metadataOnly {
                closePrepared = true
                discardSavedRecovery()
            } else { scheduleRecovery() }
            status = result.historyError.map { "文件已保存，版本记录失败：" + $0.localizedDescription } ?? "已保存：" + target.lastPathComponent
            return true
        } catch {
            handleSaveError(error)
            return false
        }
    }
}

@MainActor enum DocumentPrinting {
    static func printDocument(_ document: PDFDocument) {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        guard let operation = document.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else { return }
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.run()
    }
}

extension WorkspaceStore {
    func printActive() {
        if let workspace = commandWorkspace, !workspace.busy, workspace.count > 0 {
            workspace.showAllLayers()
            DocumentPrinting.printDocument(workspace.document)
        } else if let note = activeNote {
            do { DocumentPrinting.printDocument(try note.renderDocument()) }
            catch { note.error = error.localizedDescription }
        }
    }
}
