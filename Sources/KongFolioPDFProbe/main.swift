import Foundation
import PDFKit
import CryptoKit
import AppKit

// Written by the single hashing worker, read only after concurrentPerform joins.
private final class ProbeOutput: @unchecked Sendable { var digest = "" }

// PDFKit's first parse and optional source-image rendering run outside the reader.
struct Result:Codable { var pages:Int;var digest:String }
struct Region:Codable { var page:Int;var rects:[CGRect];var fingerprint:String? = nil }
func document(_ source:String)throws->(Data,PDFDocument) {
    let data=try Data(contentsOf:URL(fileURLWithPath:source),options:.mappedIfSafe)
    guard let doc=PDFDocument(data:data) else { throw NSError(domain:"PDFProbe",code:1) }
    if doc.isLocked { exit(67) }
    guard doc.pageCount>0 else { throw NSError(domain:"PDFProbe",code:1) }
    return (data,doc)
}
do {
    let args=CommandLine.arguments
    if args.count == 5, args[1] == "--preview" {
        guard let index = Int(args[4]), index >= 0,
              let doc = PDFDocument(url:URL(fileURLWithPath:args[2])), !doc.isLocked,
              index < doc.pageCount, let page = doc.page(at:index) else { exit(65) }
        let box = page.bounds(for:.cropBox)
        guard [box.minX,box.minY,box.width,box.height].allSatisfy({$0.isFinite}),
              box.width > 0, box.height > 0, max(box.width,box.height) < 100000 else { exit(65) }
        let image = page.thumbnail(of:NSSize(width:960,height:960),for:.cropBox)
        guard let cg = image.cgImage(forProposedRect:nil,context:nil,hints:nil),
              let jpeg = NSBitmapImageRep(cgImage:cg).representation(using:.jpeg,properties:[.compressionFactor:0.83]) else { exit(65) }
        try jpeg.write(to:URL(fileURLWithPath:args[3]),options:.atomic)
    } else if args.count==5,args[1]=="--region" {
        let (bytes,doc)=try document(args[2])
        guard let requestData=Data(base64Encoded:args[4]) else { exit(64) }
        let region=try JSONDecoder().decode(Region.self,from:requestData)
        if let expected=region.fingerprint,SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined() != expected { exit(66) }
        guard let page=doc.page(at:region.page) else { exit(65) }
        let pageBox=page.bounds(for:.cropBox)
        let union=region.rects.reduce(CGRect.null){$0.union($1)}
        let crop=union.isNull ? pageBox:union.insetBy(dx:-12,dy:-12).intersection(pageBox)
        guard !crop.isNull,crop.width>0,crop.height>0,[crop.minX,crop.minY,crop.width,crop.height].allSatisfy({$0.isFinite}) else { exit(65) }
        let scale=min(2,1000/max(crop.width,crop.height))
        let w=max(1,Int(ceil(crop.width*scale))),h=max(1,Int(ceil(crop.height*scale)))
        guard let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),let graphics=NSGraphicsContext(bitmapImageRep:bitmap) else { exit(65) }
        NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=graphics
        let c=graphics.cgContext;c.setFillColor(NSColor.white.cgColor);c.fill(CGRect(x:0,y:0,width:w,height:h));c.scaleBy(x:scale,y:scale);c.translateBy(x:-crop.minX,y:-crop.minY)
        page.draw(with:.cropBox,to:c)
        NSGraphicsContext.restoreGraphicsState()
        guard let png=bitmap.representation(using:.png,properties:[:]) else { exit(65) }
        try png.write(to:URL(fileURLWithPath:args[3]),options:.atomic)
    } else {
        guard args.count==3 else { exit(64) }
        let (data,doc)=try document(args[1])
        let count = doc.pageCount
        // Keep the full per-page parser check in this helper. Never pass a PDFPage
        // between workers. Bound secondary PDFKit memory on large image files.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let system = ProcessInfo.processInfo
        let ram = system.physicalMemory / 1_048_576
        let workers: Int
        // Bound the cost of a second PDFKit parser. The bytes are shared,
        // but each decoder has private page objects and image caches.
        if system.environment["KF_LOW_MEMORY"] == "1" || system.thermalState.rawValue >= 2 {
            workers = 1
        } else if count >= 256, data.count <= 64 * 1_048_576, cores >= 4 {
            workers = min(4,cores - 1)
        } else if count >= 128, data.count <= 160 * 1_048_576, cores >= 2 {
            workers = 2
        } else if count >= 256, cores >= 3, ram >= 6_144,
                  data.count <= min(768, Int(ram / 10)) * 1_048_576 {
            workers = 2
        } else { workers = 1 }
        let output = ProbeOutput()
        DispatchQueue.concurrentPerform(iterations:workers + 1) { part in
            if part == workers {
                output.digest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
                return
            }
            let reader: PDFDocument
            if part == 0 { reader = doc }
            else {
                guard let other = PDFDocument(data:data), !other.isLocked, other.pageCount == count else { exit(65) }
                reader = other
            }
            for i in (count * part / workers)..<(count * (part + 1) / workers) {
                autoreleasepool {
                    guard let page = reader.page(at:i) else { exit(65) }
                    let b = page.bounds(for:.mediaBox)
                    guard [b.minX,b.minY,b.width,b.height].allSatisfy({$0.isFinite}),
                          b.width>0,b.height>0,b.width<100000,b.height<100000 else { exit(65) }
                    _ = page.string
                }
            }
        }
        let result = Result(pages:count,digest:output.digest)
        try JSONEncoder().encode(result).write(to:URL(fileURLWithPath:args[2]),options:.atomic)
    }
} catch { exit(65) }
