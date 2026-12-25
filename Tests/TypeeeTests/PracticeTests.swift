import AppKit
import Testing
import TypeeeCore
@testable import Typeee

@MainActor
private final class PracticeWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

private struct TestCredentials: CredentialStore {
    func read(_ identity: String) throws -> String {
        #expect(identity != Preset.foundationModels.defaults.identity)
        #expect(identity != Preset.codex.defaults.identity)
        #expect(identity != Preset.claudeCode.defaults.identity)
        return ""
    }
    func save(_ key: String, for identity: String) throws { Issue.record("Practice must never store a credential") }
}

@MainActor
private final class TestHUD: FixHUD {
    var onHover: ((Bool) -> Void)?
    var onAction: (() -> Void)?
    var containsMouse = false
    var triggerName = ""
    var learned: String?
    var state: HUD.State?
    var near: NSRect?
    var below: NSRect?
    func show(_ state: HUD.State, near: NSRect?, below: NSRect?) {
        self.state = state
        self.near = near
        self.below = below
    }
    func hide() { state = nil }
}

@MainActor
struct PracticeTests {
    @Test func providerLabelsFollowTheirActualEndpoint() {
        var storage = Preset.openRouter.defaults
        #expect(Preset.resolve(storage) == .openRouter)
        storage.baseURL = "https://example.org/v1"
        #expect(Preset.resolve(storage) == .custom)
        #expect(Preset.resolve(Preset.bedrock.defaults) == .bedrock)
    }

    @Test func dictionaryDefaultsAndOptOut() throws {
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        #expect(model.dictionaryEnabled)
        #expect(!model.learning)
        model.learning = true
        model.dictionaryEnabled = false
        #expect(!model.learning)
        let reopened = AppModel(preferences: preferences, credentials: TestCredentials())
        #expect(!reopened.learning)
        #expect(!reopened.dictionaryEnabled)
    }

