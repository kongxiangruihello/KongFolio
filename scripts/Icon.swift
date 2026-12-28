import AppKit
import ImageIO

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Assets/KongFolioIcon.png")
let data = try Data(contentsOf: url)
guard let master = NSBitmapImageRep(data: data), master.hasAlpha,
      master.pixelsWide == 1024, master.pixelsHigh == 1024,
      let corner = master.colorAt(x: 0, y: 0), corner.alphaComponent < 0.05,
      let source = CGImageSourceCreateWithData(data as CFData, nil) else {
    fatalError("Expected a 1024px KongFolio icon with transparent corners")
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        let output = folder.appendingPathComponent(name)
        if pixels == 1024 {
            try data.write(to: output)
            continue
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width == pixels, image.height == pixels,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            fatalError("Failed to generate \(name)")
        }
        try png.write(to: output)
    }
}
