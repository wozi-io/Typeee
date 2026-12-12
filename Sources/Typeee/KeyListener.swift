import AppKit
import Carbon.HIToolbox
import TypeeeCore

extension TriggerKey {
    var code: Int64 {
        switch self {
        case .rightShift: 60
        case .leftShift: 56
        case .rightControl: 62
        case .leftControl: 59
        case .rightOption: 61
        case .leftOption: 58
        case .rightCommand: 54
        case .leftCommand: 55
        }
    }

    var deviceMask: UInt64 {
        switch self {
        case .rightShift: 0x04
        case .leftShift: 0x02
        case .rightControl: 0x2000
        case .leftControl: 0x01
        case .rightOption: 0x40
        case .leftOption: 0x20
        case .rightCommand: 0x10
        case .leftCommand: 0x08
        }
    }
}

@MainActor
final class KeyListener {
    var key: TriggerKey = .rightShift { didSet { taps = DoubleTap() } }
    var onTrigger: (() -> Void)?
    /// A clean tap that may become a trigger. Never read or send anything here.
    var onFirstTap: (() -> Void)?
    var onInterrupt: ((_ mouse: Bool) -> Void)?
    private var taps = DoubleTap()
    private var otherKeysHeld = 0
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    static var secure: Bool { IsSecureEventInputEnabled() }
    var running: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    @discardableResult
    func start() -> Bool {
        if let tap, CFMachPortIsValid(tap) {
            if !running { CGEvent.tapEnable(tap: tap, enable: true) }
            return running
        }

        stop()
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            if let info {
                let owner = Unmanaged<KeyListener>.fromOpaque(info).takeUnretainedValue()
                MainActor.assumeIsolated { owner.observe(type, event) }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        tap = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return running
    }

    func stop() {
        taps = DoubleTap()
        otherKeysHeld = 0
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    func observe(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            taps = DoubleTap()
            otherKeysHeld = 0
            onInterrupt?(false)
            return
        }
        // Only our own paired Paste events are exempt from cancellation.
        if (type == .keyDown || type == .keyUp) && PasteShortcut.isOwnEvent(event) { return }
        // Count transitions without reading which ordinary key was pressed.
        if type == .keyUp {
            otherKeysHeld = max(0, otherKeysHeld - 1)
            return
        }
        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            otherKeysHeld += 1
        }
        // Only flagsChanged events carry a key identifier we need. Never inspect typed keys.
        let otherKeys: UInt64 = 0x207F & ~key.deviceMask
        guard type == .flagsChanged, !Self.secure, otherKeysHeld == 0,
              event.getIntegerValueField(.keyboardEventKeycode) == key.code,
              event.flags.rawValue & otherKeys == 0, !event.flags.contains(.maskSecondaryFn),
              NSEvent.pressedMouseButtons == 0 else {
            taps = DoubleTap()
            onInterrupt?(type != .flagsChanged && type != .keyDown)
            return
        }
        let down = event.flags.rawValue & key.deviceMask != 0
        if taps.receive(down ? .down : .up, at: event.timestamp) { onTrigger?() }
        else if taps.awaitsSecondTap { onFirstTap?() }
    }
}

@MainActor
enum Access {
    static func pollInterval(visible: Bool, status: AccessStatus) -> Duration {
        visible && status != .working ? .seconds(1) : .seconds(3)
    }

    /// The trust flag may lag a Settings change in either direction. A read
    /// from another process is the capability check. Never inspect a user field.
    static func status(trusted: Bool, readable: Bool, paused: Bool, startListener: () -> Bool) -> AccessStatus {
        guard readable else { return trusted ? .broken : .missing }
        guard paused || startListener() else { return .shortcutUnavailable }
        return .working
    }

    static func canRead() -> Bool {
        for id in ["com.apple.finder", "com.apple.dock", "com.apple.systempreferences"] {
            guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { continue }
            let app = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.10)
            var title: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(app, kAXTitleAttribute as CFString, &title)
            if result == .success, (title as? String)?.isEmpty == false { return true }
        }
        return false
    }

    static func request() {
        // kAXTrustedCheckOptionPrompt is imported as a mutable C global in Swift 6.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static var guidance: String {
        if #available(macOS 27.3, *) { return "Allow Typeee in System & App Protection Override." }
        if #available(macOS 27, *) { return "Turn on Device Control and Data Access for Typeee." }
        return "In Accessibility, turn on Typeee."
    }
}

