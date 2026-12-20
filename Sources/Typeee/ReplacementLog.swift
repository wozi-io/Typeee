import ApplicationServices
import Foundation
import Observation
import TypeeeCore

/// Trace steps use typed stages and measurements, never arbitrary errors or editor contents.
@MainActor
enum WriteTrace {
    enum Step: String {
        case selection = "Target is a selection"
        case wholeField = "Target is the whole field"
        case preflight = "Rechecking focus, text and range"
        case select = "Selecting the target"
        case confirmSelection = "Verifying the target selection"
        case write = "Requesting a single text replacement"
        case axWrite = "AXSelectedText write"
        case axSelect = "AXSelectedTextRange write"
        case readBack = "Reading the field after replacement"
        case changedFocus = "The focused field changed"
        case unchanged = "The value still matches the original"
        case normalization = "The value is Unicode-equivalent but differs in encoding"
        case different = "The value differs from the expected and original values"
        case matched = "The corrected text was verified"
        case positionCaret = "Moving the caret after the verified replacement"
        case confirmCaret = "Verifying the caret and field again"
        case caretMismatch = "The caret did not reach the requested position"
        case changedAgain = "The previously verified text changed"
        case invalidSelection = "Selected range unavailable or invalid"
        case invalidValue = "Value unavailable or incompatible with the selected range"
        case invalidBoundary = "Range splits a character"
        case inconsistentSelection = "Selected text disagrees with the value at the selected range"
        case listMarkers = "Removed list markers the editor adds to its text"
        case inlineStyles = "Keeping each paste within one text style"
        case lineByLine = "Writing each changed line on its own"
        case aroundAttachments = "Writing around attachments"
        case rangeText = "AXValue disagrees with the selected range, reading the field by range"
        case countIgnored = "AXNumberOfCharacters disagrees with AXValue, but reading by range didn't confirm it"
        case hiddenText = "The app shows part of the field differently from its text"
        case localCheck = "Rechecking only the field's length and the text around the edit"
        case matchedOnce = "The corrected text appeared once, reading it again to confirm"
        case originalHere = "The text around the edit is unchanged, but the selection moved"
        case directWrite = "Writing with AXSelectedText instead of pasting, chosen before the write"
        case partlyHidden = "The target includes text the app hides or shows differently"
        case appAccess = "Asking macOS whether Typeee may control this app"
        case apiRefused = "The app answered -25211, so it's outside Typeee's per-app access"
        case keptChanged = "The reply adds or removes a line break or an attachment"
        case noNeighbor = "A changed piece has no unchanged text beside it to paste over"
        case axParameterized = "AX parameterized read"
        case roleUnsupported = "The focused element isn't an editable text field"
        case multipleSelections = "The field reports more than one selection"
        case focusWindow = "Checking whether the app has a focused window"
        case axRead = "AX attribute read"
        case axReadRange = "AXSelectedTextRange read"
        case axReadValue = "AXValue read"
        case axStringForRange = "Reading the full field with AXStringForRange"
        case axReadSelection = "AXSelectedText read"
        case unreadable = "Field could not be read"
        case changed = "Text or selection changed"
        case cancelled = "Target no longer available"
        case rejected = "Operation rejected"
        case uncertain = "Could not confirm the result"
        case blocked = "Operation stopped by a safety check"
        case verified = "Replacement and caret verified"
        case identical = "No write needed"
        case fix = "Correction triggered"
        case undo = "Undo requested"
        case launched = "Typeee started"
        case loggingEnabled = "Debug logging enabled"
        case permissions = "Access state changed"
        case capture = "Reading focused field"
        case captured = "Captured target"
        case verifiedBeforeSend = "Target verified before provider request"
        case requesting = "Sending correction request"
        case firstPreview = "First inline correction verified"
        case streamStep = "Inline correction updated"
        case rolledBack = "Restored original after interrupted correction"
        case recoveryNeeded = "Editor changed during correction, original available"
        case providerFailed = "Provider failed"
        case received = "Received correction"
        case valid = "Reply accepted and current edit verified"
        case prepareWrite = "Preparing the write"
        case postWrite = "Reading replacement result"
        case waiting = "Waiting for host to update"
        case oldValue = "Host still reports the original after deadline"
        case pendingSelection = "Waiting for the host selection"
        case pasteLookup = "Looking up native Paste command"
        case pasteFailed = "No safe pasteboard snapshot or command"
        case clipboardStopped = "Pasteboard snapshot stopped"
        case paste = "Invoking Paste"
        case clipboardRestored = "Restored the pasteboard"
        case clipboardChanged = "New clipboard contents won, skipped restoration"
        case clipboardRestoreFailed = "Could not restore the saved clipboard"
        case recheck = "Rechecking captured value, selection and focus"
        case interrupted = "Cancelled during operation"
        case unchangedReply = "No correction needed"
        case end = "End"
        case accepted = "Correction applied"
        case restored = "Original restored"
        case ignored = "Trigger ignored"
        case notSubmitted = "Nothing submitted"
        case internalPractice = "Practice field"
        case invalidReply = "Correction rejected by response guard"
        case empty = "Focused input is empty"
        case unfocused = "No focused text input"
        case focusHost = "Checking foreground app"
        case focusResolve = "AppKit has no process ID, checking the focused application"
        case focusResolved = "Verified focused process against the foreground app"
        case focusMismatch = "Focused process did not match the foreground app"
        case electronText = "Asking the app to expose its text"
        case axRole = "Reading AXRole"
        case axSubrole = "Reading AXSubrole"
        case axDescription = "Reading AXDescription"
        case axRoleDescription = "Reading AXRoleDescription"
        case axIdentifier = "Reading AXIdentifier"
        case axParent = "Reading AXParent"
        case axReadRanges = "Reading AXSelectedTextRanges"
        case axRangeSettable = "Checking whether AXSelectedTextRange can be set"
        case axAlternate = "Rechecking the same attribute with a batch read"
        case axUnlisted = "Optional attribute absent from the supported attributes"
        case axDocument = "Verified a native TextEdit text area"
        case focusMissingApp = "No foreground process with a bundle identifier"
        case focusSelf = "Typeee is the foreground app"
        case focusMissing = "No focused UI element"
        case focusContainer = "Focus points at the app or window"
        case focusSystem = "Checking system-wide focus for the same app"
        case focusRetry = "Rechecking focus in the same app"
        case appWindows = "Checking whether the app lists its windows for Typeee"
        case appNotAllowed = "The app refuses Typeee"
        case credentials = "Looking up provider key"
        case credentialsReady = "Key lookup finished"
        case shortcutPaste = "Dispatching a single Paste shortcut to the target process"
        case noPaste = "No safe paste command available"
        case noShortcut = "Paste shortcut layout is unavailable or changed"
        case clipboardPermission = "Clipboard permission unavailable"
        case confirmedSelection = "Verified selected range"
        case secure = "Protected field"
        case terminal = "Terminal blocked"
        case tooLong = "Target exceeds limit"
        case unsupported = "Unsupported editor"
        case permissionMissing = "Awaiting access"
        case permissionBroken = "Access check failed"
        case permissionGranted = "Access verified"
        case shortcutUnavailable = "Shortcut unavailable"
        case interruptKey = "Input interrupted the active operation"
        case interruptClick = "Click interrupted the active operation"
        case interruptFocus = "Focus or session changed"
        case prevented = "Edit skipped"
        case capabilities = "Field capabilities"
        case captureDetail = "Observed field"
        case transport = "Provider configuration"
    }

