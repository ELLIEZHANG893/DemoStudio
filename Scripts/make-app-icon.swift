import AppKit
import Foundation

let srcPath = CommandLine.arguments[1]
let outDir = CommandLine.arguments[2]
guard let src = NSImage(contentsOfFile: srcPath) else {
    fputs("failed to load \(srcPath)\n", stderr)
    exit(1)
}

// iconutil requires exact pixel sizes; names use "at" then we rename to @2x.
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16at2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32at2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128at2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256at2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512at2x.png", 1024),
]

try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

for (name, px) in sizes {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fputs("failed bitmap \(name)\n", stderr)
        exit(1)
    }
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: px, height: px).fill()
    src.draw(
        in: NSRect(x: 0, y: 0, width: px, height: px),
        from: .zero,
        operation: .sourceOver,
        fraction: 1,
        respectFlipped: false,
        hints: [.interpolation: NSImageInterpolation.high]
    )
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("failed to encode \(name)\n", stderr)
        exit(1)
    }
    try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    print("\(name) \(px)")
}
