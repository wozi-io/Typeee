#if DEBUG
import AppKit
import Testing
import TypeeeCore
@testable import Typeee

@MainActor
private final class TimingWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor
private final class TimingEditor: NSTextView {
    var first: ContinuousClock.Instant?
    var writes = 0
    override func didChangeText() {
        super.didChangeText()
        if first == nil { first = .now }
        writes += 1
    }
}

/// Exercise actual incremental text changes using a hidden editor and the
/// on-device model. No other applications, clipboard, or stored samples.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["TYPEEE_TEST_APPLE_STREAM"] == "1"))
func inlineAppleStreamingTiming() async throws {
    _ = NSApplication.shared
    let settings = Preset.foundationModels.defaults
    try #require(settings.kind == .foundationModels)
    let samples = [
        ("sentence", false, "can you send me teh updated notes before lunch tomorrow?"),
        ("multiline", true, "The meeting is tomorrow.\n\nPlease send teh updated notes before lunch."),
        ("paragraph", true, """
            thanks for sending teh notes from our meeting yesterday. i looked through them this morning and added a \
            few comments about teh next steps. could you chek whether the meeting room is still available for \
            friday afternoon? if it is, we can meet there and decide which changes to make before teh weekend.
            """),
    ]
    for (name, learning, sample) in samples {
        let window = TimingWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 120),
                                  styleMask: .borderless, backing: .buffered, defer: false)
        let field = TimingEditor(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = sample
        try #require(window.makeFirstResponder(field))
        field.setSelectedRange(NSRange(location: 0, length: sample.utf16.count))
        field.first = nil
        field.writes = 0
        let target = try Target.practice(field)
        let stream = InlineCorrection(target)
        let start = ContinuousClock.now
        do {
            let proof = try await Correction.run(
                on: target, vocabulary: Vocabulary(), isEnglish: { _ in true },
                automaticLearning: learning, stream: stream
            ) { text, hints in
                try await stream.receive { publish in
                    try await FixController.send(text, settings, "", hints, learning, publish)
                }
            }
            let validated = Int(start.duration(to: .now) / .milliseconds(1))
            let after = try await stream.complete(with: proof.text)
            let done = Int(start.duration(to: .now) / .milliseconds(1))
            let first = field.first.map { String(Int(start.duration(to: $0) / .milliseconds(1))) } ?? "none"
            print("Apple editor \(name) first_ms=\(first) validated_ms=\(validated) applied_ms=\(done) writes=\(field.writes)")
            #expect(field.string == proof.text)
            #expect(field.string.filter(\.isNewline) == sample.filter(\.isNewline))
            #expect(!window.isVisible)
            _ = try await after.write(sample)
            #expect(field.string == sample)
        } catch {
            Issue.record("On-device inline correction failed for the synthetic \(name)")
        }
    }
}
#endif