    enum Metric {
        case range(NSRange)
        case field(Int)
        case input(Int)
        case output(Int)
        case selection(Bool)
        case canSetRange(Bool)
        case attempt(Int)
        case learning(Bool)
        case dictionary(Bool)
        case openAI, bedrock, foundationModels, cli, local
        case host(EditorHost)
        case status(AXError)
        case practice(Bool)
        case duration(Int)
        case cause(Failure)
        case access(trusted: Bool, readable: Bool, listening: Bool, paused: Bool)
        case http(Int)
        case clipboard(ClipboardFailure)
        case clipboardStage(ClipboardStage)
        case clipboardAccess(ClipboardAccess)
        case clipboardItems(Int)
        /// A pasteboard type identifier, never its contents.
        case pasteboardType(String)
        case hints(Int)
        case check(UnsafeCheck)
        case windows(Int)
        case allowed(Bool)
        /// AXValue's length, never its text.
        case reported(Int)
        /// An Accessibility role or subrole constant, never a label or value.
        case role(String)
        case editable(Bool?)
        /// Items the Pasteboard Manager counted, beside NSPasteboard's `items=`.
        case managerItems(Int)
        case osStatus(Int32)
        /// AXNumberOfCharacters.
        case count(Int)
        case why(RangeReason)
        case shown(ShownCheck)

        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        var value: String {
            switch self {
            case .range(let span): "rangeUTF16=\(span.location)+\(span.length)"
            case .field(let count): "fieldUTF16=\(count)"
            case .input(let count): "inputUTF16=\(count)"
            case .output(let count): "outputUTF16=\(count)"
            case .selection(let selected): "selected=\(selected)"
            case .canSetRange(let allowed): "setRange=\(allowed)"
            case .attempt(let index): "attempt=\(index)"
            case .learning(let enabled): "learning=\(enabled)"
            case .dictionary(let enabled): "dictionary=\(enabled)"
            case .openAI: "protocol=openai-compatible"
            case .bedrock: "protocol=bedrock"
            case .foundationModels: "protocol=foundation-models"
            case .cli: "protocol=cli"
            case .local: "protocol=local-llama"
            case .host(let host): "adapter=" + host.rawValue
            case .status(let status): "axStatus=\(status.rawValue)"
            case .practice(let enabled): "practice=\(enabled)"
            case .duration(let ms): "elapsedMS=\(ms)"
            case .cause(let cause): "reason=\(cause.rawValue)"
            case let .access(trusted, readable, listening, paused):
                "trusted=\(trusted) readable=\(readable) listening=\(listening) paused=\(paused)"
            case .http(let status): "httpStatus=\(status)"
            case .clipboard(let failure): "pasteboard=\(failure.rawValue)"
            case .clipboardStage(let stage): "stage=\(stage.rawValue)"
            case .clipboardAccess(let access): "access=\(access.rawValue)"
            case .clipboardItems(let count): "items=\(count)"
            case .pasteboardType(let type):
                // Type identifiers come from other apps. Keep only identifier characters.
                "type=" + (type.count <= 100 && type.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
                    ? type : "other")
            case .hints(let count): "hints=\(count)"
            case .check(let check): "guard=\(check.rawValue)"
            case .windows(let count): "windows=\(count)"
            case .allowed(let allowed): "allowed=\(allowed)"
            case .reported(let count): "valueUTF16=\(count)"
            case .role(let role):
                // Roles come from other apps. Keep only identifier characters.
                "role=" + (role.count <= 60 && role.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? role : "other")
            case .editable(let editable): "editable=" + (editable.map { "\($0)" } ?? "unknown")
            case .managerItems(let count): "managerItems=\(count)"
            case .osStatus(let status): "osStatus=\(status)"
            case .count(let count): "countUTF16=\(count)"
            case .why(let reason): "why=\(reason.rawValue)"
            case .shown(let check): "shownRange=\(check.rawValue)"
            }
        }
        #endif
    }

