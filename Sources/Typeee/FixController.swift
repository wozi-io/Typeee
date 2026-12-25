import AppKit
import TypeeeCore

@MainActor
protocol FixHUD: AnyObject {
    var onHover: ((Bool) -> Void)? { get set }
    var onAction: (() -> Void)? { get set }
    var containsMouse: Bool { get }
    var triggerName: String { get set }
    var learned: String? { get set }
    func show(_ state: HUD.State, near: NSRect?, below: NSRect?)
    func hide()
}

extension FixHUD {
    func show(_ state: HUD.State, near: NSRect?) { show(state, near: near, below: nil) }
}

extension HUD: FixHUD {}

@MainActor
final class FixController {
    typealias Preview = @Sendable (String) -> Void
    typealias Request = @MainActor (String, ProviderSettings, String, [String], Bool, Preview?) async throws -> (String, [String])
    @MainActor private struct Undo {
        let original: String
        let destination: Target
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let fixID = WriteTrace.current?.entry.id
        #endif
    }
    private let model: AppModel
    private let editor = AccessibilityEditor()
    private let hud: any FixHUD
    private let request: Request
    private let prewarm: @MainActor (ProviderSettings, Bool) -> Void
    /// How long a fix waits for its reply. Tests shorten it.
    var replyLimit: (ProviderKind, String) -> Duration = { $0.replyTimeout(for: $1) }
    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
    var activityLog = ReplacementLog.shared
    #endif
    private var task: Task<Void, Never>?
    private var activeStream: InlineCorrection?
    private var expiry: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private var remaining: Duration = .zero
    /// Kept in the menu bar even after the 8-second HUD closes so text can still be recovered.
    struct Recovery {
        let reason: String
        let detail: String
        let button: String
        let perform: () -> Void
    }
    private var hovered = false
    private var undo: Undo?
    private var frame: NSRect?
    private var anchorBelow: NSRect?
    private var pendingWords: Vocabulary?
    private var action: (() -> Void)?
    var showSettings: (() -> Void)?
    private(set) var menuStatus: HUD.State?
    private(set) var recovery: Recovery?
    var statusChanged: (() -> Void)?

    private var usesDictionary: Bool { model.dictionaryEnabled && model.stage != .practice }
    private var learns: Bool { usesDictionary && model.learning }

    init(model: AppModel, hud: any FixHUD = HUD(), request: @escaping Request = FixController.send,
         prewarm: @escaping @MainActor (ProviderSettings, Bool) -> Void = {
             ProviderClient().prewarm(settings: $0, learning: $1)
         }) {
        self.model = model
        self.hud = hud
        self.request = request
        self.prewarm = prewarm
        hud.onHover = { [weak self] over in self?.hover(over) }
        hud.onAction = { [weak self] in self?.action?() }
    }

    static func send(_ text: String, _ settings: ProviderSettings, _ key: String, _ hints: [String],
                     _ automatic: Bool, _ preview: Preview?) async throws -> (String, [String]) {
        let provider = ProviderClient()
        if automatic {
            return try await provider.proofread(text, settings: settings, key: key, knownWords: hints, preview: preview)
        }
        return (try await provider.correct(text, settings: settings, key: key, knownWords: hints, preview: preview), [])
    }

    func interrupt(mouse: Bool = false, silent: Bool = false, focusChanged: Bool = false) {
        if silent {
            pendingWords = nil
            recovery = nil
        }
        // Pressing or dragging the HUD doesn't touch the app being edited.
        if mouse && hud.containsMouse { return }
        if model.working {
            WriteTrace.event(silent ? .interrupted : focusChanged ? .interruptFocus : mouse ? .interruptClick : .interruptKey)
            if let stream = activeStream, stream.needsRecovery {
                stream.interrupt(silent: silent)
                task?.cancel()
                return
            }
            clear()
            if !silent { show(.notice("Cancelled"), for: .milliseconds(1500)) }
        } else if undo != nil || silent { clear() }
    }