    @Test(arguments: [Preset.foundationModels, .codex, .claudeCode])
    func keylessProviderPersistsWithoutSavingAnAPIKey(_ preset: Preset) throws {
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.stage = .provider
        var settings = preset.defaults
        #expect(settings.baseURL.isEmpty && settings.model.isEmpty && settings.extraJSON.isEmpty)
        #expect(preset.keyPage == nil)
        if settings.kind.cli != nil { settings.model = "example-model" }
        settings.instructions = "Use British spelling."
        #expect(throws: ProviderError.invalidURL) {
            try model.connect(settings, preset: .custom, key: "")
        }
        try model.connect(settings, preset: preset, key: "")
        #expect(model.stage == .practice)
        let reopened = AppModel(preferences: preferences, credentials: TestCredentials())
        #expect(reopened.preset == preset)
        #expect(reopened.provider == settings)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TYPEEE_TEST_CLI"] == "1"),
          arguments: [Preset.codex, .claudeCode])
    func liveCLIProviderTest(_ preset: Preset) async throws {
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        let reply = try await model.test(preset.defaults, preset: preset, key: "")
        print("\(preset.rawValue) · \(reply.sample) · \(reply.time) · \(reply.speed.rawValue)")
        #expect(!reply.sample.isEmpty)
        #expect(reply.elapsed > .zero)
        #expect(model.preset == .openAI)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TYPEEE_TEST_APPLE_MODEL"] == "1"))
    func liveAppleProviderTest() async throws {
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        let original = model.provider
        let settings = Preset.foundationModels.defaults
        let client = ProviderClient()
        for _ in 0..<3 {
            let sample = try await model.test(settings, preset: .foundationModels, key: "")
            #expect(!sample.sample.isEmpty)
            #expect(sample.elapsed > .zero)
            let question = "Are you free tomorrow? 😊"
            #expect(try await client.correct(question, settings: settings, key: "") == question)
            let learned = try await client.proofread(
                "  Please send teh file to @alex at 5:30.\n", settings: settings, key: "", knownWords: []
            )
            #expect(learned.text == "  Please send the file to @alex at 5:30.\n")
        }
        #expect(model.provider == original)
    }

    enum PreviewOutcome: CaseIterable { case success, interrupt, invalidReply, userTyping }

    @Test(arguments: PreviewOutcome.allCases)
    func streamingUpdatesOnlyTheSelectionAndProtectsSubsequentTyping(outcome: PreviewOutcome) async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.preset = .foundationModels
        model.provider = Preset.foundationModels.defaults
        model.stage = .practice
        model.access = .working
        let window = PracticeWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 80),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "Try teh example 👋🏾"
        #expect(window.makeFirstResponder(field))
        let original = NSRange(location: 4, length: 11)
        field.setSelectedRange(original)
        model.practiceView = field

        let hud = TestHUD()
        let (gate, release) = AsyncStream<Void>.makeStream()
        var late: FixController.Preview?
        var requests = 0
        let flow = FixController(model: model, hud: hud) { text, _, _, _, _, preview in
            requests += 1
            #expect(text == "teh example")
            late = preview
            preview?("the exam")
            for await _ in gate { break }
            if outcome == .invalidReply { throw ProviderError.unusableReply }
            return ("the example", [])
        }
        defer { release.finish(); flow.interrupt(silent: true) }
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        flow.activityLog = ReplacementLog(directory: directory)
        #endif
        flow.trigger()
        let until = ContinuousClock.now + .seconds(3)
        // Only “the exam” has arrived. The untouched suffix and the surrounding field
        // must remain in place while the request is still suspended.
        let partial = "Try the example 👋🏾"
        while model.working && field.string != partial && .now < until { await Task.yield() }
        try #require(field.string == partial)
        #expect(model.working)
        guard case .working = hud.state else { Issue.record("Expected the working indicator"); return }
        // Moving the HUD out of the way is not a click in the editor.
        hud.containsMouse = true
        flow.interrupt(mouse: true)
        hud.containsMouse = false
        #expect(model.working && field.string == partial)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        #expect(!flow.activityLog.hasFile)
        #endif
        switch outcome {
        case .userTyping:
            // The host can process the key before the passive listener reports it.
            field.insertText("!", replacementRange: NSRange(location: NSMaxRange(original), length: 0))
            try #require(field.string == "Try the example! 👋🏾")
            flow.interrupt()
        case .interrupt:
            flow.interrupt()
        case .success, .invalidReply:
            break
        }
        release.finish()
        while model.working && .now < until { await Task.yield() }
        try #require(!model.working)
        late?("stale preview ")
        await Task.yield()
        #expect(requests == 1)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let samples = try flow.activityLog.entries()
        if outcome != .success {
            #expect(samples.allSatisfy { $0.original == nil && $0.corrected == nil })
        } else {
            try #require(samples.count == 1)
            #expect(samples[0].original == "teh example")
            #expect(samples[0].corrected == "the example")
            #expect(samples[0].outcome == .applied)
            #expect(samples[0].provider == Preset.foundationModels.rawValue)
            #expect(samples[0].steps.contains { $0.contains(WriteTrace.Step.requesting.rawValue + " inputUTF16=11 hints=0") })
        }
        #endif
        switch outcome {
        case .userTyping:
            #expect(field.string == "Try the example! 👋🏾")
            #expect(field.selectedRange() == NSRange(location: NSMaxRange(original) + 1, length: 0))
            #expect(!model.complete)
        case .interrupt, .invalidReply:
            #expect(field.string == "Try teh example 👋🏾")
            #expect(field.selectedRange() == original)
            #expect(!model.complete)
        case .success:
            #expect(field.string == "Try the example 👋🏾")
            #expect(model.complete)
            guard case .fixed = hud.state else { Issue.record("No Undo offer"); return }
            flow.trigger()
            while model.working && .now < until { await Task.yield() }
            try #require(!model.working)
            #expect(field.string == "Try teh example 👋🏾")
            #expect(requests == 1)
            guard case .notice("Original restored") = hud.state else { Issue.record("No undo confirmation"); return }
            #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
            #expect(try flow.activityLog.entries().filter { $0.original != nil }.count == 1)
            #endif
        }
    }

    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
    enum RejectedBy: CaseIterable { case provider, stars, readOnlyField }

    /// A run of rejections must point at one check, and a fix that never reached the field
    /// must not look like one that may have. The log keeps the suggestion either way.
    @Test(arguments: RejectedBy.allCases)
    func unappliedFixesLogWhatStoppedThem(_ rejectedBy: RejectedBy) async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.preset = .foundationModels
        model.provider = Preset.foundationModels.defaults
        model.stage = .practice
        model.access = .working
        let window = PracticeWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 80),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "teh 2* deal"
        field.isEditable = rejectedBy != .readOnlyField
        #expect(window.makeFirstResponder(field))
        model.practiceView = field
        let suggestion = switch rejectedBy {
        case .provider: "The 3* deal"
        case .stars: "The 2 deal"
        case .readOnlyField: "The 2* deal"
        }
        let flow = FixController(model: model, hud: TestHUD()) { text, _, _, _, _, _ in
            #expect(text == "teh 2* deal")
            if rejectedBy == .provider { throw ProviderError.unsafeReply(suggestion, .tokens) }
            return (suggestion, [])
        }
        defer { flow.interrupt(silent: true) }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        flow.activityLog = ReplacementLog(directory: directory)
        flow.trigger()
        let until = ContinuousClock.now + .seconds(3)
        while model.working && .now < until { await Task.yield() }
        try #require(!model.working)
        #expect(field.string == "teh 2* deal")
        let row = try #require(try flow.activityLog.entries().first)
        #expect(row.original == "teh 2* deal" && row.corrected == suggestion)
        switch rejectedBy {
        case .provider, .stars:
            #expect(row.outcome == .rejected)
            let check = rejectedBy == .provider ? "tokens" : "stars"
            #expect(row.steps.contains { $0.contains("reason=unsafe guard=\(check)") })
        case .readOnlyField:
            #expect(row.outcome == .failed)
            #expect(row.steps.contains { $0.contains(WriteTrace.Step.rejected.rawValue) })
        }
    }
    #endif

    /// Running out of time while words are already changing puts the text back and says so.
    /// It used to say "Cancelled", as if the user had stopped it.
    @Test func timingOutPartwayRestoresTheTextAndSaysSo() async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.preset = .foundationModels
        model.provider = Preset.foundationModels.defaults
        model.stage = .practice
        model.access = .working
        let window = PracticeWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 80),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "teh example with teh typo"
        #expect(window.makeFirstResponder(field))
        model.practiceView = field

        let hud = TestHUD()
        let limit = Duration.milliseconds(600)
        var partial = ""
        let flow = FixController(model: model, hud: hud) { _, _, _, _, _, preview in
            preview?("the example wi")
            try await Task.sleep(for: limit / 2)
            partial = field.string
            try await Task.sleep(for: limit)
            // The model is still writing after the deadline, so the next live edit is refused.
            preview?("the example with the ty")
            try await Task.sleep(for: .milliseconds(200))
            return ("the example with the typo", [])
        }
        flow.replyLimit = { _, text in
            #expect(text == "teh example with teh typo")
            return limit
        }
        defer { flow.interrupt(silent: true) }
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        flow.activityLog = ReplacementLog(directory: directory)
        #endif
        flow.trigger()
        let until = ContinuousClock.now + .seconds(5)
        while model.working && .now < until { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.working)
        #expect(partial == "the example with teh typo")
        #expect(field.string == "teh example with teh typo")
        guard case .failed("Timed out", _, _) = hud.state else {
            Issue.record("Expected a timeout, got \(hud.state)")
            return
        }
    }

    @Test func firstTapPreparesOnlyWhenASecondWouldStartAFix() async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.provider = Preset.foundationModels.defaults
        let window = PracticeWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 80),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "teh example"
        #expect(window.makeFirstResponder(field))
        model.practiceView = field
        var prepared: [Bool] = []
        let hud = TestHUD()
        let flow = FixController(model: model, hud: hud, request: { _, _, _, _, _, _ in ("the example", []) },
                                 prewarm: { settings, learning in
            #expect(settings == model.provider)
            prepared.append(learning)
        })
        defer { flow.interrupt(silent: true) }

        flow.prepare()
        model.access = .working
        flow.prepare()
        #expect(prepared.isEmpty, "Setup isn't ready for a fix")
        model.stage = .practice
        model.learning = true
        model.paused = true
        flow.prepare()
        #expect(prepared.isEmpty)
        model.paused = false
        flow.prepare()
        #expect(prepared == [false], "Practice never learns names")
        #expect(hud.state == nil && field.string == "teh example")

        flow.trigger()
        flow.prepare()
        let until = ContinuousClock.now + .seconds(3)
        while model.working && .now < until { await Task.yield() }
        try #require(!model.working)
        guard case .fixed = hud.state else { Issue.record("No Undo offer"); return }
        flow.prepare()
        #expect(prepared.count == 1, "A fix is running, or a second tap would undo")
        flow.interrupt(silent: true)
        model.stage = .settings
        flow.prepare()
        #expect(prepared == [false, true])
    }

    @Test func cancelledShowsOnTheScreenOfTheFix() async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.provider = Preset.foundationModels.defaults
        model.access = .working
        model.stage = .practice
        let window = PracticeWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 80),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "teh example"
        #expect(window.makeFirstResponder(field))
        model.practiceView = field
        let hud = TestHUD()
        var sent = false
        let flow = FixController(model: model, hud: hud, request: { _, _, _, _, _, _ in
            sent = true
            try await Task.sleep(for: .seconds(10))
            return ("the example", [])
        })
        defer { flow.interrupt(silent: true) }
        flow.trigger()
        let until = ContinuousClock.now + .seconds(3)
        while !sent && .now < until { await Task.yield() }
        try #require(sent && model.working)
        flow.interrupt()
        guard case .notice("Cancelled") = hud.state else { Issue.record("No cancellation notice"); return }
        #expect(hud.near == window.frame)
    }

    @Test func recoveryItemStillWorksAfterItsStatusExpires() async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.menuBarOnly = true
        model.access = .working
        model.stage = .practice
        let window = PracticeWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 80),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "teh example"
        #expect(window.makeFirstResponder(field))
        model.practiceView = field
        let flow = FixController(model: model, hud: TestHUD(), request: { _, _, _, _, _, _ in
            throw ProviderError.unauthorized
        })
        var opened = 0
        flow.showSettings = { opened += 1 }
        flow.trigger()
        let until = ContinuousClock.now + .seconds(2)
        while model.working && .now < until { await Task.yield() }
        guard case .failed(_, let title?, _) = flow.menuStatus else { Issue.record("No recovery offer"); return }

        let menu = NSMenu()
        menu.addItem(flow.recoveryItem(title))
        flow.interrupt(silent: true)
        #expect(flow.menuStatus == nil, "The status expired while the menu stayed open")
        menu.update()
        #expect(menu.items[0].title == title && menu.items[0].isEnabled)
        menu.performActionForItem(at: 0)
        #expect(opened == 1)
        // A newer fix owns the status. An old menu must not disturb it.
        model.working = true
        menu.performActionForItem(at: 0)
        #expect(opened == 1)
        model.working = false
    }

    @Test(arguments: [Preset.openAI, .foundationModels, .codex, .claudeCode], [false, true])
    func fullPracticeAndSecondTapUndo(_ preset: Preset, menuBarOnly: Bool) async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        #expect(!model.menuBarOnly)
        model.menuBarOnly = menuBarOnly
        #expect(AppModel(preferences: preferences, credentials: TestCredentials()).menuBarOnly == menuBarOnly)
        model.preset = preset
        model.provider = preset.defaults
        model.stage = .practice
        model.access = .working
        let hud = TestHUD()
        var requests = 0
        let flow = FixController(model: model, hud: hud) { text, settings, key, _, _, _ in
            #expect(settings.kind == preset.defaults.kind)
            #expect(key.isEmpty)
            #expect(text == "teh")
            if menuBarOnly { #expect(hud.state == nil) }
            else { #expect(hud.state != nil) }
            requests += 1
            return ("the", [])
        }
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        flow.activityLog = ReplacementLog(directory: directory)
        #endif
        var openedSetup = false
        flow.showSettings = { openedSetup = true }
        flow.trigger()
        #expect(openedSetup)
        #expect(requests == 0)

        let window = PracticeWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 80),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "Try teh example 👋🏾"
        #expect(window.makeFirstResponder(field))
        field.setSelectedRange(NSRange(location: 4, length: 3))
        model.practiceView = field
        flow.trigger()
        if menuBarOnly {
            guard case .working = flow.menuStatus else { Issue.record("Missing menu progress"); return }
        }
        flow.trigger()
        let until = ContinuousClock.now + .seconds(2)
        while model.working && .now < until { await Task.yield() }
        #expect(requests == 1)
        #expect(model.complete)
        #expect(model.stage == .finished)
        #expect(field.string == "Try the example 👋🏾")
        #expect(field.selectedRange() == NSRange(location: 7, length: 0))
        #expect((hud.state == nil) == menuBarOnly)
        guard case .fixed = (menuBarOnly ? flow.menuStatus : hud.state) else { Issue.record("No Undo offer"); return }
        flow.trigger()
        while model.working && .now < until { await Task.yield() }
        #expect(field.string == "Try teh example 👋🏾")
        #expect(requests == 1)
        guard case .notice("Original restored") = (menuBarOnly ? flow.menuStatus : hud.state) else { Issue.record("No undo confirmation"); return }
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let samples = try flow.activityLog.entries()
        try #require(samples.count == 2)
        #expect(samples[0].event == "fix" && samples[1].event == "undo")
        #expect(samples[1].fixID == samples[0].id)
        #expect(samples[0].steps.contains { $0.contains(WriteTrace.Step.accepted.rawValue) })
        #expect(samples[1].outcome == .restored && samples[1].original == nil)
        #expect(samples[0].original == "teh")
        #expect(samples[0].corrected == "the")
        #expect(samples[0].outcome == .applied)
        #expect(samples[0].provider == preset.rawValue)
        #endif
        flow.interrupt(silent: true)
        #expect(flow.menuStatus == nil)
    }

    @Test func unchangedPracticeReplyCompletesSetupAndAnchorsHUDBelowWindow() async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.preset = .foundationModels
        model.provider = Preset.foundationModels.defaults
        model.stage = .practice
        model.access = .working
        let window = PracticeWindow(contentRect: NSRect(x: 200, y: 300, width: 480, height: 460),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "Already clean sentence."
        #expect(window.makeFirstResponder(field))
        model.practiceView = field
        let hud = TestHUD()
        let flow = FixController(model: model, hud: hud) { text, _, _, _, _, _ in (text, []) }
        defer { flow.interrupt(silent: true) }
        flow.trigger()
        let until = ContinuousClock.now + .seconds(3)
        while model.working && .now < until { await Task.yield() }
        try #require(!model.working)
        #expect(model.complete)
        #expect(model.stage == .finished)
        #expect(hud.below == window.frame)
        guard case .unchanged = hud.state else { Issue.record("Expected unchanged HUD, got \(String(describing: hud.state))"); return }
    }

    @Test func failureShowsShortReasonAndKeepsCopyRecoveryForMenuBar() async throws {
        _ = NSApplication.shared
        let name = "TypeeeTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: preferences, credentials: TestCredentials())
        model.preset = .openAI
        model.provider = Preset.openAI.defaults
        model.stage = .practice
        model.access = .working
        let window = PracticeWindow(contentRect: NSRect(x: 100, y: 200, width: 350, height: 80),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView = field
        field.string = "teh example"
        #expect(window.makeFirstResponder(field))
        model.practiceView = field

        // Auth failure reports short visible reason + full detail.
        let authHUD = TestHUD()
        let authFlow = FixController(model: model, hud: authHUD) { _, _, _, _, _, _ in
            throw ProviderError.unauthorized
        }
        defer { authFlow.interrupt(silent: true) }
        authFlow.trigger()
        let until = ContinuousClock.now + .seconds(3)
        while model.working && .now < until { await Task.yield() }
        guard case .failed("Key rejected", "Check API Key", detail: "The API key was rejected.") = authHUD.state else {
            Issue.record("Unexpected auth HUD state: \(String(describing: authHUD.state))")
            return
        }

        // Unsafe reply keeps a menu bar Copy Fix recovery even when HUD is enabled,
        // and hovering pauses expiry for non-undo action HUDs.
        let copyHUD = TestHUD()
        let copyFlow = FixController(model: model, hud: copyHUD) { _, _, _, _, _, _ in
            throw ProviderError.unsafeReply("The example", .words)
        }
        defer { copyFlow.interrupt(silent: true) }
        copyFlow.trigger()
        let untilCopy = ContinuousClock.now + .seconds(3)
        while model.working && .now < untilCopy { await Task.yield() }
        guard case .notApplied("Not applied", "Copy Fix", detail: let detail?) = copyHUD.state else {
            Issue.record("Unexpected copy HUD state: \(String(describing: copyHUD.state))")
            return
        }
        #expect(detail.contains("looked wrong"))
        let saved = try #require(copyFlow.recovery)
        #expect(saved.reason == "Not applied" && saved.button == "Copy Fix")
        // Hovering an action HUD pauses dismissal; leaving resumes without dropping recovery.
        copyHUD.onHover?(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(copyHUD.state != nil)
        copyHUD.onHover?(false)
        // Silent interrupt (pause/lock/quit) clears stored recovery text for privacy.
        copyFlow.interrupt(silent: true)
        #expect(copyFlow.recovery == nil)
    }
}