    enum ClipboardFailure: String {
        case busy, denied, unreadable, promised, tooLarge, changed, writeFailed, restoreFailed, other
    }

    /// Where a pasteboard snapshot stopped: listing items, matching them with the Pasteboard
    /// Manager, checking each type for promises, or copying each type's data.
    enum ClipboardStage: String {
        case items, permission, manager, count, identifier, promise, flavor, timeout, data, size, copy
    }

    enum ClipboardAccess: String {
        case standard, ask, allow, deny
    }

    /// Why Typeee read a field by range, or kept its value.
    enum RangeReason: String {
        case countDisagrees, selectionDisagrees
        /// The count disagreed, but reading by range failed or gave the wrong length.
        case rangeUnreadable
        /// The count disagreed, but reading by range gave only the start of the value.
        case countShort
    }

    /// Whether the app's shown text for the selection could clear it of hidden text.
    enum ShownCheck: String {
        case notAsked
        /// The app showed the hidden span differently, so its answer for the selection counts.
        case proven
        /// The app showed the hidden span as stored, or didn't answer, so the selection stays refused.
        case unproven
    }

    enum Failure: String {
        case configuration, authentication, credit, rateLimited, model, request, server, redirect
        case offline, timeout, network, unusable, unsafe, credentials, dictionary, other
    }

    static func event(_ step: Step, _ metrics: Metric...) {
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        ReplacementLog.shared.event(step, metrics: metrics)
        #endif
    }

    static func restore(_ lease: PasteboardLease) {
        let current = lease.isCurrent
        let success = lease.restore()
        note(success ? .clipboardRestored : current ? .clipboardRestoreFailed : .clipboardChanged)
    }

    static func note(_ step: Step, status: AXError? = nil) {
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        current?.append(step, status: status)
        #endif
    }

    static func detail(_ step: Step, _ metrics: Metric...) {
        detail(step, metrics: metrics)
    }

    static func detail(_ step: Step, metrics: [Metric]) {
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        current?.append(step, metrics: metrics)
        #endif
    }

