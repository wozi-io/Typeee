import AppKit
import Observation
import ServiceManagement
import TypeeeCore

enum Preset: String, CaseIterable, Identifiable {
    /// An open-weight model (Qwen3.5) downloaded during setup and run locally via llama.cpp.
    case local = "Local Model"
    case foundationModels = "Apple Foundation Models"
    case openAI = "OpenAI"
    case openRouter = "OpenRouter"
    case bedrock = "Amazon Bedrock"
    case codex = "Codex CLI"
    case claudeCode = "Claude Code"
    case custom = "Other…"
    var id: String { rawValue }
    var name: String { self == .custom ? "your server" : rawValue }
    static func resolve(_ settings: ProviderSettings) -> Preset {
        switch settings.kind {
        case .local: return .local
        case .foundationModels: return .foundationModels
        case .codex: return .codex
        case .claudeCode: return .claudeCode
        case .bedrock: return .bedrock
        case .openAI:
            if settings.identity == Preset.openAI.defaults.identity { return .openAI }
            if settings.identity == Preset.openRouter.defaults.identity { return .openRouter }
            return .custom
        }
    }

    func matches(_ settings: ProviderSettings) -> Bool {
        self == .custom ? settings.kind == .openAI : Preset.resolve(settings) == self
    }

    var keyPage: String? {
        switch self {
        case .openAI: "https://platform.openai.com/api-keys"
        case .openRouter: "https://openrouter.ai/settings/keys"
        case .bedrock: "https://console.aws.amazon.com/bedrock/home#/api-keys"
        case .local, .foundationModels, .custom, .codex, .claudeCode: nil
        }
    }
    var defaults: ProviderSettings {
        var result = ProviderSettings()
        switch self {
        case .local: result.kind = .local
        case .foundationModels: result.kind = .foundationModels
        case .codex: result.kind = .codex
        case .claudeCode: result.kind = .claudeCode
        case .openAI:
            result.baseURL = "https://api.openai.com/v1"
        case .openRouter:
            result.baseURL = "https://openrouter.ai/api/v1"
        case .bedrock:
            result.kind = .bedrock
            result.region = "us-east-1"
        case .custom:
            result.baseURL = ""
            result.model = ""
        }
        if !result.kind.usesServerSettings {
            result.baseURL = ""
            result.region = ""
        }
        return result
    }
}

enum AccessStatus: Equatable {
    case missing, broken, shortcutUnavailable, working

    var label: String {
        switch self {
        // Each is its own switch in System Settings. Setup names the one it needs.
        case .missing, .shortcutUnavailable: "Not allowed yet"
        case .broken: "Can’t read other apps"
        case .working: "Allowed"
        }
    }

    /// macOS allows Typeee, but this running copy can’t use the permission yet.
    var needsRelaunch: Bool { self == .broken }
}
enum Stage: Int { case permission, provider, practice, finished, settings }

/// What the keyboard in Setup shows. It follows the real key and never starts a fix.
struct KeyFeedback: Equatable {
    var down = false
    var taps = 0
    /// The first real key press ends the demonstration.
    var used = false
    /// Consecutive slow or over-held attempts on Setup’s practice step.
    var misses = 0
}

/// One explicit sample, held only while the provider form displays it.
struct ProviderTestResult {
    let sample: String
    let elapsed: Duration

    enum Speed: String {
        case fast = "Fast"
        case moderate = "Moderate"
        case slow = "Slow"
    }

    // The short-message targets are a guide, not a prediction for a full edit.
    var speed: Speed {
        if elapsed <= .milliseconds(1_500) { return .fast }
        if elapsed <= .seconds(3) { return .moderate }
        return .slow
    }

    var time: String {
        // Round up so a sample just over a threshold displays on the correct side of it.
        elapsed.formatted(.units(allowed: [.seconds], width: .narrow,
                                 fractionalPart: .show(length: 1, rounded: .up)))
    }
}

@MainActor @Observable
final class AppModel {
    #if TYPEEE_DISTRIBUTION
    let updates = Updates()
    #endif

    // Distribution shares v1's bundle ID. Give v2 its own setup state, provider
    // settings and learning preferences without migrating or deleting v1 data.
    static func settingsDomain(bundleID: String) -> UserDefaults {
        UserDefaults(suiteName: bundleID + ".v2.settings")!
    }

    static var defaultPreferences: UserDefaults {
        #if TYPEEE_DISTRIBUTION
        settingsDomain(bundleID: Bundle.main.bundleIdentifier ?? "Typeee")
        #else
        .standard
        #endif
    }

    static let sample = "Typeee fixes teh words you mistype, so you can keep you’re hands on the keybord."
    static let mistakes = ["teh", "you’re", "keybord"]
    var stage: Stage {
        didSet {
            guard stage != oldValue else { return }
            movedBack = stage.rawValue < oldValue.rawValue
            if stage == .practice { practiceKey = KeyFeedback() }
        }
    }
    /// Setup slides the other way when it returns to an earlier step.
    @ObservationIgnored private(set) var movedBack = false
    var practiceKey = KeyFeedback()
    var access = AccessStatus.missing
    var requestedAccess = false
    var relaunchFailed = false
    @ObservationIgnored var relaunch: (() -> Void)?

