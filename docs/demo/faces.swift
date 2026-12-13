// Re-export the three HUD tiles from the same PDFs bundled with Typeee.
// Run from the repository root with swift docs/demo/faces.swift.
import AppKit

for name in ["FaceFixing", "FaceFixed", "FaceNeutral"] {
    let image = NSImage(byReferencingFile: "Resources/\(name).pdf")!
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: 256, height: 256))
    NSGraphicsContext.restoreGraphicsState()
    let png = bitmap.representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: "docs/demo/assets/\(name).png"))
}