    static func failure(_ error: Error) {
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        if error is CancellationError { note(.interrupted); return }
        switch error as? EditorError {
        case .unreadable: note(.unreadable)
        case .changed: note(.changed)
        case .cancelled: note(.cancelled)
        case .rejected: note(.rejected)
        case .pasteAccessDenied: note(.clipboardPermission)
        case .unexpectedResult: note(.uncertain)
        case .unchangedAfterWrite: note(.oldValue)
        case .secure: note(.secure)
        case .terminal: note(.terminal)
        case .empty: note(.empty)
        case .unfocused: note(.unfocused)
        case .appNotAllowed: note(.appNotAllowed)
        case .partlyHidden: note(.partlyHidden)
        case .tooLong: note(.tooLong)
        case .unsupported: note(.unsupported)
        case .none: note(.blocked)
        }
        #endif
    }

    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
    @TaskLocal static var current: Attempt?

    @MainActor
    final class Attempt {
        private let started = ContinuousClock.now
        var entry: ReplacementLog.Entry

        init(_ start: Step, metrics: [Metric] = []) {
            let kind: String = switch start {
            case .fix: "fix"
            case .undo: "undo"
            case .launched: "launch"
            case .prepareWrite: "write"
            case .ignored: "ignored"
            case .interruptClick, .interruptFocus, .interruptKey, .interrupted: "interrupt"
            case .permissionMissing, .permissionGranted, .permissionBroken, .shortcutUnavailable, .permissions: "access"
            default: "event"
            }
            entry = .init(id: UUID().uuidString,
                          timestamp: Date.now.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true)),
                          event: kind)
            append(start, metrics: metrics)
        }

        func append(_ step: Step, status: AXError? = nil, metrics: [Metric] = []) {
            let duration = started.duration(to: .now).components
            let ms = duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000
            entry.durationMs = ms
            if step == .firstPreview { entry.firstPreviewMs = ms }
            if step == .restored { entry.outcome = .restored }
            if step == .cancelled || step == .interrupted { entry.outcome = .cancelled }
            var line = "+\(ms)ms | " + step.rawValue
            if step == .launched || step == .loggingEnabled {
                let os = ProcessInfo.processInfo.operatingSystemVersion
                let info = Bundle.main.infoDictionary
                let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
                let build = info?["CFBundleVersion"] as? String ?? "unknown"
                line += " macOS=\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
                    + " typeee=\(version) build=\(build) perAppCheck=\(AppAccess.isAvailable) logFormat=4"
            }
            if let status {
                let label: String = switch status {
                case .success: "success"
                case .failure: "failure"
                case .cannotComplete: "cannotComplete"
                case .attributeUnsupported: "attributeUnsupported"
                case .apiDisabled: "apiDisabled"
                case .invalidUIElement: "invalidUIElement"
                case .illegalArgument: "illegalArgument"
                case .noValue: "noValue"
                default: "AXError"
                }
                line += " — \(label) (\(status.rawValue))"
            }
            for metric in metrics {
                if case .host(let host) = metric { entry.adapter = host.rawValue }
                line += " " + metric.value
            }
            entry.steps.append(line)
        }
    }
    #endif
}