    func receiveAccess(_ next: AccessStatus) {
        // Input Monitoring is a second permission, so the user hasn’t been asked for it yet.
        if (access == .shortcutUnavailable) != (next == .shortcutUnavailable), requestedAccess { requestedAccess = false }
        if access != next { access = next }
        if next == .working {
            if requestedAccess { requestedAccess = false }
            if relaunchFailed { relaunchFailed = false }
            if stage == .permission { stage = .provider }
        } else if !complete && stage != .permission {
            stage = .permission
        }
    }

    /// Asks macOS and opens System Settings. Tests replace it so that neither happens.
    @ObservationIgnored var askForAccess: (AccessStatus) -> Void = {
        if $0 == .shortcutUnavailable { Access.requestKeys() } else { Access.request() }
    }

    func requestAccess() {
        requestedAccess = true
        askForAccess(access)
    }

    var waitingForAccess: Bool { requestedAccess && (access == .missing || access == .shortcutUnavailable) }

    var accessHelp: String {
        if relaunchFailed { return "Quit Typeee, then open it again from the same location." }
        switch access {
        case .broken: return "Access is on, but Typeee can’t use it yet. Relaunch it to pick up the change."
        case .shortcutUnavailable where !requestedAccess:
            return "Turn on Typeee under Input Monitoring in System Settings. If macOS asks, choose Quit & Reopen."
        case .missing where requestedAccess, .shortcutUnavailable:
            return "If Typeee is already on, relaunch it. If access still fails, remove Typeee from the list and add this copy again."
        case .missing: return Access.guidance
        case .working: return "Typeee has access to other apps."
        }
    }
    var paused = false
    var working = false
    var provider: ProviderSettings {
        didSet {
            preferences.set(try? JSONEncoder().encode(provider), forKey: "provider")
        }
    }
    var preset: Preset { didSet { preferences.set(preset.rawValue, forKey: "preset") } }
    var trigger: TriggerKey {
        didSet {
            preferences.set(trigger.rawValue, forKey: "trigger")
            if stage == .practice { practiceKey = KeyFeedback() }
            onChange?()
        }
    }
    var menuBarOnly: Bool {
        didSet {
            preferences.set(menuBarOnly, forKey: "menuBarOnly")
            onChange?()
        }
    }
    var dictionaryEnabled: Bool {
        didSet {
            preferences.set(dictionaryEnabled, forKey: "dictionaryEnabled")
            if !dictionaryEnabled { learning = false }
            onDictionaryChange?()
        }
    }
    var learning: Bool {
        didSet {
            preferences.set(learning, forKey: "learning")
            onDictionaryChange?()
        }
    }
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var loginError: String?
    var dictionaryCount: Int?
    /// The local model's download state. Downloads keep going when the window closes.
    var localDownload = LocalDownload.missing
    var localModel: LocalModel
    @ObservationIgnored var localDownloadTask: Task<Void, Never>?
    @ObservationIgnored let localStore: LocalModelStore
    @ObservationIgnored let defaultLocalModel: LocalModel
    @ObservationIgnored let localRuntime: LocalRuntime
    /// Something only a different Mac can fix. A missing download isn't one.
    @ObservationIgnored let localBlocker: LocalModelIssue?
    /// Tests serve the downloads locally. Nil uses the network.
    @ObservationIgnored let localDownloads: URLSessionConfiguration?

    /// Look for old lists again after a switch. One kept for a server without a key
    /// can only be found while that server is active.
    @ObservationIgnored private var mergedFor: String?

    func dictionary() throws -> Vocabulary {
        if mergedFor != provider.identity {
            try vault.mergeOldLists(of: Set(
                Preset.allCases.map(\.defaults.identity) + credentials.identities() + [provider.identity]
            ))
            mergedFor = provider.identity
        }
        return try vault.load()
    }

    func refreshDictionaryCount() {
        dictionaryCount = try? dictionary().count
    }

    func saveDictionary(_ words: Vocabulary) throws {
        if words.count == 0 { try vault.clear() } else { try vault.save(words) }
        dictionaryCount = words.count
    }
    @ObservationIgnored var onDictionaryChange: (() -> Void)?
    var complete: Bool { preferences.bool(forKey: "complete") }
    @ObservationIgnored let preferences: UserDefaults
    @ObservationIgnored let credentials: any CredentialStore
    @ObservationIgnored let vault: VocabularyVault
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var close: (() -> Void)?
    @ObservationIgnored weak var practiceView: NSTextView?
    /// How long Setup keeps the first tap dot lit. Matches macOS’s double-click pace; tests shorten it.
    @ObservationIgnored var practiceTapGap: () -> UInt64 = { KeyListener.tapGap }
    /// Notifies when a background local-model download finishes. Tests replace it so nothing posts.
    @ObservationIgnored var notifyLocalReady: (LocalModel) -> Void = { LocalModelNotification.postReady(for: $0) }
    /// Setup saved a provider since launch, so its key can be read again without surprising anyone.
    @ObservationIgnored private(set) var connected = false

