import Foundation
import FoundationModels
import Synchronization
import Testing
@testable import TypeeeCore

private func appleSettings() -> ProviderSettings {
    var settings = ProviderSettings()
    settings.kind = .foundationModels
    return settings
}

private func localClient(
    timeout: Duration = .seconds(15),
    availability: @escaping @Sendable () -> AppleModelIssue? = { nil },
    generate: @escaping @Sendable (ProofreadingInput) async throws -> AppleProofreader.Output
) -> ProviderClient {
    let apple = AppleProofreader(timeout: timeout, availability: availability) { input, preview in
        #expect(preview == nil)
        return try await generate(input)
    }
    return ProviderClient(apple: apple) { _ in
        Issue.record("On-device proofreading must never reach the HTTP transport")
        throw ProviderError.network
    }
}

@Test func appleSettingsHaveNoHTTPRoute() throws {
    var settings = appleSettings()
    // Even a stale cloud endpoint cannot create an outgoing request or share a dictionary.
    let id = settings.identity
    #expect(!id.isEmpty && id != ProviderSettings().identity)
    try settings.validate(key: "")
    #expect(throws: ProviderError.invalidURL) { _ = try settings.request("teh", key: "") }
    #expect(throws: ProviderError.invalidKey) { try settings.validate(key: "unused") }
    settings.baseURL = ""
    #expect(settings.identity == id)
    settings.extraJSON = "{}"
    #expect(throws: ProviderError.invalidExtraJSON) { try settings.validate(key: "") }
    settings.extraJSON = ""
    settings.instructions = String(repeating: "a", count: 2_001)
    #expect(throws: ProviderError.instructionsTooLong) { try settings.validate(key: "") }
}

@Test func appleUsesInstructionsHintsAndSharedGuards() async throws {
    var settings = appleSettings()
    settings.instructions = "Keep contractions."
    let expectedPrompt = settings.prompt
    let client = localClient { input in
        #expect(!input.learning)
        #expect(input.rules == expectedPrompt)
        #expect(input.rules.contains("Keep contractions."))
        #expect(!input.rules.contains("Known words:"))
        #expect(!input.rules.contains("Secret123"))
        #expect(!input.rules.contains("<names>"))
        #expect(input.content.contains("Known words: Typeee"))
        #expect(input.content.hasSuffix("\n\n<text>  ask typee at 5\n</text>"))
        return ("<text>Ask Typeee at 5.</text>", [])
    }
    let fixed = try await client.correct(
        "  ask typee at 5\n", settings: settings, key: "", knownWords: ["Typeee", "Secret123"]
    )
    #expect(fixed == "  Ask Typeee at 5.\n")
    for raw in ["", "<text>teh", "teh</text>", "Ask at 5.\n<names>Joe</names>"] {
        let invalid = localClient { _ in (raw, []) }
        await #expect(throws: ProviderError.unusableReply) {
            try await invalid.correct("Ask at 5.", settings: settings, key: "")
        }
    }
    let unsafe = localClient { _ in ("Ask at 6.", []) }
    await #expect(throws: ProviderError.unsafeReply("Ask at 6.", .tokens)) {
        try await unsafe.correct("Ask at 5.", settings: settings, key: "")
    }
}

@Test func appleKeepsLearningMetadataAndLiteralTagsSeparate() async throws {
    let client = localClient { input in
        #expect(input.learning)
        #expect(input.rules.contains("In terms"))
        #expect(input.tag != "text")
        #expect(input.content == "<\(input.tag)>tell Typeee about <text></\(input.tag)>")
        return ("Tell Typeee about <text>.", ["Typeee"])
    }
    let result = try await client.proofread(
        "tell Typeee about <text>", settings: appleSettings(), key: "", knownWords: []
    )
    #expect(result.text == "Tell Typeee about <text>.")
    #expect(result.terms == ["Typeee"])
}

@Test func appleRestoresCollapsedLineBreaksAtMatchingWords() async throws {
    for (original, reply, expected) in [
        ("Hello\n\nthere", "Hello\nthere", "Hello\n\nthere"),
        ("No changes\nneeded here", "No changes needed here", "No changes\nneeded here"),
        ("First paragraph.\n\nPlease chek this.", "First paragraph. Please check this.",
         "First paragraph.\n\nPlease check this."),
        ("The file is here\n\nplease chek it\n\nthanks again", "The file is here. Please check it.\nThanks again.",
         "The file is here.\n\nPlease check it.\n\nThanks again."),
        ("We need notes by tomorow\ncan you send them?", "We need the notes by tomorrow. Can you send them?",
         "We need the notes by tomorrow.\nCan you send them?"),
        ("I found it.\n\nPlase check this.", "I found it. Please check this.", "I found it.\n\nPlease check this."),
        ("  I recieved the file\r\n\r\n\tThanks 👋\n", "I received the file\r\nThanks 👋",
         "  I received the file\r\n\r\n\tThanks 👋\n"),
        ("We need notes.\n\nNext steps\nTomorrow at 5\n\n", "We need the notes. Next steps\nTomorrow at 5",
         "We need the notes.\n\nNext steps\nTomorrow at 5\n\n"),
    ] {
        let client = localClient { _ in (reply, []) }
        let fixed = try await client.correct(original, settings: appleSettings(), key: "")
        #expect(fixed.utf8.elementsEqual(expected.utf8))
    }
}

