/// Events are reduced to modifier transitions or interruptions before they enter the recognizer.
public enum TriggerKey: String, Sendable, Codable, CaseIterable {
    case rightShift = "Right Shift"
    case leftShift = "Left Shift"
    case rightControl = "Right Control"
    case leftControl = "Left Control"
    case rightOption = "Right Option"
    case leftOption = "Left Option"
    case rightCommand = "Right Command"
    case leftCommand = "Left Command"

    public var glyph: String {
        switch self {
        case .leftShift, .rightShift: "⇧"
        case .leftControl, .rightControl: "⌃"
        case .leftOption, .rightOption: "⌥"
        case .leftCommand, .rightCommand: "⌘"
        }
    }
}

public struct DoubleTap: Sendable {
    private enum Phase: Sendable {
        case idle
        case pressed(UInt64, second: Bool)
        case released(UInt64)
    }
    public enum Input: Sendable { case down, up, interrupt }
    /// The second tap must start within this many nanoseconds of the first one ending.
    public static let longestGap: UInt64 = 300_000_000
    private var phase: Phase = .idle
    public init() {}

    /// Taps in the current attempt, including one still held down.
    public var count: Int {
        switch phase {
        case .idle: 0
        case .released, .pressed(_, second: false): 1
        case .pressed(_, second: true): 2
        }
    }

    /// True after a first clean tap, until the next event. Typing a capital never gets here.
    public var awaitsSecondTap: Bool {
        if case .released = phase { true } else { false }
    }

    /// Pass monotonically increasing CGEvent timestamps in nanoseconds.
    public mutating func receive(_ input: Input, at now: UInt64) -> Bool {
        switch (input, phase) {
        case (.down, .idle):
            phase = .pressed(now, second: false)
        case (.down, .released(let end)) where now >= end:
            phase = .pressed(now, second: now - end <= Self.longestGap)
        case (.up, .pressed(let start, let second)) where now >= start && now - start <= 250_000_000:
            phase = second ? .idle : .released(now)
            return second
        default:
            phase = .idle
        }
        return false
    }
}

