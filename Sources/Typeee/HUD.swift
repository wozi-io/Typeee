import AppKit

/// One nonactivating panel follows the screen of the original edit, even in full screen.
/// It stays centred and grows from the middle. The user can drag it up or down.
@MainActor
final class HUD {
    enum State {
        case working
        case fixed
        case unchanged
        case notice(String)
        case failed(String, String?, detail: String? = nil)
        case notApplied(String, String? = nil, detail: String? = nil)
    }

    var onHover: ((Bool) -> Void)?
    var onAction: (() -> Void)?
    var triggerName = "Right Shift"
    /// A single eligible spelling proposed for the next result. Saving is deferred until dismissal.
    var learned: String?
    /// Announces HUD states to VoiceOver. Tests override it to verify announcements without VoiceOver.
    var announce: (String, NSAccessibilityPriorityLevel) -> Void = { text, priority in
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: priority.rawValue]
        )
    }
    var containsMouse: Bool {
        // The pointer can drift off sideways during a drag.
        grab != nil || panel.isVisible && !panel.ignoresMouseEvents && panel.frame.contains(NSEvent.mouseLocation)
    }
    /// A button held on the HUD never reaches the app being edited, so it must not stop an edit.
    private(set) static var dragging = false

    private static let height: CGFloat = 48
    private static let margin: CGFloat = 8
    /// Gap between the Setup window and the HUD placed below it.
    private static let anchorGap: CGFloat = 26
    /// Maximum label width so long app names or errors never stretch across the screen.
    private static let maxLabelWidth: CGFloat = 320
    /// Where the top edge sits: points below the top of the screen or, when negative, above
    /// the bottom. Measuring from the nearer edge keeps a low HUD low on a taller screen.
    private static let defaultOffset: CGFloat = 200
    private struct Area {
        let frame: NSRect
        let visible: NSRect
    }
    private let preferences: UserDefaults
    private var offset: CGFloat
    private var area = Area(frame: .zero, visible: .zero)
    /// Optional window frame to sit below (used during Setup so the HUD never covers the practice card).
    private var anchor: NSRect?
    /// From the pointer up to the panel's top edge, while the user drags it.
    private var grab: CGFloat?
    private var hideAfterDrag = false
    private let panel = HUDPanel()
    private let surface = HUDSurface()
    private let face = HUDFace()
    private let title = NSTextField(labelWithString: "")
    private let action = HUDButton()
    private var animation: Task<Void, Never>?
    private var hovering = false
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private var savedOffset: CGFloat {
        (preferences.object(forKey: "hudOffset") as? Double).map { CGFloat($0) } ?? Self.defaultOffset
    }

    init(preferences: UserDefaults = AppModel.defaultPreferences) {
        self.preferences = preferences
        offset = Self.defaultOffset
        offset = savedOffset
        panel.contentView = surface.wrappedInMaterial()
        surface.hoverChanged = { [weak self] in self?.updateHover() }
        surface.pressed = { [weak self] in self?.beginDrag(at: $0) }
        surface.dragged = { [weak self] in self?.drag(to: $0) }
        surface.released = { [weak self] in self?.endDrag() }

        title.lineBreakMode = .byTruncatingTail
        title.usesSingleLineMode = true
        surface.addSubview(title)
        surface.addSubview(face)
        action.target = self
        action.action = #selector(performAction)
        action.font = .hudFont(13)
        action.isBordered = false
        action.focusRingType = .none
        surface.addSubview(action)
    }

    func show(_ state: State, near rect: NSRect?, below anchor: NSRect? = nil) {
        // In a background app, NSScreen.main can lag behind the window in front.
        // Without a window to go by, the pointer is the better sign of the active screen.
        let reference = anchor ?? rect
        let screen = reference.flatMap { target in
            NSScreen.screens.filter { $0.frame.intersects(target) }
                .max { $0.frame.intersection(target).area < $1.frame.intersection(target).area }
        } ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { hide(); return }
        // Never pull the HUD to another screen while the user is holding it.
        if grab == nil {
            area = Area(frame: screen.frame, visible: screen.visibleFrame)
            self.anchor = anchor
        }

        hideAfterDrag = false
        animation?.cancel()
        let first = !panel.isVisible
        let initialAlpha = first ? 0.35 : panel.alphaValue
        let configured = configure(state)
        let text = configured.text
        if let spoken = configured.announcement {
            announce(spoken.0, spoken.1)
        }
        let target = frame(width: layout())
        let previous = panel.frame
        let moving = !reduceMotion
        let working: Bool
        if case .working = state { working = true } else { working = false }
        let transition = !first && moving
        // Resize in place, even from partway through an earlier resize. A new screen or height jumps.
        let resize = transition && previous.width != target.width
            && previous.origin == frame(width: previous.width).origin
        if transition {
            face.settle = 0
            title.alphaValue = 0
            action.alphaValue = 0.02
        }
        if !resize { panel.setFrame(target, display: false) }
        panel.ignoresMouseEvents = false
        if first {
            panel.alphaValue = initialAlpha
            panel.orderFrontRegardless()
        }
        action.isEnabled = !action.isHidden
        updateHover()
        let start = CACurrentMediaTime()
        animation = Task { [weak self] in
            var fading = initialAlpha < 1 || transition
            while !Task.isCancelled {
                guard let self else { return }
                let elapsed = CACurrentMediaTime() - start
                if resize {
                    let progress = easeOut(elapsed / 0.24)
                    // A drag may have changed the height since the last step.
                    let next = frame(width: (previous.width + (target.width - previous.width) * progress).rounded())
                    if panel.frame != next {
                        panel.setFrame(next, display: false)
                        updateHover()
                    }
                }
                if fading {
                    let opacity = easeOut(elapsed / 0.14)
                    if initialAlpha < 1 { panel.alphaValue = initialAlpha + (1 - initialAlpha) * opacity }
                    if transition {
                        // On expansion, wait for the edges to clear the incoming content.
                        let reveal = resize && target.width > previous.width
                            ? easeOut((elapsed - 0.07) / 0.13) : opacity
                        title.alphaValue = reveal
                        action.alphaValue = max(0.02, reveal)
                        fading = reveal < 1
                    } else {
                        fading = opacity < 1
                    }
                }
                if working && moving {
                    let phase = (elapsed / 1.4).truncatingRemainder(dividingBy: 1)
                    face.phase = phase
                    animateLabel(text, phase: phase)
                } else if transition {
                    face.settle = min(elapsed / 0.25, 1)
                    if elapsed >= 0.25 { return }
                } else if !fading { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func hide() {
        learned = nil
        guard grab == nil else { hideAfterDrag = true; return }
        anchor = nil
        animation?.cancel()
        guard panel.isVisible else { return }
        panel.ignoresMouseEvents = true
        updateHover()
        action.isEnabled = false
        let start = CACurrentMediaTime()
        let alpha = panel.alphaValue
        animation = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let t = easeOut((CACurrentMediaTime() - start) / 0.10)
                panel.alphaValue = alpha * (1 - t)
                if t == 1 {
                    panel.orderOut(nil)
                    title.stringValue = ""
                    title.toolTip = nil
                    title.setAccessibilityHelp(nil)
                    action.toolTip = nil
                    action.setAccessibilityHelp(nil)
                    updateHover()
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func beginDrag(at y: CGFloat) {
        grab = panel.frame.maxY - y
        Self.dragging = true
    }

    func drag(to y: CGFloat) {
        guard let grab else { return }
        anchor = nil
        let top = clamped((y + grab).rounded())
        let fromTop = area.frame.maxY - top
        let fromBottom = top - area.frame.minY
        offset = fromTop <= fromBottom ? fromTop : -fromBottom
        panel.setFrameOrigin(frame(width: panel.frame.width).origin)
    }

    func endDrag() {
        guard grab != nil else { return }
        grab = nil
        Self.dragging = false
        if offset != savedOffset { preferences.set(Double(offset), forKey: "hudOffset") }
        if hideAfterDrag {
            hideAfterDrag = false
            hide()
        } else {
            updateHover()
        }
    }

    /// Centred to within half a point, because macOS places windows on whole points.
    /// During Setup, sits 26 pt below the Setup window without changing the saved `hudOffset`.
    private func frame(width: CGFloat) -> NSRect {
        if let anchor, grab == nil {
            let belowTop = anchor.minY - Self.anchorGap
            let minTop = area.visible.minY + Self.margin + Self.height
            let maxTop = area.visible.maxY - Self.margin
            let top: CGFloat
            if belowTop >= minTop {
                top = min(belowTop, maxTop)
            } else {
                top = clamped(anchor.maxY + Self.anchorGap + Self.height)
            }
            let idealX = floor(anchor.midX - width / 2)
            let x = min(max(idealX, area.visible.minX + Self.margin), area.visible.maxX - Self.margin - width)
            return NSRect(x: x, y: top - Self.height, width: width, height: Self.height)
        }
        let top = offset < 0 ? area.frame.minY - offset : area.frame.maxY - offset
        return NSRect(x: floor(area.visible.midX - width / 2), y: clamped(top) - Self.height,
                      width: width, height: Self.height)
    }

    /// Stay clear of the menu bar and the Dock.
    private func clamped(_ top: CGFloat) -> CGFloat {
        min(max(top, area.visible.minY + Self.margin + Self.height), area.visible.maxY - Self.margin)
    }

    @objc private func performAction() {
        action.isEnabled = false
        onAction?()
    }

    private func updateHover() {
        let inside = containsMouse
        guard hovering != inside else { return }
        hovering = inside
        onHover?(inside)
    }

    private func configure(_ state: State) -> (text: String, announcement: (String, NSAccessibilityPriorityLevel)?) {
        defer { learned = nil }
        let message: String
        var suffix: String?
        var button: String?
        var detail: String?
        var actionHelp: String?
        let spoken: (String, NSAccessibilityPriorityLevel)?
        switch state {
        case .working:
            face.name = "FaceFixing"
            message = "Fixing…"
            spoken = ("Fixing", .low)
        case .fixed, .unchanged:
            let base: String
            if case .fixed = state {
                face.name = "FaceFixed"
                base = "Fixed"
                button = "Undo"
                actionHelp = "Double-tap \(triggerName) to undo"
            } else {
                face.name = "FaceNoChanges"
                base = "No changes"
            }
            if let learned, !learned.isEmpty {
                let note = "Saving \(learned)"
                message = "\(base) · \(note)"
                suffix = " · \(note)"
                detail = note
            } else {
                message = base
            }
            if case .fixed = state {
                spoken = ("\(message). Double-tap \(triggerName) to undo.", .high)
            } else {
                spoken = (message, .high)
            }
        case .notice(let value):
            face.name = "FaceNeutral"
            message = value
            spoken = (value, .high)
        case .failed(let value, let label, let explanation):
            face.name = "FaceError"
            message = value
            button = label
            detail = explanation ?? (label == nil ? nil : value)
            let cause = detail ?? value
            spoken = (label.map { "\(cause) \($0)." } ?? cause, .high)
        case .notApplied(let value, let label, let explanation):
            face.name = "FaceNotApplied"
            message = value
            button = label
            detail = explanation ?? (label == nil ? nil : value)
            let cause = detail ?? value
            spoken = (label.map { "\(cause) \($0)." } ?? cause, .high)
        }
        title.toolTip = detail
        title.setAccessibilityHelp(detail)
        title.isHidden = message.isEmpty
        action.toolTip = actionHelp ?? detail
        action.setAccessibilityHelp(actionHelp ?? detail)
        let font = NSFont.hudFont(13, .medium)
        title.font = font
        title.textColor = .labelColor
        if let suffix, message.hasSuffix(suffix) {
            let styled = NSMutableAttributedString(string: message, attributes: [
                .font: font, .foregroundColor: NSColor.labelColor,
            ])
            let suffixRange = NSRange(location: (message as NSString).length - (suffix as NSString).length,
                                      length: (suffix as NSString).length)
            styled.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: suffixRange)
            title.attributedStringValue = styled
        } else {
            title.stringValue = message
        }
        title.alphaValue = 1
        action.title = button ?? ""
        action.alphaValue = 1
        action.isHidden = button == nil
        return (message, spoken)
    }

    #if DEBUG
    /// Render the same panel content offscreen, without ordering a window or starting a timer.
    func preview(_ state: State, phase: Double = 0.35, appearance: NSAppearance? = nil,
                 screen: NSRect = NSRect(x: 0, y: 0, width: 1440, height: 900),
                 below anchor: NSRect? = nil) -> NSView {
        panel.appearance = appearance
        area = Area(frame: screen, visible: screen)
        self.anchor = anchor
        let text = configure(state).text
        panel.setFrame(frame(width: layout()), display: false)
        if case .working = state {
            face.phase = phase
            animateLabel(text, phase: phase)
        }
        return surface
    }
    #endif

    /// Place the content and return the width that fits it.
    private func layout() -> CGFloat {
        face.frame = NSRect(x: 2, y: 2, width: 44, height: 44)
        // NSTextField draws two points inside its frame. Measure once before the colour wave starts.
        let labelWidth = title.isHidden ? 0 : min(ceil(title.intrinsicContentSize.width), Self.maxLabelWidth)
        // Allow for the cell's internal insets and pixel rounding without widening the panel.
        title.frame = NSRect(x: 48, y: 16, width: labelWidth + 6, height: 17)
        guard !action.isHidden else { return 50 + labelWidth + 16 }
        // The hit area extends 12 pt past each end of the painted button.
        let buttonX: CGFloat = title.isHidden ? 50 : 50 + labelWidth + 15
        action.frame = NSRect(x: buttonX - 12, y: 0, width: action.hitWidth, height: 48)
        return action.frame.maxX
    }

    private func animateLabel(_ text: String, phase: Double) {
        let label = NSMutableAttributedString(string: text, attributes: [.font: NSFont.hudFont(13, .medium)])
        let dark = surface.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.70 : 0.58)
        let full = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.95 : 0.85)
        let blue = dark ? NSColor(srgbRed: 0.64, green: 0.75, blue: 1, alpha: 1)
                        : NSColor(srgbRed: 0.21, green: 0.39, blue: 0.95, alpha: 1)
        for index in 0..<label.length {
            let p = phase - Double(index) * 0.09 / 1.4
            let color: NSColor?
            switch p {
            case 0.08..<0.17: color = base.blended(withFraction: (p - 0.08) / 0.09, of: blue)
            case 0.17..<0.26: color = blue.blended(withFraction: (p - 0.17) / 0.09, of: full)
            case 0.26..<0.48: color = full.blended(withFraction: (p - 0.26) / 0.22, of: base)
            default: color = base
            }
            label.addAttribute(.foregroundColor, value: color ?? base, range: NSRange(location: index, length: 1))
        }
        title.attributedStringValue = label
    }
}

private extension NSRect {
    var area: CGFloat { width * height }
}

private extension NSFont {
    static func hudFont(_ size: CGFloat, _ weight: Weight = .regular) -> NSFont {
        let font = systemFont(ofSize: size, weight: weight)
        guard let desc = font.fontDescriptor.withDesign(.rounded) else { return font }
        return NSFont(descriptor: desc, size: size) ?? font
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        level = .statusBar
        isFloatingPanel = true
        animationBehavior = .none
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isRestorable = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
    }
}

private final class HUDSurface: NSView {
    var hoverChanged: (() -> Void)?
    var pressed: ((CGFloat) -> Void)?
    var dragged: ((CGFloat) -> Void)?
    var released: (() -> Void)?
    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }

    /// Reuse one material and tracking area across all states.
    func wrappedInMaterial() -> NSView {
        autoresizingMask = [.width, .height]
        let radius: CGFloat = 16
        if #available(macOS 27, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = radius
            glass.contentView = self
            return glass
        }

        let frost = FrostedHUDView()
        frost.material = .popover
        frost.blendingMode = .behindWindow
        frost.state = .active
        frost.wantsLayer = true
        frost.layer?.cornerRadius = radius
        frost.layer?.cornerCurve = .continuous
        frost.layer?.masksToBounds = true
        frost.addSubview(self)
        return frost
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(where: { $0.owner === self }) {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
    }

    override func mouseEntered(with event: NSEvent) { hoverChanged?() }
    override func mouseExited(with event: NSEvent) { hoverChanged?() }

    /// Drag from anywhere except the button. The label and the avatar would swallow the press.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Use screen coordinates. Positions within the window shift as the window moves.
    override func mouseDown(with event: NSEvent) { pressed?(NSEvent.mouseLocation.y) }
    override func mouseDragged(with event: NSEvent) { dragged?(NSEvent.mouseLocation.y) }
    override func mouseUp(with event: NSEvent) { released?() }
}

private final class FrostedHUDView: NSVisualEffectView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.borderColor = NSColor.white.withAlphaComponent(dark ? 0.18 : 0.7).cgColor
        layer?.borderWidth = 1
    }
}

private final class HUDButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    private var attributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.hudFont(13), .foregroundColor: NSColor.labelColor]
    }

    var hitWidth: CGFloat {
        let textWidth = ceil((title as NSString).size(withAttributes: attributes).width)
        return max(57, textWidth + 24) + 24
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 12, dy: bounds.midY - 12)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let alpha = dark ? (isHighlighted ? 0.24 : 0.14) : (isHighlighted ? 0.16 : 0.08)
        NSColor(white: dark ? 1 : 0, alpha: alpha).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                  withAttributes: attributes)
    }
}