@Test func appleRestoresParagraphsWhenStreamingWithLearning() async throws {
    let input = try appleSettings().input("Ask Typeee.\n\nPlease chek it.", knownWords: [], learning: true)
    let apple = AppleProofreader(availability: { nil }) { _, emit in
        emit?("Ask Typeee. Please")
        return ("<text>Ask Typeee. Please check it.</text>", ["Typeee"])
    }
    let result = try await apple.correct(input) { _ in }
    #expect(result.text == "Ask Typeee.\n\nPlease check it.")
    #expect(result.terms == ["Typeee"])
}

@Test func appleRejectsChangedEmojiAndUnrecoverableLineBreaks() async throws {
    let client = localClient { input in (input.text.replacing("teh", with: "the"), []) }
    let input = "See teh photo 👩🏽‍🍳\n\nThanks ❤️"
    let fixed = try await client.correct(input, settings: appleSettings(), key: "")
    #expect(fixed == "See the photo 👩🏽‍🍳\n\nThanks ❤️")
    for (before, after) in [
        ("Are you free tomorrow? 😊", "Are you free tomorrow?"),
        ("Hi 👋🏾", "Hi 👋"),
        ("Hi 👩‍🍳", "Hi 👨‍🍳"),
        ("Yes", "Yes 👍"),
        ("Thanks ❤️", "Thanks ❤"),
        ("Hello\n\nthere", "Hello"),
        ("First\n\nNext", "FirstNext"),
        ("Yes go\n\nnow", "Yes go now go now"),
        ("Go now go\n\nnow", "Go now"),
        ("Go by tomorow\ncan you help?", "Go by Monday. Can you stay by Tuesday. Can you help?"),
        ("Red\napple and green\npear", "Green pear and red apple"),
        ("First\n\nSecond line", "First Second\nline"),
        ("First line", "First\nline"),
        ("First\r\nNext", "First\nNext"),
        ("Hi 👋 everyone.\n\nPlease come", "Hi everyone. Please come"),
        ("Hi 👋\n\nPlease come", "Hi Please come"),
        ("Done 1️⃣", "Done 1"),
    ] {
        let altered = localClient { _ in (after, []) }
        await #expect(throws: ProviderError.unsafeReply(after, .layout)) {
            try await altered.correct(before, settings: appleSettings(), key: "")
        }
    }
    // The break comes back, then the changed number is caught.
    for (before, after) in [
        ("Meet at 5.\n\nBring tea.", "Meet at 6. Bring tea."),
        ("Meet at 5 today.\n\nBring tea.", "Meet at 6 today. Bring tea."),
    ] {
        let altered = localClient { _ in (after, []) }
        await #expect(throws: ProviderError.unsafeReply(after, .tokens)) {
            try await altered.correct(before, settings: appleSettings(), key: "")
        }
    }
}

@Test func appleValidatesInputsBeforeGeneration() async {
    let client = localClient { _ in
        Issue.record("Invalid text reached the model")
        throw ProviderError.unusableReply
    }
    await #expect(throws: ProviderError.emptyText) {
        try await client.correct("  \n", settings: appleSettings(), key: "")
    }
    await #expect(throws: ProviderError.tooLong(4001)) {
        try await client.correct(String(repeating: "a", count: 4001), settings: appleSettings(), key: "")
    }
}

@Test func applePrewarmsWithInstructionsOnlyWhenAvailable() async {
    let warmed = Mutex<[String]>([])
    for issue in [nil, AppleModelIssue.notReady] {
        var apple = AppleProofreader(availability: { issue }) { _, _ in
            Issue.record("Prewarming must not generate")
            throw ProviderError.unusableReply
        }
        apple.warm = { rules in warmed.withLock { $0.append(rules) } }
        await apple.prewarm(rules: appleSettings().learningPrompt).value
    }
    #expect(warmed.withLock { $0 } == [appleSettings().learningPrompt])
}

private final class FakeSession: Sendable {
    let rules: String
    let warmed = Mutex(0)
    init(_ rules: String) { self.rules = rules }
}

