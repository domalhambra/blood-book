// Makes BloodBook.icns from icon.svg. Run it after changing the drawing: swift assets/make-icon.swift
import AppKit

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let drawing = NSImage(contentsOf: here.appendingPathComponent("icon.svg"))!
let set = FileManager.default.temporaryDirectory.appendingPathComponent("BloodBook.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = points * scale
        let bits = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bits)
        NSGraphicsContext.current!.imageInterpolation = .high
        drawing.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try bits.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", here.appendingPathComponent("BloodBook.icns").path]
try tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
