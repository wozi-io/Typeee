import AppKit
import Observation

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

    /// Betas share a version, so the build number tells them apart. Matches the GitHub release name.
    func appName(version: String, build: String) -> String {
        self == .test ? "Typeee \(version) Beta \(build)" : "Typeee \(version) (\(build))"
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
    @ObservationIgnored weak var settingsWindow: NSWindow?
    @ObservationIgnored private var pendingInstall: (() -> Void)?

    private(set) var automatic = false
    private(set) var unavailable = false
    private(set) var reminder = false
    var canCheck: Bool { pendingInstall == nil && updater?.canCheckForUpdates == true && idle() }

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

    // AppKit can reject Sparkle's quit event while a sheet is open. Wait for
    // the outer sheet, even when the dictionary has a second sheet on top.
    func postponeRelaunch(_ install: @escaping () -> Void) -> Bool {
        guard let window = settingsWindow, var sheet = window.attachedSheet else { return false }
        pendingInstall = install
        NotificationCenter.default.addObserver(self, selector: #selector(settingsSheetEnded),
                                               name: NSWindow.didEndSheetNotification, object: window)
        while let child = sheet.attachedSheet { sheet = child }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Finish in Settings to update Typeee"
        alert.informativeText = "Typeee will install the update and relaunch when you close the open sheet."
        alert.beginSheetModal(for: sheet)
        return true
    }

    @objc private func settingsSheetEnded(_ notification: Notification) {
        // Let AppKit detach the sheet and present any queued successor first.
        DispatchQueue.main.async { [weak self] in
            guard let self, settingsWindow?.attachedSheet == nil, let install = pendingInstall else { return }
            clearPendingInstall()
            install()
        }
    }

    func clearPendingInstall() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didEndSheetNotification, object: settingsWindow)
        pendingInstall = nil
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

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard postponeRelaunch(installHandler) else { return false }
        // Sparkle accepts only one click on Install and Relaunch. Hide its window
        // while waiting. Sparkle closes it when installation continues.
        let sparkle = Bundle(for: SPUUpdater.self)
        for window in NSApp.windows {
            guard let controller = window.windowController, Bundle(for: type(of: controller)) == sparkle else { continue }
            window.orderOut(nil)
        }
        return true
    }

    // A scheduled check can finish after proofreading starts. In that case,
    // offer Sparkle's standard window from the menu once the user is ready.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus && idle() && settingsWindow?.attachedSheet == nil
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        reminder = !handleShowingUpdate
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { reminder = false }
    func standardUserDriverWillFinishUpdateSession() {
        clearPendingInstall()
        reminder = false
    }
}
#endif