@Test func prewarmedSessionIsHandedToOneMatchingFix() {
    let slot = PrewarmedSession<FakeSession>()
    let made = Mutex(0)
    func prewarm(_ rules: String) {
        slot.prewarm(rules: rules, make: { made.withLock { $0 += 1 }; return FakeSession($0) }) { session in
            session.warmed.withLock { $0 += 1 }
        }
    }
    prewarm("rules")
    prewarm("rules")
    // A second tap before any fix warms the same unused session again.
    #expect(made.withLock { $0 } == 1)
    let session = slot.take(rules: "rules")
    #expect(session?.rules == "rules")
    #expect(session?.warmed.withLock { $0 } == 2)
    // Never handed to a second fix.
    #expect(slot.take(rules: "rules") == nil)

    // Known words or a literal tag change the rules. The fix makes its own session and the slot empties.
    prewarm("rules")
    #expect(slot.take(rules: "rules\n\nKnown words: Typeee") == nil)
    #expect(slot.take(rules: "rules") == nil)

    // New rules replace an unused session for old rules.
    prewarm("old")
    prewarm("new")
    #expect(made.withLock { $0 } == 4)
    #expect(slot.take(rules: "new")?.rules == "new")
}

@Test func prewarmedSessionExpires() {
    let slot = PrewarmedSession<FakeSession>(lifetime: .zero)
    slot.prewarm(rules: "rules", make: FakeSession.init) { _ in }
    #expect(slot.take(rules: "rules") == nil)
}

@Test func appleAvailabilityAndFailureNeverFallBack() async {
    #expect(AppleProofreader.issue(for: .available) == nil)
    #expect(AppleProofreader.issue(for: .unavailable(.deviceNotEligible)) == .unsupported)
    #expect(AppleProofreader.issue(for: .unavailable(.appleIntelligenceNotEnabled)) == .disabled)
    #expect(AppleProofreader.issue(for: .unavailable(.modelNotReady)) == .notReady)
    for issue in [AppleModelIssue.unsupported, .disabled, .notReady, .unavailable] {
        let unavailable = localClient(availability: { issue }) { _ in
            Issue.record("Must not generate when unavailable")
            throw ProviderError.unusableReply
        }
        await #expect(throws: ProviderError.onDevice(issue)) {
            try await unavailable.correct("teh", settings: appleSettings(), key: "")
        }
    }
    let failure = localClient { _ in throw NSError(domain: "private-input", code: 1) }
    await #expect(throws: ProviderError.onDevice(.failed)) {
        try await failure.correct("private-input", settings: appleSettings(), key: "")
    }
}

@Test func appleRechecksAvailabilityAfterFailureAndOnNextRequest() async throws {
    let issue = Mutex<AppleModelIssue?>(nil)
    let client = localClient(availability: { issue.withLock { $0 } }) { input in
        if input.text == "first" {
            issue.withLock { $0 = .notReady }
            throw NSError(domain: "private-input", code: 1)
        }
        return ("Second", [])
    }
    await #expect(throws: ProviderError.onDevice(.notReady)) {
        try await client.correct("first", settings: appleSettings(), key: "")
    }
    await #expect(throws: ProviderError.onDevice(.notReady)) {
        try await client.correct("second", settings: appleSettings(), key: "")
    }
    issue.withLock { $0 = nil }
    #expect(try await client.correct("second", settings: appleSettings(), key: "") == "Second")
}

@Test func applePreviewUsesSnapshotsButOnlyCommitsTheCollectedResult() async throws {
    let previews = Mutex<[String]>([])
    let (started, signal) = AsyncStream<Void>.makeStream()
    let apple = AppleProofreader(timeout: .seconds(2), availability: { nil }) { input, emit in
        #expect(input.learning)
        let emit = try #require(emit)
        emit("Ask")
        // Require a visible snapshot before more data is available.
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        emit("Ask Typeee")
        emit("Ask Typeee")
        return ("<text>Ask Typeee.</text>", ["Typeee"])
    }
    let client = ProviderClient(apple: apple) { _ in
        Issue.record("Preview must never reach the HTTP transport")
        throw ProviderError.network
    }
    let output = try await client.proofread("ask Typeee", settings: appleSettings(), key: "", knownWords: []) { snapshot in
        previews.withLock { $0.append(snapshot) }
        signal.yield()
    }
    #expect(previews.withLock { $0 } == ["Ask", "Ask Typeee"])
    #expect(output.text == "Ask Typeee.")
    #expect(output.terms == ["Typeee"])
}

