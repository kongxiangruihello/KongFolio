import AppKit

/// Keep only successful helper results for this process. Hash the bytes going to
/// PDFKit on every open, including files with unchanged names, sizes and dates.
final class PDFCheckCache: @unchecked Sendable {
    static let shared = PDFCheckCache()
    private let verified = NSCache<NSString, NSNumber>()
    // Size only decides when to launch the helper. It can never authorize a hit.
    private let sizes = NSCache<NSNumber, NSNumber>()
    init() { verified.countLimit = 64; sizes.countLimit = 64 }
    func clear() { verified.removeAllObjects(); sizes.removeAllObjects() }
    func mayReuse(size: Int) -> Bool { sizes.object(forKey:NSNumber(value:size)) != nil }

    struct Checked {
        let bytes: Data
        let baseline: FileBaseline
        let pages: Int
        let reused: Bool
        let fileMS: Int
        let checkMS: Int
    }
    func read(_ url: URL, inspect: ((URL) throws -> PDFImportProbe053.Result)? = nil) throws -> Checked {
        try Task.checkCancellation()
        let start = ReaderCloseSample.now()
        let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        var captured: FileBaseline?
        var fileMS = 0
        let hash = {
            captured = try FileBaseline.capture(url,data:bytes)
            fileMS = ReaderCloseSample.ms(start)
            try Task.checkCancellation()
        }
        let value: PDFImportProbe053.Result
        if inspect == nil, bytes.count >= 8 * 1_048_576, !mayReuse(size:bytes.count) {
            // Run the independent SHA-256 checks concurrently on a likely miss.
            value = try PDFImportProbe053.inspect(url,duringInspection:hash)
        } else {
            try hash()
            if let baseline = captured, let digest = baseline.digest,
               let pages = verified.object(forKey:digest as NSString) {
                return Checked(bytes:bytes,baseline:baseline,pages:pages.intValue,reused:true,fileMS:fileMS,checkMS:0)
            }
            if let inspect { value = try inspect(url) }
            else { value = try PDFImportProbe053.inspect(url) }
        }
        guard let baseline = captured, let digest = baseline.digest else { throw FolioError(message:"无法核对 PDF 内容") }
        try Task.checkCancellation()
        guard value.digest == digest, value.pages > 0 else {
            throw FolioError(message:"PDF 在检查期间发生变化，请重新打开")
        }
        sizes.setObject(1,forKey:NSNumber(value:bytes.count))
        verified.setObject(NSNumber(value:value.pages),forKey:digest as NSString)
        return Checked(bytes:bytes,baseline:baseline,pages:value.pages,reused:false,fileMS:fileMS,checkMS:max(0,ReaderCloseSample.ms(start)-fileMS))
    }
}

struct OpeningPreview {
    let page: Int
    let image: NSImage
    let elapsedMS: Int
}

struct ReaderOpenSample: Codable, Identifiable {
    var id = UUID()
    var pages: Int
    var sizeMB: Int
    var reused: Bool
    var prepareMS: Int
    var fileMS: Int
    var checkMS: Int
    var recordsMS: Int
    var loadMS = 0
    var readyMS = 0
    var firstLayoutMS: Int?
    var previewMS: Int?
    var details: ReadingLoadDetails?
}

extension Workspace {
    // The first attached PDFView layout measures UI readiness, not screen scan-out.
    func recordFirstReaderLayout(_ view: DrawingPDFView) {
        guard let pending = pendingOpenLayout, view.document === document,
              view.window != nil, view.bounds.width > 0, view.bounds.height > 0,
              view.currentPage != nil else { return }
        pendingOpenLayout = nil
        let ms = ReaderCloseSample.ms(pending.start)
        DispatchQueue.main.async { [weak performance = store?.readerPerformance] in
            performance?.finishLayout(id:pending.id,elapsed:ms)
        }
    }
}
