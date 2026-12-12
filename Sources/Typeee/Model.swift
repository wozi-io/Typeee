import AppKit
import Observation
import ServiceManagement
import TypeeeCore

enum Preset: String, CaseIterable, Identifiable {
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
        case .foundationModels, .custom, .codex, .claudeCode: nil
        }
    }
    var defaults: ProviderSettings {
        var result = ProviderSettings()
        switch self {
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
        case .missing: "Not allowed yet"
        case .broken: "Can’t read other apps"
        case .shortcutUnavailable: "Shortcut unavailable"
        case .working: "Allowed"
        }
    }
}
enum Stage { case permission, provider, practice, finished, settings }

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
    var stage: Stage
    var access = AccessStatus.missing
    var checkingAccess = false
    var requestedAccess = false
    var relaunchFailed = false
    @ObservationIgnored var refreshAccess: (() -> Void)?
    @ObservationIgnored var relaunch: (() -> Void)?

    func receiveAccess(_ next: AccessStatus) {
        if access != next { access = next }
        if next == .working {
            if requestedAccess { requestedAccess = false }
            if relaunchFailed { relaunchFailed = false }
            if stage == .permission { stage = .provider }
        } else if !complete && stage != .permission {
            stage = .permission
        }
    }

    func requestAccess() {
        requestedAccess = true
        if access == .shortcutUnavailable { Access.requestKeys() } else { Access.request() }
    }

    var showRecovery: Bool { requestedAccess || access == .broken || access == .shortcutUnavailable }

    var accessHelp: String {
        if relaunchFailed { return "Quit Typeee, then open it again from the same location." }
        switch access {
        case .broken: return "macOS reports access is on, but Typeee can’t read other apps. Try relaunching Typeee."
        case .shortcutUnavailable: return "Typeee can read other apps, but can’t detect your shortcut. Turn on Typeee in Input Monitoring, then relaunch it."
        case .missing where requestedAccess:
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

    func refreshDictionaryCount() {
        dictionaryCount = try? vault.load(provider.identity).count
    }

    func saveDictionary(_ words: Vocabulary, for identity: String) throws {
        guard identity == provider.identity, !identity.isEmpty else { throw CredentialError.unavailable }
        try vault.save(words, for: identity)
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

    init(preferences: UserDefaults = AppModel.defaultPreferences, credentials: any CredentialStore = Keychain(),
         wordsDirectory: URL? = nil) {
        vault = VocabularyVault(credentials: credentials, directory: wordsDirectory)
        self.preferences = preferences
        self.credentials = credentials
        let choice = Preset(rawValue: preferences.string(forKey: "preset") ?? "") ?? .openAI
        let saved = preferences.data(forKey: "provider").flatMap {
            try? JSONDecoder().decode(ProviderSettings.self, from: $0)
        } ?? choice.defaults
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

    func test(_ settings: ProviderSettings, preset choice: Preset, key: String) async throws -> ProviderTestResult {
        guard choice.matches(settings) else { throw ProviderError.invalidURL }
        let start = ContinuousClock.now
        let sample = "I recieved teh message."
        let text = try await ProviderClient().correct(sample, settings: settings, key: key)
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
        provider = settings
        preset = choice
        if stage == .provider { stage = .practice }
        onChange?()
    }
}

