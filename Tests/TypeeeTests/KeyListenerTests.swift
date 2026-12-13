import CoreGraphics
import Testing
import TypeeeCore
@testable import Typeee

/// Feeds events straight to the listener. Nothing is posted to the system.
@MainActor
@Test func firstTapIsReportedOnceAndNeverForACapitalLetter() throws {
    let listener = KeyListener()
    var firstTaps = 0, triggers = 0
    var shown: [String] = []
    listener.onKey = { down, taps in shown.append("\(down ? "down" : "up") \(taps)") }
    listener.onFirstTap = { firstTaps += 1 }
    listener.onTrigger = { triggers += 1 }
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
    func shift(_ down: Bool) throws { try send(.flagsChanged, key: TriggerKey.rightShift.code, down: down) }

    try shift(true)
    #expect(firstTaps == 0)
    try shift(false)
    #expect(firstTaps == 1 && triggers == 0)
    try shift(true)
    try shift(false)
    #expect(firstTaps == 1 && triggers == 1)
    // Setup's keyboard follows the same two taps.
    #expect(shown == ["down 1", "up 1", "down 2", "up 2"])
    shown = []

    try shift(true)
    try send(.keyDown, key: 0, down: true)
    try send(.keyUp, key: 0, down: false)
    try shift(false)
    #expect(firstTaps == 1 && triggers == 1)
    #expect(shown == ["down 1", "up 0", "up 0"])
}
