import AppKit

@MainActor
func typeeeImage(_ name: String) -> NSImage {
    let artwork = asset(named: name)
    guard name.hasPrefix("MenuBarIcon") else { return artwork }

    return NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
        // Use a thin outline in place of the HUD's shadow at menu bar size.
        let tile = faceTile(in: rect.insetBy(dx: 0.25, dy: 0.25))
        NSColor.white.setFill()
        tile.fill()
        NSColor.black.withAlphaComponent(0.3).setStroke()
        tile.lineWidth = 0.5
        tile.stroke()
        artwork.draw(in: rect.insetBy(dx: 2.5, dy: 2.5))
        return true
    }
}

private func faceTile(in rect: NSRect) -> NSBezierPath {
    let radius = rect.width / 4
    return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

@MainActor
private func asset(named name: String) -> NSImage {
    if let url = Bundle.main.url(forResource: name, withExtension: "pdf"), let image = NSImage(contentsOf: url) {
        return image
    }
    #if DEBUG
    // SwiftPM tests and unbundled debug executables run without the app's Resources directory.
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    if let image = NSImage(contentsOf: source.appending(path: "Resources/\(name).pdf")) { return image }
    #endif
    return NSImage(systemSymbolName: "text.cursor", accessibilityDescription: "Typeee") ?? NSImage()
}

func easeOut(_ fraction: Double) -> Double {
    let remainder = 1 - min(1, max(0, fraction))
    return 1 - remainder * remainder * remainder * remainder
}

/// The eyes and label use the same 1.4 s clock. Only the drawn features move.
/// Everything is drawn on a 44-point grid and scales with the view, so Setup can show it larger.
final class HUDFace: NSView {
    var name = "" {
        didSet {
            artwork = typeeeImage(name)
            phase = nil
            settle = 1
        }
    }
    var phase: Double? { didSet { needsDisplay = true } }
    var settle = 1.0 { didSet { needsDisplay = true } }
    private var artwork: NSImage?
    private var opening: Task<Void, Never>?
    private let tile = NSRect(x: 0, y: 0, width: 32, height: 32)
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    /// Close the eyes, then open the next face. The HUD runs the same change on its own clock.
    func open(_ next: String) {
        name = next
        settle = 0
        opening?.cancel()
        let start = CACurrentMediaTime()
        opening = Task { [weak self] in
            while !Task.isCancelled, let self, self.settle < 1 {
                self.settle = min((CACurrentMediaTime() - start) / 0.25, 1)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let artwork else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        // The artwork occupies the inner 32 points. Paint the shadows into the surrounding six.
        let scale = bounds.width / 44
        let offset = NSAffineTransform()
        offset.scale(by: scale)
        offset.translateX(by: 6, yBy: 6)
        offset.concat()
        for (dy, blur, alpha) in [(1.0, 3.0, 0.1), (0.5, 1.0, 0.22)] {
            let shadow = NSShadow()
            // Shadows ignore the transform, and on screen a negative height falls downwards.
            // View snapshots draw it the other way up.
            shadow.shadowOffset = NSSize(width: 0, height: -dy * scale)
            shadow.shadowBlurRadius = blur * scale
            shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            NSColor.white.setFill()
            faceTile(in: tile).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        artwork.draw(in: tile)
        if let p = phase {
            let first = easeOut((p - 0.08) / 0.09)
            let second = easeOut((p - 0.28) / 0.09)
            let third = easeOut((p - 0.48) / 0.09)
            let reset = (1 - cos(.pi * min(1, max(0, (p - 0.74) / 0.16)))) / 2
            let head = (-22 + 16 * first + 16 * second + 16 * third - 48 * reset) * 32 / 912
            let eyes = (-50 + 36 * first + 38 * second + 38 * third - 112 * reset) * 32 / 912
            clearFeatures()
            if (0.77..<0.86).contains(p) {
                blink(offset: head + eyes)
            } else {
                // Keep the cursor out of the moving crop as the eyes glance left.
                let offset = head + eyes
                drawPart(artwork, in: NSRect(x: 4, y: 6, width: 20 + min(0, offset), height: 10), dx: offset)
            }
            let pulse = zip([0.15, 0.35, 0.55], [0.45, 0.25, 0.55]).reduce(1.0) { scale, beat in
                let t = (p - beat.0) / (p < beat.0 ? 0.07 : 0.1)
                return scale + beat.1 * max(0, 1 - t * t)
            }
            dot(x: 16.46 + head, radius: 1.54 * pulse)
            let blink = min(1, max(0, min((p - 0.58) / 0.03, (0.73 - p) / 0.03)))
            NSColor.white.withAlphaComponent(blink).setFill()
            NSRect(x: 24, y: 4, width: 3.5, height: 24.5).fill(using: .sourceOver)
        } else if settle < 0.32 {
            clearFeatures()
            blink(offset: 0)
            dot(x: 16.46, radius: 1.54 * (1 - settle))
        } else if settle < 1 {
            NSColor.white.setFill()
            NSRect(x: 7, y: 17, width: 16, height: 9).fill()
            let scale = 0.7 + 0.3 * easeOut((settle - 0.32) / 0.68)
            // Every mouth fits here. Any wider, and the shrunken cursor shows beside it.
            drawPart(artwork, in: NSRect(x: 10, y: 17, width: 11.5, height: 9), scale: scale)
        }
    }

    private func clearFeatures() {
        NSColor.white.setFill()
        NSRect(x: 4, y: 6, width: 20, height: 20).fill()
    }

    private func drawPart(_ image: NSImage, in clip: NSRect, dx: CGFloat = 0, scale: CGFloat = 1) {
        NSGraphicsContext.saveGraphicsState()
        clip.clip()
        image.draw(in: NSRect(x: dx + clip.midX * (1 - scale), y: clip.midY * (1 - scale),
                              width: tile.width * scale, height: tile.height * scale))
        NSGraphicsContext.restoreGraphicsState()
    }

    private func dot(x: CGFloat, radius: CGFloat) {
        NSColor(white: 0.047, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: x - radius, y: 21.75 - radius, width: 2 * radius, height: 2 * radius)).fill()
    }

    private func blink(offset: CGFloat) {
        NSColor(white: 0.047, alpha: 1).setStroke()
        for x in [9.55 + offset, 16.14 + offset] {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x - 1.9, y: 11.1))
            path.curve(to: NSPoint(x: x + 1.9, y: 11.1), controlPoint1: NSPoint(x: x - 1, y: 13.2),
                       controlPoint2: NSPoint(x: x + 1, y: 13.2))
            path.lineWidth = 1.54
            path.lineCapStyle = .round
            path.stroke()
        }
    }
}
