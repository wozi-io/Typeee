import CoreGraphics
import Testing
import TypeeeCore
@testable import Typeee

/// Tab into a password field: macOS delivers the key-down but never the key-up.
@MainActor
@Test func lostKeyUpDoesNotDisableTheShortcut() throws {
    let listener = KeyListener()
    var triggers = 0, held = true
    listener.onTrigger = { triggers += 1 }
    listener.keyHeld = { held }
    var now: UInt64 = 1_000_000_000
    func send(_ type: CGEventType, key: Int64, down: Bool) throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down))
        event.type = type
        event.flags = type == .flagsChanged && down
            ? CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | TriggerKey.rightShift.deviceMask) : []
        now += 60_000_000
        event.timestamp = now
        listener.observe(type, event)
    }
    func doubleTap() throws {
        for down in [true, false, true, false] {
            try send(.flagsChanged, key: TriggerKey.rightShift.code, down: down)
        }
        now += 1_000_000_000
    }

    try send(.keyDown, key: 48, down: true)
    try doubleTap()
    #expect(triggers == 0, "A key that is really held still blocks the shortcut")
    held = false
    try doubleTap()
    #expect(triggers == 1)
    try doubleTap()
    #expect(triggers == 2)
}

@MainActor
@Test func tapWithoutKeyEventsIsNotListening() {
    func tap(_ pid: pid_t, _ types: [CGEventType]) -> CGEventTapInformation {
        var info = CGEventTapInformation()
        info.tappingProcess = pid
        info.eventsOfInterest = types.reduce(0) { $0 | (1 << $1.rawValue) }
        return info
    }
    let keys: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
    #expect(KeyListener.hearsKeys([tap(1, keys + [.leftMouseDown])], pid: 1))
    #expect(!KeyListener.hearsKeys([tap(1, [.leftMouseDown]), tap(2, keys)], pid: 1))
    #expect(!KeyListener.hearsKeys([tap(1, [.leftMouseDown, .flagsChanged])], pid: 1))
    #expect(KeyListener.hearsKeys([tap(2, [.leftMouseDown])], pid: 1))
}

@Test func startupNoticeOpensSettingsOnceAndOnlyForLostAccess() {
    func opens(_ checks: [(AccessStatus, Int)], complete: Bool = true) -> [Bool] {
        var notice = StartupNotice()
        return checks.map { notice.shouldOpen($0, complete: complete, elapsed: .seconds($1)) }
    }
    #expect(opens([(.missing, 3), (.missing, 12), (.missing, 15)]) == [false, true, false])
    // Slow to start at login, then fine. A later loss stays in the menu bar.
    #expect(opens([(.broken, 3), (.working, 6), (.broken, 60)]) == [false, false, false])
    // Setup already has the window open.
    #expect(opens([(.missing, 60)], complete: false) == [false])
}