    /// A new install starts with a local model when this Mac can run one, even before the
    /// download, then Apple’s model, then a server. A saved choice always wins.
    init(preferences: UserDefaults = AppModel.defaultPreferences, credentials: any CredentialStore = Keychain(),
         wordsDirectory: URL? = nil, appleReady: @autoclosure () -> Bool = ProviderClient.appleModelIssue == nil,
         localReady: @autoclosure () -> Bool = AppModel.canRunLocalModel,
         localStore: LocalModelStore = LocalModelStore(), localModel: LocalModel = .current,
         localRuntime: LocalRuntime = .pinned, localDownloads: URLSessionConfiguration? = nil) {
        vault = VocabularyVault(credentials: credentials, directory: wordsDirectory)
        self.localStore = localStore
        self.defaultLocalModel = localModel
        self.localRuntime = localRuntime
        self.localDownloads = localDownloads
        self.preferences = preferences
        self.credentials = credentials
        let canRunLocal = localReady()
        localBlocker = canRunLocal ? nil : (LocalModel.hardwareIssue() ?? .memory)
        let savedPresetName = preferences.string(forKey: "preset") ?? ""
        let savedPreset = savedPresetName == "Built-in Model" ? .local : Preset(rawValue: savedPresetName)
        let choice = savedPreset
            ?? (canRunLocal ? .local : appleReady() ? .foundationModels : .openAI)
        let saved = preferences.data(forKey: "provider").flatMap {
            try? JSONDecoder().decode(ProviderSettings.self, from: $0)
        } ?? choice.defaults
        let activeLocal = LocalModel.selected(for: saved.kind == .local ? saved.model : "", fallback: localModel)
        self.localModel = activeLocal
        localDownload = localStore.isRuntimeInstalled(localRuntime) && localStore.isInstalled(activeLocal)
            ? .installed : .missing
        preset = Preset.resolve(saved)
        provider = saved
        stage = preferences.bool(forKey: "complete") ? .settings : .permission
        trigger = TriggerKey(rawValue: preferences.string(forKey: "trigger") ?? "") ?? .rightShift
        menuBarOnly = preferences.bool(forKey: "menuBarOnly")
        dictionaryEnabled = preferences.object(forKey: "dictionaryEnabled") as? Bool ?? true
        learning = preferences.bool(forKey: "learning") && (preferences.object(forKey: "dictionaryEnabled") as? Bool ?? true)
    }

    func acceptPractice() {
        preferences.set(true, forKey: "complete")
        stage = .finished
        onChange?()
    }

    func changeLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch { loginError = "Check Open at Login in System Settings." }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Reads a key file on every use, so a renewed key works without a restart.
    func key(for settings: ProviderSettings) throws -> String {
        if settings.kind == .bedrock, let file = settings.keyFile {
            return try BedrockKey.read(file, region: settings.region)
        }
        return try credentials.read(settings.identity)
    }

    /// Sends the one-line sample. Tests replace it so that no request leaves the Mac.
    @ObservationIgnored var sendSample: (String, ProviderSettings, String) async throws -> String = {
        try await ProviderClient().correct($0, settings: $1, key: $2)
    }

    /// Loads the selected local model before its sample is timed. Tests replace it so that nothing starts.
    @ObservationIgnored var warmLocalModel: (LocalModel?) async throws -> Void = {
        try await LocalModelRuntime.shared.warmUp(model: $0)
    }

    func test(_ settings: ProviderSettings, preset choice: Preset, key: String) async throws -> ProviderTestResult {
        guard choice.matches(settings) else { throw ProviderError.invalidURL }
        // Time a fix, not the one-time load. A real fix loads the model on the first tap.
        if settings.kind == .local {
            let requested = settings.model.isEmpty ? nil : LocalModel.named(settings.model)
            try await warmLocalModel(requested)
        }
        let start = ContinuousClock.now
        let sample = "I recieved teh message."
        let text = try await sendSample(sample, settings, key)
        try Task.checkCancellation()
        let elapsed = start.duration(to: .now)
        guard text.lowercased().split(whereSeparator: { !$0.isLetter }) == ["i", "received", "the", "message"]
        else { throw ProviderError.unusableReply }
        return ProviderTestResult(sample: String(text.prefix(70)), elapsed: elapsed)
    }

    func connect(_ settings: ProviderSettings, preset choice: Preset, key: String) throws {
        try settings.validate(key: key)
        guard choice.matches(settings) else { throw ProviderError.invalidURL }
        if settings.kind.usesServerSettings {
            // The key file stays the only copy. An empty key also removes one pasted earlier.
            try credentials.save(settings.keyFile == nil ? key : "", for: settings.identity)
        }
        if settings.kind == .local {
            localModel = LocalModel.selected(for: settings.model, fallback: defaultLocalModel)
            refreshLocalModel()
        }
        provider = settings
        preset = choice
        connected = true
        if stage == .provider { stage = .practice }
        onChange?()
    }

    func changeProvider() {
        if stage == .practice { stage = .provider }
    }
}

