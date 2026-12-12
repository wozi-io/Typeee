import AppKit
import Carbon.HIToolbox

/// Last resort for a verified, selected range in supported editors without
/// a usable Paste menu item. No global keystrokes, text or Return events.
@MainActor
struct PasteShortcut {
    private struct Mapping: Equatable {
        let layoutID: String
        let keyboardType: UInt32
        let key: CGKeyCode
    }

    private let mapping: Mapping
    private let down: CGEvent
    private let up: CGEvent
    nonisolated private static let marker = Int64.random(in: 1...Int64.max)

    static func prepare() -> PasteShortcut? {
        guard CGPreflightPostEventAccess(), let mapping = currentMapping(),
              let pair = events(for: mapping.key) else { return nil }
        return PasteShortcut(mapping: mapping, down: pair.down, up: pair.up)
    }

    /// True means dispatched. Only a read of the original field confirms paste.
    func send(to pid: pid_t, using lease: PasteboardLease) -> Bool {
        guard pid > 0, pid != getpid(), Self.currentMapping() == mapping,
              !Task.isCancelled, PasteAction.inputIsClear(pid: pid), lease.isCurrent else { return false }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    nonisolated static func isOwnEvent(_ event: CGEvent) -> Bool {
        (event.type == .keyDown || event.type == .keyUp)
            && event.getIntegerValueField(.eventSourceUserData) == marker
    }

    // Only layout-dependent printable keys, including ISO and JIS positions.
    // Return is between ANSI P and L. Keypad Enter is outside both ranges.
    private static let printable = Array(kVK_ANSI_A...kVK_ANSI_P)
        + Array(kVK_ANSI_L...kVK_ANSI_Period) + [kVK_ANSI_Grave, kVK_JIS_Yen, kVK_JIS_Underscore]

    static func keyCode(translating translate: (CGKeyCode) -> UniChar?) -> CGKeyCode? {
        var match: CGKeyCode?
        for code in printable {
            let key = CGKeyCode(code)
            guard let unit = translate(key), unit == 0x76 || unit == 0x56 else { continue }
            guard match == nil else { return nil }
            match = key
        }
        return match
    }

    private static func currentMapping() -> Mapping? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutID = Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        return data.withUnsafeBytes { bytes in
            guard bytes.count >= MemoryLayout<UCKeyboardLayout>.size, let start = bytes.baseAddress else { return nil }
            let layout = start.assumingMemoryBound(to: UCKeyboardLayout.self)
            // The Command layer can differ from the typing layer (Dvorak–QWERTY ⌘).
            let command = UInt32(cmdKey) >> 8
            let key = keyCode { code in
                var state: UInt32 = 0
                var length = 0
                var unit: UniChar = 0
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), command,
                                            keyboardType, 0, &state, 1, &length, &unit)
                guard status == noErr, state == 0, length == 1 else { return nil }
                return unit
            }
            guard let key else { return nil }
            return Mapping(layoutID: layoutID, keyboardType: keyboardType, key: key)
        }
    }

    static func events(for key: CGKeyCode) -> (down: CGEvent, up: CGEvent)? {
        guard printable.contains(Int(key)), let source = CGEventSource(stateID: .privateState) else { return nil }
        source.userData = marker
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return nil }
        down.flags = .maskCommand
        up.flags = .maskCommand
        return (down, up)
    }
}
