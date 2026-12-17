import AppKit
import PDFKit

extension Workspace {
    /// OCR source pages and reading metadata need a private recovery copy even when the PDF itself is saved.
    // Metadata read from the PDF is recoverable from that file; only reader edits need a private copy.
    var hasPrivateReadingData: Bool {
        !bookmarks.isEmpty || !signatureLayers.isEmpty || !tableDrafts.isEmpty || wordDraftArchive != nil ||
        pageMeta.contains { $0.readingID053 != nil || $0.ocrOriginal != nil || $0.ocrRegions != nil } ||
        bibliography != ReadingServices.bibliography(from: document)
    }
    func scheduleDirectSave() {
        directSaveTask?.cancel()
        guard !AppEnvironment.isTestRun, !saveConflict, dirty, projectURL != nil || sourceURL?.pathExtension.lowercased() == "pdf" else { return }
        directSaveTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(1.2, self?.recoveryDelay ?? 1.2) * 1_000_000_000)) } catch { return }
            guard let self, !Task.isCancelled, self.dirty else { return }
            if self.busy || self.drawingInProgress || self.placingSignature != nil { self.scheduleDirectSave(); return }
            _ = await self.saveInBackground()
        }
    }
    /// Existing documents save without confirmation. A new document asks for a destination only once.
    @discardableResult func saveDirectly(askForDestination: Bool = true) -> Bool {
        if askForDestination,!commitPendingSignatureForSave() { return false }
        guard !busy, !saving, count > 0, placingSignature == nil else { return false }
        directSaveTask?.cancel()
        if projectURL != nil { return saveProject(background: false, automatic: !askForDestination) }
        let target: URL
        if let sourceURL, sourceURL.pathExtension.lowercased() == "pdf" { target = sourceURL }
        else {
            guard askForDestination, let chosen = saveURL(type: .pdf, suffix: "pdf") else { return false }
            target = chosen
        }
        do {
            if canSaveCompanionOnly, target == sourceURL, let expected = fileBaseline {
                let request = DocumentSavePipeline.Request(archive: makeArchive(pdf: cachedPDF ?? Data()),
                    target: target, expected: expected, storage: storage, recovery: recoveryURL,
                    automatic: !askForDestination, restoringHistory: false, companionOnly: true,
                    recordExplicitHistory: true)
                let result = try DocumentSavePipeline.write(request)
                dirty = false
                saveConflict = false
                error = nil
                lastVerifiedDocumentSave = Date()
                closePrepared = true
                discardSavedRecovery()
                status = result.historyError.map { "阅读资料已保存，历史记录失败：" + $0.localizedDescription } ?? "阅读资料已保存"
                return true
            }
            // Protect the unsaved state before attempting the original-file write.
            guard flushRecovery() else { return false }
            let expected = try baseline(for: target)
            try expected.verify(target)
            if !restoringHistory { try DocumentHistory.protectExisting(target, storage: storage) }
            let saved = try expected.writing(target) { try writePDFCopy(to: $0) }
            fileBaseline = saved
            var companion = try snapshot(); companion.dirty = false; companion.fileBaseline = saved
            try ReadingDocumentStore.write(companion, source: target, storage: storage)
            try SignaturePersistence.write(signatureEditArchives, pdf: target, storage: storage)
            sourceURL = target; dirty = false; pdfNeedsWrite = false
            fileBaseline = saved; saveConflict = false; error = nil; lastVerifiedDocumentSave = Date();scheduleReadingAnnotationImport()
            try persistWordDraft(); try persistTableDrafts()
            remember([target]); scheduleRecovery()
            status = "已保存：\(target.lastPathComponent)"
            do {
                var archive = try snapshot(); archive.dirty = false
                try DocumentHistory.record(archive, source: target, storage: storage, label: askForDestination ? "保存 PDF" : "自动保存 PDF", automatic: !askForDestination)
            } catch { status += "；版本记录失败：\(error.localizedDescription)" }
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
