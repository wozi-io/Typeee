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
    var key: TriggerKey = .rightShift { didSet { taps = makeTaps() } }
    var onTrigger: (() -> Void)?
    /// A clean tap that may become a trigger. Never read or send anything here.
    var onFirstTap: (() -> Void)?
    var onInterrupt: ((_ mouse: Bool) -> Void)?
    /// Whether the trigger key is down and how many taps count so far. Any other key reports neither.
    var onKey: ((_ down: Bool, _ taps: Int) -> Void)?
    /// Trigger key was held too long to count as a tap, without any other key pressed.
    var onMiss: (() -> Void)?
    /// System double-click interval in seconds. Tests override it for deterministic timing checks.
    var doubleClickInterval: () -> TimeInterval = { NSEvent.doubleClickInterval }
    /// Whether the keyboard still reports any ordinary key down. Never says which one.
    var keyHeld: () -> Bool = {
        // Codes 54 to 63 are the modifiers, Caps Lock and Fn.
        (0..<128).contains { !(54...63).contains($0) && CGEventSource.keyState(.hidSystemState, key: $0) }
    }
    private var taps = DoubleTap(maxGap: KeyListener.tapGap)
    private var otherKeysHeld = 0
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    static var tapGap: UInt64 { DoubleTap.clampedGap(seconds: NSEvent.doubleClickInterval) }
    private func makeTaps() -> DoubleTap {
        DoubleTap(maxGap: DoubleTap.clampedGap(seconds: doubleClickInterval()))
    }

    static var secure: Bool { IsSecureEventInputEnabled() }
    var running: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    private static let keyEvents: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]

    /// macOS can start a tap but strip its key events, so `running` alone can't prove
    /// the shortcut works. Assume it does if macOS doesn't list the tap.
    static func hearsKeys(_ taps: [CGEventTapInformation], pid: pid_t) -> Bool {
        let keys = keyEvents.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let own = taps.filter { $0.tappingProcess == pid }
        return own.isEmpty || own.contains { $0.eventsOfInterest & keys == keys }
    }

    private static var hearsKeys: Bool {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return true }
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return true }
        return hearsKeys(Array(taps.prefix(Int(count))), pid: getpid())
    }

    @discardableResult
    func start() -> Bool {
        if let tap, CFMachPortIsValid(tap), Self.hearsKeys {
            if !running { CGEvent.tapEnable(tap: tap, enable: true) }
            return running
        }

        stop()
        let types = Self.keyEvents + [.leftMouseDown, .rightMouseDown, .otherMouseDown]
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
        guard Self.hearsKeys else { stop(); return false }
        return running
    }

    func stop() {
        taps = makeTaps()
        otherKeysHeld = 0
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    func observe(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            taps = makeTaps()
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
        // A key-up can go missing, such as when Tab moves focus into a password field.
        // Ask the keyboard, or one lost key-up would block the shortcut until relaunch.
        if type == .flagsChanged, otherKeysHeld > 0, !keyHeld() { otherKeysHeld = 0 }
        // Only flagsChanged events carry a key identifier we need. Never inspect typed keys.
        let otherKeys: UInt64 = 0x207F & ~key.deviceMask
        guard type == .flagsChanged, !Self.secure, otherKeysHeld == 0,
              event.getIntegerValueField(.keyboardEventKeycode) == key.code,
              event.flags.rawValue & otherKeys == 0, !event.flags.contains(.maskSecondaryFn),
              NSEvent.pressedMouseButtons == 0 else {
            taps = makeTaps()
            let mouse = type != .flagsChanged && type != .keyDown
            if !mouse { onKey?(false, 0) }
            onInterrupt?(mouse)
            return
        }
        let down = event.flags.rawValue & key.deviceMask != 0
        if down, taps.count == 0 { taps = makeTaps() }
        let wasDown = taps.count > 0 && !taps.awaitsSecondTap
        let fired = taps.receive(down ? .down : .up, at: event.timestamp)
        onKey?(down, fired ? 2 : taps.count)
        if fired { onTrigger?() }
        else if taps.awaitsSecondTap { onFirstTap?() }
        else if !down && wasDown && taps.count == 0 { onMiss?() }
    }
}

/// Losing access stops the shortcut, and after setup only the menu bar icon shows it.
/// Decide once per launch whether to open Settings, such as when an update loses the grant.
struct StartupNotice {
    private var pending = true

    /// At login, the apps used for the access check may still be starting. Wait for them.
    mutating func shouldOpen(_ status: AccessStatus, complete: Bool, elapsed: Duration) -> Bool {
        guard pending else { return false }
        if status == .working { pending = false }
        guard status != .working, complete, elapsed >= .seconds(10) else { return false }
        pending = false
        return true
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
        openSettings()
    }

    /// Opens the list of apps Typeee may control, without asking macOS for trust again.
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Accessibility normally covers key events too. Use this only when macOS withholds them.
    static func requestKeys() {
        _ = CGRequestListenEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    static var guidance: String {
        if #available(macOS 27.3, *) { return "Turn on Typeee under System & App Protection Override." }
        if #available(macOS 27, *) { return "Turn on Typeee under Device Control and Data Access." }
        return "Turn on Typeee under Accessibility."
    }
}

