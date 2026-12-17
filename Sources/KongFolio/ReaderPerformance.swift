import Foundation
import PDFKit
import CoreFoundation

struct ReaderCloseSample: Codable {
    var pages: Int
    var sizeMB: Int
    var saveMS = 0
    var progressMS = 0
    var draftsMS = 0
    var releaseMS = 0
    var totalMS = 0
    var tabMS: Int?
    var idleMS: Int?
    var retainedAfterDelay: Bool?
    var stamp = Date()
    static func now() -> Double { ProcessInfo.processInfo.systemUptime }
    static func ms(_ since: Double) -> Int { Int(max(0,now()-since)*1000) }
}
@MainActor final class ReaderPerformance: ObservableObject {
    @Published private(set) var recent = [ReaderCloseSample]()
    @Published private(set) var openings = [ReaderOpenSample]()
    func recordOpen(_ sample: ReaderOpenSample) {
        openings.insert(sample,at:0)
        if openings.count > 30 { openings.removeLast() }
    }
    func finishLayout(id: UUID, elapsed: Int) {
        guard let i = openings.firstIndex(where:{ $0.id == id }), openings[i].firstLayoutMS == nil else { return }
        openings[i].firstLayoutMS = elapsed
    }
    func record(_ sample: ReaderCloseSample, document: PDFDocument) {
        recent.insert(sample,at:0)
        if recent.count > 30 { recent.removeLast() }
        Task { [weak self,weak document] in
            try? await Task.sleep(nanoseconds:3_000_000_000)
            guard let self, let index = self.recent.firstIndex(where:{$0.stamp == sample.stamp}) else { return }
            self.recent[index].retainedAfterDelay = document != nil
        }
    }
    // Measure after the store has removed the tab and activated its successor.
    // The next run-loop idle boundary includes pending UI work, not display scan-out.
    func didCloseTab(stamp: Date, start: Double) {
        guard let index = recent.firstIndex(where: { $0.stamp == stamp }) else { return }
        let elapsed = ReaderCloseSample.ms(start)
        recent[index].tabMS = max(0,elapsed - recent[index].totalMS)
        recent[index].totalMS = elapsed
        guard let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue,
            false, Int.max, { [weak self] _, _ in
                let idle = ReaderCloseSample.ms(start)
                Task { @MainActor [weak self] in
                    guard let self, let i = self.recent.firstIndex(where: { $0.stamp == stamp }) else { return }
                    self.recent[i].idleMS = idle
                }
            }) else { return }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
    static func budget(user: Int, physical: UInt64, pressure: Bool) -> Int {
        let cap = max(128, Int(physical / 1_048_576) / 6)
        let normal = min(max(64,user),cap)
        return pressure ? max(64,normal / 2) : normal
    }
}
extension WorkspaceStore {
    var effectiveReaderBudget: Int {
        ReaderPerformance.budget(user:memoryBudgetMB,physical:ProcessInfo.processInfo.physicalMemory,pressure:constrainedMemory)
    }
    func cleanReaderCaches() {
        for w in tabs.compactMap(\.workspace) { w.releaseDisplayCaches() }
        ReadingDocumentStore.evictOCR()
        PDFCheckCache.shared.clear()
        releaseIdleTabs(now:Date().addingTimeInterval(3600))
        Task { await LibraryCoverLoader.shared.constrain(true); await LibraryCoverLoader.shared.constrain(constrainedMemory) }
    }
}
extension Workspace {
    func startCloseSample() {
        guard closeClock == nil else { return }
        closeClock = ReaderCloseSample.now()
        closeSample = ReaderCloseSample(pages:count,sizeMB:(cachedPDF?.count ?? incrementalBase?.count ?? 0)/1_048_576)
    }
    func finishCloseSample(_ old: PDFDocument) {
        guard let clock = closeClock else { return }
        closeSample.totalMS = ReaderCloseSample.ms(clock)
        closeClock = nil
        store?.readerPerformance.record(closeSample,document:old)
    }
    func stopReaderWork() {
        thumbnailWarmup?.cancel(); thumbnailWarmup = nil; pageRenderer = nil
        readingAnnotationTask?.cancel(); readingAnnotationTask = nil
        searchTask?.cancel(); searchTask = nil; searchGeneration = UUID()
        estimateTask?.cancel(); estimateTask = nil
        progressTask?.cancel(); progressTask = nil
        readingSaveTask?.cancel(); readingSaveTask = nil
        readingBookmarkTask?.cancel(); readingBookmarkTask = nil
        rulerTask?.cancel(); rulerTask = nil
    }
}