@Test func applePreviewAcceptsNoPartialsAndStillChecksTheFinalText() async throws {
    let input = try appleSettings().input("see you at 5", knownWords: [], learning: false)
    let requests = Mutex(0)
    let apple = AppleProofreader(availability: { nil }) { _, emit in
        let attempt = requests.withLock {
            $0 += 1
            return $0
        }
        if attempt == 1 { return ("See you at 5.", []) }
        emit?("See you at 5.")
        return ("See you at 6.", [])
    }
    let output = try await apple.correct(input) { _ in Issue.record("No partials were sent") }
    #expect(output.text == "See you at 5.")
    await #expect(throws: ProviderError.unsafeReply("See you at 6.", .tokens)) {
        try await apple.correct(input) { _ in }
    }
    #expect(requests.withLock { $0 } == 2)
}

@Test(arguments: [true, false])
func applePreviewStopsAfterCancellationOrTimeout(cancel: Bool) async throws {
    let input = try appleSettings().input("teh", knownWords: [], learning: false)
    let late = Mutex<AppleProofreader.Preview?>(nil)
    let previews = Mutex<[String]>([])
    let (started, signal) = AsyncStream<Void>.makeStream()
    let apple = AppleProofreader(timeout: cancel ? .seconds(2) : .milliseconds(80), availability: { nil }) { _, emit in
        late.withLock { $0 = emit }
        emit?("Th")
        try await Task.sleep(for: .seconds(5))
        return ("The", [])
    }
    let task = Task {
        defer { signal.finish() }
        return try await apple.correct(input) { snapshot in
            previews.withLock { $0.append(snapshot) }
            signal.yield()
        }
    }
    var iterator = started.makeAsyncIterator()
    await iterator.next()
    if cancel {
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    } else {
        await #expect(throws: ProviderError.timeout) { try await task.value }
    }
    let emit = try #require(late.withLock { $0 })
    emit("late")
    #expect(previews.withLock { $0 } == ["Th"])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TYPEEE_TEST_APPLE_STREAM"] == "1"))
func appleLiveStreamingTiming() async {
    let samples = [
        ("sentence", false, "can you send me teh updated notes before lunch tomorrow?"),
        ("paragraph", true, """
            thanks for sending teh notes from our meeting yesterday. i looked through them this morning and added a \
            few comments about the next steps. could you check whether the meeting room is still available for \
            friday afternoon? if it is, we can meet there and decide which changes to make before the weekend.
            """),
    ]
    for (label, learning, sample) in samples {
        do {
            let input = try appleSettings().input(sample, knownWords: [], learning: learning)
            let timing = Mutex<(first: Duration?, count: Int)>((nil, 0))
            let start = ContinuousClock.now
            _ = try await AppleProofreader().correct(input) { snapshot in
                guard snapshot.contains(where: \.isLetter) else { return }
                timing.withLock {
                    if $0.first == nil { $0.first = start.duration(to: .now) }
                    $0.count += 1
                }
            }
            let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
            let (first, count) = timing.withLock { $0 }
            let initial = first.map { String(Int($0 / .milliseconds(1))) } ?? "none"
            print("Apple \(label) first_ms=\(initial) final_ms=\(elapsed) snapshots=\(count)")
            #expect(count > 0)
        } catch {
            // Even a failed benchmark should never print a prompt or a response.
            Issue.record("Apple streaming benchmark failed for \(label)")
        }
    }
}

@Test func appleCancellationAndTimeoutNeverReturnAReplacement() async {
    let client = localClient(timeout: .milliseconds(30)) { _ in
        try await Task.sleep(for: .seconds(10))
        return ("late", [])
    }
    await #expect(throws: ProviderError.timeout) {
        try await client.correct("teh", settings: appleSettings(), key: "")
    }
    let task = Task { try await client.correct("teh", settings: appleSettings(), key: "") }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test(arguments: [true, false])
func appleStopsWaitingEvenIfGenerationIgnoresCancellation(cancel: Bool) async throws {
    // A system request may finish long after we cancel it. Awaiting a separate task
    // deliberately ignores cancellation of the caller, unlike a normal Task.sleep.
    let slow = Task { try await Task.sleep(for: .seconds(2)) }
    defer { slow.cancel() }
    let (started, signal) = AsyncStream<Void>.makeStream()
    let client = localClient(timeout: cancel ? .seconds(10) : .milliseconds(50)) { input in
        if input.text == "first" {
            signal.yield()
            try await slow.value
            return ("late", [])
        }
        return ("Second", [])
    }
    let start = ContinuousClock.now
    let request = Task { try await client.correct("first", settings: appleSettings(), key: "") }
    if cancel {
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
    } else {
        await #expect(throws: ProviderError.timeout) { try await request.value }
    }
    #expect(start.duration(to: .now) < .seconds(1))
    #expect(try await client.correct("second", settings: appleSettings(), key: "") == "Second")
}