    private func track(_ step: WriteTrace.Step, _ operation: @MainActor () async -> Void) async {
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        await activityLog.capture(step, operation)
        #else
        await operation()
        #endif
    }

    /// macOS starts unloading the on-device model seconds after a fix. Reload it between
    /// the two taps, only when a second tap would start a new fix. Reads no text.
    func prepare() {
        guard !model.paused, !model.working, undo == nil, !KeyListener.secure, model.access == .working,
              model.complete || model.stage == .practice else { return }
        prewarm(model.provider, learns)
    }

    func trigger() {
        guard !model.paused, !model.working, !KeyListener.secure else {
            WriteTrace.event(.ignored)
            return
        }
        if let undo { restore(undo); return }
        let front = NSWorkspace.shared.frontmostApplication
        let host = EditorHost(front?.bundleIdentifier ?? "")
        recovery = nil
        clear()
        guard model.access == .working else {
            WriteTrace.event(.permissionMissing)
            showSettings?()
            return
        }
        if !model.complete {
            guard model.stage == .practice, let field = model.practiceView,
                  let window = field.window, window.isKeyWindow, window.firstResponder === field else {
                showSettings?()
                return
            }
        }
        let readDeadline = ContinuousClock.now + .milliseconds(500)
        // Know the active screen before reading the field, which can be slow or fail.
        frame = front.flatMap { ForegroundApplication.windowFrame(of: $0.processIdentifier) }
        model.working = true
        if model.menuBarOnly {
            menuStatus = .working
            statusChanged?()
        }
        hud.triggerName = model.trigger.rawValue
        task = Task { [self] in
            await track(.fix) { [self] in
                WriteTrace.detail(.focusHost, .host(host))
                #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                WriteTrace.current?.entry.app = front?.bundleIdentifier
                #endif
                await performFix(front: front, readDeadline: readDeadline)
            }
        }
    }