#if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
/// A single local JSON line per operation. Only a completed proofreading response
/// may supply text. Low-level editor events carry measurements alone.
@MainActor @Observable
final class ReplacementLog {
    static let shared: ReplacementLog = {
        #if TYPEEE_DISTRIBUTION
        let preferences = AppModel.defaultPreferences
        #else
        let preferences = UserDefaults.standard
        #endif
        return forApp(bundleID: Bundle.main.bundleIdentifier, preferences: preferences,
                      logs: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs"))
    }()

    static func forApp(bundleID: String?, preferences: UserDefaults, logs: URL) -> ReplacementLog {
        let folder: String
        #if TYPEEE_DISTRIBUTION
        switch bundleID {
        case "io.wozi.typeee-mac": folder = "Typeee"
        case "io.wozi.typeee-mac.rehearsal": folder = "Typeee-Rehearsal"
        default: return inactive()
        }
        let defaultEnabled = false
        #else
        guard bundleID == "io.wozi.typeee-mac.local" else { return inactive() }
        folder = "Typeee-Local"
        let defaultEnabled = true
        #endif
        let enabled = preferences.object(forKey: preferenceKey) as? Bool ?? defaultEnabled
        return ReplacementLog(directory: logs.appending(path: folder), enabled: enabled, preferences: preferences)
    }

    // Never let test runners or unbundled tools open the user's log.
    private static func inactive() -> ReplacementLog {
        ReplacementLog(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
                       enabled: false)
    }

    private static let preferenceKey = "debugLogEnabled"
    private let preferences: UserDefaults?
    private(set) var isEnabled: Bool
    @ObservationIgnored private var generation = 0

    enum Outcome: String, Codable {
        case applied, unchanged, unconfirmed, rejected, cancelled, failed, restored
    }

    struct Entry: Codable {
        let id: String
        let timestamp: String
        let event: String
        var fixID: String?
        var durationMs: Int64 = 0
        var firstPreviewMs: Int64?
        var adapter: String?
        /// The bundle identifier of the app the fix was triggered in.
        var app: String?
        var provider: String?
        var model: String?
        var original: String?
        var corrected: String?
        var outcome: Outcome?
        var steps: [String] = []
    }

    let file: URL
    private var directoryPath: String {
        var path = file.deletingLastPathComponent().path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private func openDirectory() throws -> Int32 {
        let dir = open(directoryPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid() else {
            _ = close(dir)
            throw CocoaError(.fileWriteNoPermission)
        }
        return dir
    }

    private func ownsFile(in dir: Int32) -> Bool {
        var info = stat()
        return fstatat(dir, file.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0
            && (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1 && info.st_uid == geteuid()
    }

    var hasFile: Bool {
        access(keyPath: \.hasFile)
        guard let dir = try? openDirectory() else { return false }
        defer { _ = close(dir) }
        return ownsFile(in: dir)
    }
    private(set) var fileError = false
    @ObservationIgnored var onChange: (() -> Void)?

    init(directory: URL, enabled: Bool = true, preferences: UserDefaults? = nil) {
        file = directory.appending(path: "activity.private.jsonl")
        self.preferences = preferences
        isEnabled = enabled
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        generation += 1
        isEnabled = enabled
        preferences?.set(enabled, forKey: Self.preferenceKey)
        if enabled { event(.loggingEnabled) }
        onChange?()
    }

    func event(_ step: WriteTrace.Step, metrics: [WriteTrace.Metric] = []) {
        guard isEnabled else { return }
        let attempt = WriteTrace.Attempt(step, metrics: metrics)
        save(attempt)
    }

    func capture<T>(_ start: WriteTrace.Step = .prepareWrite, _ operation: @MainActor () async throws -> T) async rethrows -> T {
        guard isEnabled, WriteTrace.current == nil else { return try await operation() }
        let startedIn = generation
        let attempt = WriteTrace.Attempt(start)
        defer {
            if Task.isCancelled {
                attempt.append(.interrupted)
                attempt.entry.original = nil
                attempt.entry.corrected = nil
                attempt.entry.outcome = .cancelled
            } else if (start == .fix || start == .undo), attempt.entry.outcome == nil {
                attempt.entry.outcome = .failed
            }
            attempt.append(.end)
            // A pending request must not repopulate a deleted log or cross an off/on cycle.
            if startedIn == generation { save(attempt) }
            // Child tasks may inherit the trace while the Undo offer is visible.
            attempt.entry.original = nil
            attempt.entry.corrected = nil
        }
        return try await WriteTrace.$current.withValue(attempt) {
            do { return try await operation() }
            catch {
                WriteTrace.failure(error)
                throw error
            }
        }
    }

    private func save(_ attempt: WriteTrace.Attempt) {
        guard isEnabled else { return }
        let changed = !hasFile || fileError
        defer { if changed || fileError { fileChanged() } }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
            var bytes = try encoder.encode(attempt.entry)
            bytes.append(0x0A)
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            // Keep the directory open so a redirected path can't move the text log.
            let dir = try openDirectory()
            defer { _ = close(dir) }
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            try directory.setResourceValues(options)
            let fd = openat(dir, file.lastPathComponent,
                            O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_nlink == 1, info.st_uid == geteuid(), fchmod(fd, 0o600) == 0 else {
                throw CocoaError(.fileWriteNoPermission)
            }
            try handle.write(contentsOf: bytes)
            fileError = false
        } catch { fileError = true }
    }

    func delete() {
        generation += 1
        do {
            if hasFile {
                let dir = try openDirectory()
                defer { _ = close(dir) }
                guard ownsFile(in: dir), unlinkat(dir, file.lastPathComponent, 0) == 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            fileError = false
        } catch { fileError = true }
        fileChanged()
    }

    private func fileChanged() {
        withMutation(keyPath: \.hasFile) {}
        onChange?()
    }
}
#endif
