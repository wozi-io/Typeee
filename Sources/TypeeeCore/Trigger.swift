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
    /// Default maximum gap between taps in nanoseconds (300 ms).
    public static let longestGap: UInt64 = 300_000_000
    /// Default maximum single-tap press duration in nanoseconds (250 ms).
    public static let longestPress: UInt64 = 250_000_000
    /// Allowed range when adapting to macOS’s system double-click interval (300 ms to 1 s).
    public static let gapRange: ClosedRange<UInt64> = 300_000_000...1_000_000_000

    public let maxGap: UInt64
    public let maxPress: UInt64
    private var phase: Phase = .idle

    public init(maxGap: UInt64 = DoubleTap.longestGap, maxPress: UInt64? = nil) {
        self.maxGap = maxGap
        self.maxPress = maxPress ?? min(max(Self.longestPress, maxGap / 2), 400_000_000)
    }

    /// Clamps macOS’s system double-click interval (in seconds) to a reliable double-tap window.
    public static func clampedGap(seconds: Double) -> UInt64 {
        guard seconds.isFinite else { return longestGap }
        let nanos = seconds <= 0 ? 0 : UInt64((seconds * 1_000_000_000).rounded())
        return min(max(nanos, gapRange.lowerBound), gapRange.upperBound)
    }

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
            phase = .pressed(now, second: now - end <= maxGap)
        case (.up, .pressed(let start, let second)) where now >= start && now - start <= maxPress:
            phase = second ? .idle : .released(now)
            return second
        default:
            phase = .idle
        }
        return false
    }
}

