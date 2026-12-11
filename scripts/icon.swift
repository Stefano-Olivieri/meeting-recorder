// Disegna l'icona dell'app: swift scripts/icon.swift cartella.iconset
import AppKit
let dir = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    NSColor(red: 0.11, green: 0.16, blue: 0.27, alpha: 1).setFill()
    NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18).fill()
    for (i, h) in [0.18, 0.36, 0.52, 0.30, 0.16].enumerated() {
        (i == 2 ? NSColor.systemRed : NSColor.white).setFill()
        let w = s * 0.07, x = s * (0.255 + Double(i) * 0.105)
        NSBezierPath(roundedRect: NSRect(x: x, y: s * (0.5 - h / 2), width: w, height: s * h), xRadius: w / 2, yRadius: w / 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