    private func performFix(front: NSRunningApplication?, readDeadline: ContinuousClock.Instant) async {
            guard !Task.isCancelled else { return }
            #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
            var record: ((String, ReplacementLog.Outcome) -> Void)?
            #endif
            var transaction: InlineCorrection?
            var expires: ContinuousClock.Instant?
            var awake: NSObjectProtocol?
            defer {
                if activeStream === transaction { activeStream = nil }
                if let awake { ProcessInfo.processInfo.endActivity(awake) }
            }
            do {
                let target: Target
                var waited = false
                if model.stage == .practice {
                    guard let practice = model.practiceView else { throw EditorError.unfocused }
                    WriteTrace.note(.internalPractice)
                    target = try Target.practice(practice)
                    anchorBelow = target.frame
                } else {
                    anchorBelow = nil
                    guard let front else {
                        WriteTrace.note(.focusMissingApp)
                        throw EditorError.unfocused
                    }
                    guard let triggerPID = ForegroundApplication.pid(of: front, trace: true) else {
                        WriteTrace.note(.focusMismatch)
                        throw EditorError.cancelled
                    }
                    guard triggerPID != ProcessInfo.processInfo.processIdentifier else {
                        WriteTrace.note(.focusSelf)
                        throw EditorError.unfocused
                    }
                    let captured = try await editor.capture(in: triggerPID, until: readDeadline, requestText: { [self] in
                        guard let ready = ElectronText.request(from: front, pid: triggerPID) else { return nil }
                        waited = true
                        if !model.menuBarOnly { hud.show(.working, near: frame, below: anchorBelow) }
                        return ready
                    })
                    target = .external(captured, editor: editor)
                }
                frame = target.frame ?? frame
                if !model.menuBarOnly {
                    if !waited { hud.show(.working, near: frame, below: anchorBelow) }
                    statusChanged?()
                }
                let settings = model.provider
                let requestDeadline = ContinuousClock.now + replyLimit(settings.kind, target.text)
                expires = requestDeadline
                if settings.kind == .local {
                    // A long passage can outlast the 2 minutes before a MacBook on battery turns off
                    // its display. The sleep or lock that follows would cancel the fix.
                    awake = ProcessInfo.processInfo.beginActivity(
                        options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Fixing text")
                }
                let key: String
                if !settings.kind.usesServerSettings {
                    key = ""
                } else {
                    WriteTrace.note(.credentials)
                    key = try model.key(for: settings)
                    WriteTrace.note(.credentialsReady)
                }
                try Task.checkCancellation()
                let dictionary = usesDictionary
                let automatic = learns
                let transport: WriteTrace.Metric = switch settings.kind {
                case .foundationModels: .foundationModels
                case .local: .local
                case .codex, .claudeCode: .cli
                case .bedrock: .bedrock
                case .openAI: .openAI
                }
                WriteTrace.detail(.transport, .dictionary(dictionary), .learning(automatic), transport)
                let words = dictionary ? try model.dictionary() : nil
                #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                // Keep exactly the triggered selection or field, before dictionary processing.
                if let attempt = WriteTrace.current {
                    attempt.entry.provider = Preset.resolve(settings).rawValue
                    if !settings.model.isEmpty { attempt.entry.model = settings.model }
                    record = { [original = target.text] corrected, outcome in
                        guard !KeyListener.secure, !Task.isCancelled else { return }
                        attempt.entry.original = original
                        attempt.entry.corrected = corrected
                        attempt.entry.outcome = outcome
                    }
                }
                #endif
                let stream = InlineCorrection(target)
                stream.canEdit = { [weak self] in
                    guard let self else { return false }
                    return model.working && !KeyListener.secure && model.access == .working
                        && model.provider == settings && ContinuousClock.now <= requestDeadline
                }
                transaction = stream
                activeStream = stream
                let proof = try await Correction.run(
                    on: target, vocabulary: words, isEnglish: VocabularyVault.ordinary,
                    automaticLearning: automatic, stream: stream
                ) { text, hints in
                    guard !KeyListener.secure else { throw EditorError.secure }
                    return try await stream.receive { submit in
                        try await request(text, settings, key, hints, automatic, submit)
                    }
                }
                try Task.checkCancellation()
                guard !KeyListener.secure, model.access == .working, model.provider == settings else { throw EditorError.cancelled }
                guard ContinuousClock.now <= requestDeadline else { throw ProviderError.timeout }
                let unchanged = proof.text.utf8.elementsEqual(target.text.utf8)
                #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                var outcome: ReplacementLog.Outcome = unchanged ? .unchanged : .unconfirmed
                // Keep disk I/O out of the interval between verification and the edit.
                defer { record?(proof.text, outcome) }
                #endif
                if unchanged {
                    if stream.needsRecovery {
                        guard await stream.rollback() else {
                            #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                            outcome = .unconfirmed
                            #endif
                            throw EditorError.unexpectedResult
                        }
                    }
                    if let updated = proof.vocabulary, updated != words {
                        pendingWords = updated
                        hud.learned = proof.learned.first
                    }
                    if model.stage == .practice { model.acceptPractice() }
                    WriteTrace.note(.unchangedReply)
                    show(.unchanged, for: .milliseconds(1500))
                    return
                }
                // Let any passive input events that arrived during comparison cancel this write.
                await Task.yield()
                try Task.checkCancellation()
                guard !KeyListener.secure else { throw EditorError.secure }
                let after: Target
                do {
                    after = try await stream.complete(with: proof.text)
                    try Task.checkCancellation()
                    WriteTrace.note(.accepted)
                    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                    outcome = .applied
                    #endif
                } catch let issue as EditorError where issue == .rejected || issue == .changed
                    || issue == .unchangedAfterWrite || issue == .pasteAccessDenied {
                    WriteTrace.failure(issue)
                    if stream.needsRecovery || Task.isCancelled { throw issue }
                    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                    // Nothing was written, unlike an unconfirmed edit that may have landed.
                    outcome = .failed
                    #endif
                    offerCopy(issue.hudTitle, detail: issue.localizedDescription, text: proof.text, original: false)
                    return
                } catch EditorError.unexpectedResult {
                    WriteTrace.note(.uncertain)
                    if stream.needsRecovery || Task.isCancelled { throw EditorError.unexpectedResult }
                    offerCopy(EditorError.unexpectedResult.hudTitle,
                              detail: EditorError.unexpectedResult.localizedDescription,
                              text: target.text, original: true)
                    return
                }
                if let updated = proof.vocabulary, updated != words {
                    // Defer storing until the Undo offer expires. Undo simply discards this proposal.
                    pendingWords = updated
                }
                undo = Undo(original: target.text, destination: after)
                if model.stage == .practice { model.acceptPractice() }
                hud.learned = proof.learned.first
                show(.fixed, for: .seconds(5)) { [weak self] in
                    guard let self, let undo = self.undo else { return }
                    self.restore(undo)
                }
            } catch {
                if let stream = transaction, activeStream === stream, stream.needsRecovery || stream.interrupted {
                    let recovered = await Task { @MainActor in
                        if stream.interrupted {
                            // Let an incoming user edit reach the host before
                            // testing whether our last verified state is intact.
                            try? await Task.sleep(for: .milliseconds(65))
                        }
                        guard !KeyListener.secure else { return false }
                        return await stream.rollback()
                    }.value
                    guard activeStream === stream else { return }
                    if stream.silent { clear(); return }
                    if !recovered {
                        WriteTrace.note(.recoveryNeeded)
                        offerCopy("Stopped partway", detail: "The fix stopped partway. Check your text.",
                                  text: stream.original.text, original: true)
                        return
                    }
                    if stream.interrupted || Task.isCancelled {
                        show(.notice("Cancelled"), for: .milliseconds(1500))
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                // A passed deadline stops the live edits the way a cancellation does. Say which it was.
                let late = expires.map { ContinuousClock.now > $0 } ?? false
                let error = late && error as? EditorError == .cancelled ? ProviderError.timeout : error
                if let provider = error as? ProviderError {
                    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                    if case .unsafeReply(let text, _) = provider { record?(text, .rejected) }
                    #endif
                    if case .server(let code) = provider {
                        WriteTrace.detail(.providerFailed, .cause(.server), .http(code))
                    } else if case .unsafeReply(_, let check) = provider {
                        WriteTrace.detail(.providerFailed, .cause(.unsafe), .check(check))
                    } else {
                        WriteTrace.detail(.providerFailed, .cause(provider.diagnosticCause))
                    }
                } else if error is CredentialError {
                    WriteTrace.detail(.notSubmitted, .cause(.credentials))
                } else if error is ChangedTarget {
                    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                    if case ChangedTarget.fixed(let text) = error { record?(text, .unconfirmed) }
                    #endif
                    WriteTrace.note(.changed)
                } else { WriteTrace.failure(error) }
                handle(error, app: front?.localizedName)
            }
    }

    private func handle(_ error: Error, app: String?) {
        if case let ChangedTarget.fixed(text) = error {
            offerCopy(EditorError.changed.hudTitle, detail: EditorError.changed.localizedDescription,
                      text: text, original: false)
        } else if let issue = error as? EditorError {
            if issue == .appNotAllowed {
                let reason = app.flatMap { !$0.isEmpty && $0.count <= 20 ? "Blocked in \($0)" : nil } ?? issue.hudTitle
                show(.notApplied(reason, "Allow in Settings", detail: Self.appAccessHelp(app)), for: .seconds(8)) { [weak self] in
                    self?.clear()
                    Access.openSettings()
                }
            } else if issue == .cancelled || issue == .empty {
                show(.notice(issue.hudTitle), for: .milliseconds(1500))
            } else {
                show(.notApplied(issue.hudTitle, detail: issue.localizedDescription), for: .seconds(8))
            }
        } else if case let ProviderError.unsafeReply(text, _) = error {
            offerCopy("Not applied", detail: error.localizedDescription, text: text, original: false)
        } else {
            let detail = error is ProviderError || error is CredentialError ? error.localizedDescription : "Couldn’t open your saved words."
            let reason: String
            let settings: String
            if let issue = error as? ProviderError {
                if let status = issue.hudStatus {
                    show(.failed(status, nil, detail: detail), for: .seconds(8))
                    return
                }
                reason = issue.hudReason
                switch issue {
                case .missingKey, .invalidKey, .unauthorized, .keyExpired, .keyFileUnreadable, .keyNotInFile:
                    settings = "Check API Key"
                case .unknownModel, .invalidModel, .onDevice: settings = "Check Model"
                case .invalidRegion, .invalidURL, .redirect: settings = "Check Server"
                default: settings = "Settings"
                }
            } else if error is CredentialError {
                reason = "Can’t read key"
                settings = "Settings"
            } else {
                reason = "Saved words error"
                settings = "Settings"
            }
            show(.failed(reason, settings, detail: detail), for: .seconds(8)) { [weak self] in
                self?.clear()
                self?.showSettings?()
            }
        }
    }

    /// Leads with the cause, since the menu bar shows only the start.
    static func appAccessHelp(_ app: String?) -> String {
        guard let app, !app.isEmpty else { return EditorError.appNotAllowed.localizedDescription }
        return "Typeee isn’t allowed to control \(app). Under System & App Protection Override, "
            + "allow \(app) for Typeee at any time."
    }

    private func restore(_ offer: Undo) {
        guard !KeyListener.secure else { clear(); return }
        expiry?.cancel()
        deadline = nil
        action = nil
        undo = nil
        pendingWords = nil
        anchorBelow = offer.destination.application == "practice"
            ? (model.practiceView?.window?.frame ?? offer.destination.frame) : nil
        model.working = true
        if model.menuBarOnly { menuStatus = .working }
        statusChanged?()
        task = Task { [self] in
            await track(.undo) { [self] in
                #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                WriteTrace.current?.entry.fixID = offer.fixID
                #endif
                do {
                    try Task.checkCancellation()
                    try offer.destination.verify()
                    _ = try await offer.destination.write(offer.original)
                    try Task.checkCancellation()
                    WriteTrace.note(.restored)
                    show(.notice("Original restored"), for: .milliseconds(1500))
                } catch {
                    guard !Task.isCancelled else { return }
                    WriteTrace.failure(error)
                    offerCopy("Undo failed", detail: "Undo may not have worked. Check your text.",
                              text: offer.original, original: true)
                }
            }
        }
    }

    private func offerCopy(_ reason: String, detail: String, text: String, original: Bool) {
        let button = original ? "Copy Original" : "Copy Fix"
        let perform: () -> Void = { [weak self] in
            let board = NSPasteboard.general
            board.clearContents()
            let copied = board.setString(text, forType: .string)
            if copied { self?.recovery = nil }
            self?.show(.notice(copied ? "Copied" : "Couldn’t copy"), for: .milliseconds(1500))
        }
        recovery = Recovery(reason: reason, detail: detail, button: button, perform: perform)
        show(.notApplied(reason, button, detail: detail), for: .seconds(8), action: perform)
    }

    private func show(_ state: HUD.State, for duration: Duration, action: (() -> Void)? = nil) {
        self.action = action
        model.working = false
        task = nil
        expiry?.cancel()
        remaining = duration
        deadline = nil
        if model.menuBarOnly {
            menuStatus = state
        } else {
            hud.show(state, near: frame, below: anchorBelow)
        }
        statusChanged?()
        if !hovered || action == nil { schedule() }
    }

    /// The status can expire while its menu is open, so the item keeps its own action.
    func recoveryItem(_ title: String, perform: (() -> Void)? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(recover), keyEquivalent: "")
        item.target = self
        item.representedObject = perform ?? action
        return item
    }

    @objc private func recover(_ item: NSMenuItem) {
        guard !model.working else { return }
        (item.representedObject as? () -> Void)?()
    }

    private func hover(_ over: Bool) {
        hovered = over
        guard action != nil else { return }
        if over, let deadline {
            remaining = max(.milliseconds(200), ContinuousClock.now.duration(to: deadline))
            expiry?.cancel()
            self.deadline = nil
        } else if !over, deadline == nil { schedule() }
    }

    private func schedule() {
        expiry?.cancel()
        deadline = .now + remaining
        expiry = Task { [weak self, remaining] in
            do { try await Task.sleep(for: remaining) } catch { return }
            self?.clear()
        }
    }

    private func clear() {
        activeStream?.interrupt(silent: true)
        activeStream = nil
        task?.cancel()
        task = nil
        expiry?.cancel()
        expiry = nil
        deadline = nil
        action = nil
        undo = nil
        hovered = false
        if let pendingWords, model.dictionaryEnabled, var words = try? model.dictionary() {
            words.add(pendingWords)
            try? model.saveDictionary(words)
        }
        pendingWords = nil
        model.working = false
        hud.learned = nil
        menuStatus = nil
        hud.hide()
        statusChanged?()
    }
}


private extension ProviderError {
    var diagnosticCause: WriteTrace.Failure {
        switch self {
        case .unauthorized, .invalidKey, .missingKey, .keyExpired, .keyFileUnreadable, .keyNotInFile,
             .cliSignIn: .authentication
        case .invalidModel, .unknownModel, .onDevice: .model
        case .noCredit: .credit
        case .badRequest: .request
        case .tooLong, .emptyText: .request
        case .rateLimited: .rateLimited
        case .server: .server
        case .redirect: .redirect
        case .offline: .offline
        case .timeout: .timeout
        case .network: .network
        case .unsafeReply: .unsafe
        case .unusableReply: .unusable
        default: .configuration
        }
    }
}

private extension EditorError {
    var hudTitle: String {
        switch self {
        case .cancelled: "Cancelled"
        case .changed: "Text changed"
        case .rejected, .unchangedAfterWrite: "Not applied"
        case .unexpectedResult: "Check the text"
        case .pasteAccessDenied: "Allow Paste"
        case .secure: "Secure field"
        case .terminal: "Terminal app"
        case .unfocused: "Click in the text"
        case .unsupported: "Select text first"
        case .empty: "Nothing to fix"
        case .tooLong: "Select less text"
        case .unreadable: "Can’t read text"
        case .appNotAllowed: "Allow this app"
        case .partlyHidden: "Select visible text"
        }
    }
}

private extension ProviderError {
    var hudStatus: String? {
        switch self {
        case .offline: "You’re offline"
        case .timeout: "Timed out"
        case .noCredit: "Out of credit"
        case .rateLimited: "Rate limited"
        case .server: "Provider error"
        case .network: "Can’t connect"
        case .unusableReply: "Fix failed"
        case .emptyText: "Nothing to fix"
        case .tooLong: "Select less text"
        default: nil
        }
    }

    var hudReason: String {
        switch self {
        case .missingKey: "No API key"
        case .invalidKey: "Invalid API key"
        case .unauthorized: "Key rejected"
        case .keyExpired: "Key expired"
        case .keyFileUnreadable, .keyNotInFile: "Key file error"
        case .unknownModel: "Model unavailable"
        case .invalidModel: "Invalid model"
        case .onDevice(.notReady): "Model not ready"
        case .onDevice(.disabled): "Apple Intelligence off"
        case .onDevice(.unsupported): "Model unsupported"
        case .localModel(.notInstalled): "Model not downloaded"
        case .localModel(.failedToStart): "Local model failed"
        case .localModel(.damaged): "Download damaged"
        case .localModel(.downloadFailed): "Download failed"
        case .localModel(.diskSpace): "Not enough space"
        case .localModel(.memory), .localModel(.processor): "Local model unsupported"
        case .invalidRegion: "Invalid region"
        case .invalidURL, .redirect: "Invalid server"
        case .badRequest: "Request rejected"
        case .invalidExtraJSON: "Invalid options"
        case .instructionsTooLong: "Style too long"
        case .cliMissing: "CLI not found"
        case .cliSignIn: "Sign in required"
        case .cliFailed(let cli): "\(cli.name) failed"
        default: hudStatus ?? "Fix failed"
        }
    }
}
