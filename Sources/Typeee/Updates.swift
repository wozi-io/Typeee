import AppKit
import Observation

#if TYPEEE_DISTRIBUTION && TYPEEE_LOCAL_DIAGNOSTICS
#error("Distribution builds must exclude local activity logging")
#endif

/// The signed app chooses the channel. The ordinary channel has no Sparkle tag.
enum UpdateChannel: String {
    case stable, test

    init(_ value: String?) { self = value == "test" ? .test : .stable }

    var allowed: Set<String> { self == .test ? ["test"] : [] }
    var feed: String {
        switch self {
        case .stable: "https://raw.githubusercontent.com/wozi-io/Typeee/gh-pages/v2/appcast.xml"
        case .test: "https://raw.githubusercontent.com/wozi-io/Typeee/gh-pages/v2/test/appcast.xml"
        }
    }
}

@MainActor
protocol UpdateService: AnyObject {
    var feedURL: URL? { get }
    var sendsSystemProfile: Bool { get set }
    var automaticallyChecksForUpdates: Bool { get set }
    var canCheckForUpdates: Bool { get }
    func clearFeedURLFromUserDefaults() -> URL?
    func start() throws
    func checkForUpdates()
}

@MainActor @Observable
final class Updates: NSObject {
    let channel = UpdateChannel(Bundle.main.object(forInfoDictionaryKey: "TypeeeUpdateChannel") as? String)
    @ObservationIgnored private var updater: (any UpdateService)?
    @ObservationIgnored private var idle: () -> Bool = { false }

    private(set) var automatic = false
    private(set) var unavailable = false
    private(set) var reminder = false
    var canCheck: Bool { updater?.canCheckForUpdates == true && idle() }

    func start(_ updater: any UpdateService, whenIdle: @escaping () -> Bool) {
        guard self.updater == nil, !unavailable else { return }
        idle = whenIdle
        // v1 could save an override in the shared app domain. Never consult that old feed.
        _ = updater.clearFeedURLFromUserDefaults()
        updater.sendsSystemProfile = false
        guard updater.feedURL?.absoluteString == channel.feed else {
            unavailable = true
            return
        }
        do { try updater.start() }
        catch {
            unavailable = true
            return
        }
        self.updater = updater
        automatic = updater.automaticallyChecksForUpdates
    }

    func setAutomatic(_ enabled: Bool) {
        guard let updater, idle() else { return }
        updater.automaticallyChecksForUpdates = enabled
        automatic = updater.automaticallyChecksForUpdates
    }

    @objc func check() {
        guard canCheck else { return }
        updater?.checkForUpdates()
    }

    func permitCheck() throws {
        guard idle() else { throw CancellationError() }
    }
}

extension Updates: NSMenuItemValidation {
    private var menuTitle: String { reminder ? "Update Available…" : "Check for Updates…" }

    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: menuTitle, action: #selector(check), keyEquivalent: "")
        item.target = self
        return item
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.title = menuTitle
        return canCheck
    }
}

#if TYPEEE_DISTRIBUTION
import Sparkle

extension SPUUpdater: UpdateService {}

extension Updates: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    func start(whenIdle: @escaping () -> Bool) {
        let driver = SPUStandardUserDriver(hostBundle: .main, delegate: self)
        let service = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        start(service, whenIdle: whenIdle)
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> { channel.allowed }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try permitCheck()
    }

    // A scheduled check can finish after proofreading starts. In that case,
    // offer Sparkle's standard window from the menu once the user is ready.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus && idle()
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        reminder = !handleShowingUpdate
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { reminder = false }
    func standardUserDriverWillFinishUpdateSession() { reminder = false }
}
#endif
