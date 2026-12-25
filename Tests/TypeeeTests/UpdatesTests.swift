import AppKit
import Testing
@testable import Typeee

@MainActor
private final class FakeUpdates: UpdateService {
    let feed: URL
    var override = URL(string: "https://old.invalid/appcast.xml")
    var feedURL: URL? { override ?? feed }
    var sendsSystemProfile = true
    var automaticallyChecksForUpdates = false
    var canCheckForUpdates = true
    var fail = false
    var busy = false
    var starts = 0
    var checks = 0

    init(_ feed: String) {
        self.feed = URL(string: feed)!
    }

    func clearFeedURLFromUserDefaults() -> URL? {
        defer { override = nil }
        return override
    }

    func start() throws {
        starts += 1
        #expect(override == nil)
        #expect(!sendsSystemProfile)
        if fail { throw URLError(.badURL) }
    }

    func checkForUpdates() { checks += 1 }
}

@MainActor
struct UpdatesTests {
    @Test func updateCommandIsNextToSettings() throws {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        let menu = NSMenu()
        delegate.addSettingsCommands(to: menu)
        menu.update()
        #expect(menu.items.map(\.title) == ["Settings…", "Check for Updates…"])
        #expect(menu.items.first?.keyEquivalent == ",")
        let item = try #require(menu.item(withTitle: "Check for Updates…"))
        #expect(item.action != nil && item.target != nil)
        #if TYPEEE_DISTRIBUTION
        #expect(!item.isEnabled) // Sparkle hasn't started.
        #else
        #expect(item.isEnabled)
        #endif
    }

    @Test func menuChecksLiveAvailabilityAndRunsTheUpdater() {
        _ = NSApplication.shared
        let updates = Updates()
        let service = FakeUpdates(updates.channel.feed)
        updates.start(service, whenIdle: { !service.busy })
        let menu = NSMenu()
        let item = updates.menuItem()
        menu.addItem(item)
        menu.update()
        #expect(item.isEnabled)
        menu.performActionForItem(at: 0)
        #expect(service.checks == 1)

        service.busy = true
        menu.update()
        #expect(!item.isEnabled)
        service.busy = false
        service.canCheckForUpdates = false
        menu.update()
        #expect(!item.isEnabled)
        service.canCheckForUpdates = true
        menu.update()
        #expect(item.isEnabled)
    }

    @Test func onlyExplicitTestBuildsSelectTheTestChannel() {
        for value in [nil, "stable", "", "TEST", "unknown"] {
            #expect(UpdateChannel(value).allowed.isEmpty)
            #expect(UpdateChannel(value).feed == "https://raw.githubusercontent.com/wozi-io/Typeee/gh-pages/v2/appcast.xml")
        }
        #expect(UpdateChannel("test").allowed == ["test"])
        #expect(UpdateChannel("test").feed == "https://raw.githubusercontent.com/wozi-io/Typeee/gh-pages/v2/test/appcast.xml")
    }

    @Test func namesEachBuildLikeItsRelease() {
        #expect(UpdateChannel("test").appName(version: "2.0.0", build: "29") == "Typeee 2.0.0 Beta 29")
        #expect(UpdateChannel("stable").appName(version: "2.0.0", build: "30") == "Typeee 2.0.0 (30)")
    }

    @Test(arguments: [true, false])
    func retainsEffectivePreferenceAndRefusesChecksDuringFixes(automatic: Bool) throws {
        let updates = Updates()
        let service = FakeUpdates(updates.channel.feed)
        service.automaticallyChecksForUpdates = automatic
        updates.start(service, whenIdle: { !service.busy })
        #expect(!updates.unavailable && updates.canCheck)
        #expect(updates.automatic == automatic)
        #expect(service.starts == 1 && service.checks == 0)
        service.busy = true
        #expect(throws: CancellationError.self) { try updates.permitCheck() }
        updates.check()
        updates.setAutomatic(!automatic)
        #expect(service.automaticallyChecksForUpdates == automatic && service.checks == 0)
        service.busy = false
        try updates.permitCheck()
        updates.setAutomatic(!automatic)
        #expect(updates.automatic != automatic)
        #expect(service.automaticallyChecksForUpdates == updates.automatic)
        updates.check()
        service.canCheckForUpdates = false
        updates.check()
        #expect(service.checks == 1)
    }

    @Test(arguments: [true, false])
    func unavailableOrUnexpectedFeedDisablesUpdater(unexpected: Bool) {
        let updates = Updates()
        let service = FakeUpdates(unexpected ? "https://other.invalid/appcast.xml" : updates.channel.feed)
        service.fail = true
        updates.start(service, whenIdle: { true })
        #expect(updates.unavailable && !updates.canCheck)
        updates.check()
        updates.setAutomatic(true)
        #expect(service.starts == (unexpected ? 0 : 1))
        #expect(!service.automaticallyChecksForUpdates && service.checks == 0)
    }

    @Test func relaunchContinuesAtOnceWithoutAnOpenSheet() {
        _ = NSApplication.shared
        let updates = Updates()
        var installs = 0
        #expect(!updates.postponeRelaunch { installs += 1 }) // Settings never opened.
        let window = panel()
        updates.settingsWindow = window
        #expect(!updates.postponeRelaunch { installs += 1 })
        #expect(installs == 0) // Sparkle continues by itself.
    }

    // macOS refuses to quit an app with an open sheet, so the update waits for it.
    @Test func relaunchWaitsForTheOutermostSheet() async throws {
        _ = NSApplication.shared
        let updates = Updates()
        let service = FakeUpdates(updates.channel.feed)
        updates.start(service, whenIdle: { true })
        let window = panel(), sheet = panel(), nested = panel()
        updates.settingsWindow = window
        window.orderFront(nil)
        defer { window.close() }
        window.beginSheet(sheet, completionHandler: nil)
        sheet.beginSheet(nested, completionHandler: nil)
        try await wait { window.attachedSheet === sheet && sheet.attachedSheet === nested }

        var installs = 0
        #expect(updates.postponeRelaunch { installs += 1 })
        #expect(!updates.canCheck)
        try await wait { nested.attachedSheet != nil }
        nested.endSheet(try #require(nested.attachedSheet)) // The explanation.
        try await wait { nested.attachedSheet == nil }
        sheet.endSheet(nested)
        try await wait { sheet.attachedSheet == nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect(installs == 0)

        window.endSheet(sheet)
        try await wait { installs == 1 }
        #expect(updates.canCheck)
        window.beginSheet(sheet, completionHandler: nil)
        try await wait { window.attachedSheet === sheet }
        window.endSheet(sheet)
        try await wait { window.attachedSheet == nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect(installs == 1)
    }

    @Test func endedUpdateSessionCancelsTheWaitingRelaunch() async throws {
        _ = NSApplication.shared
        let updates = Updates()
        let window = panel(), sheet = panel()
        updates.settingsWindow = window
        window.orderFront(nil)
        defer { window.close() }
        window.beginSheet(sheet, completionHandler: nil)
        try await wait { window.attachedSheet === sheet }
        var installs = 0
        #expect(updates.postponeRelaunch { installs += 1 })
        try await wait { sheet.attachedSheet != nil }
        updates.clearPendingInstall()
        sheet.endSheet(try #require(sheet.attachedSheet))
        try await wait { sheet.attachedSheet == nil }
        window.endSheet(sheet)
        try await wait { window.attachedSheet == nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect(installs == 0)
    }

    private func panel() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<150 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(done())
    }

    @Test func v2SetupAndSettingsNeverInheritOrOverwriteV1() throws {
        let id = "TypeeeTests." + UUID().uuidString
        let legacy = try #require(UserDefaults(suiteName: id))
        let current = AppModel.settingsDomain(bundleID: id)
        defer {
            legacy.removePersistentDomain(forName: id)
            current.removePersistentDomain(forName: id + ".v2.settings")
        }
        legacy.set(true, forKey: "complete")
        legacy.set(true, forKey: "learning")
        legacy.set(false, forKey: "dictionaryEnabled")
        legacy.set("Old", forKey: "preset")
        // Neither on-device model, so the default doesn't depend on which Mac runs the test.
        let model = AppModel(preferences: current, appleReady: false, localReady: false)
        #expect(!model.complete && model.stage == .permission)
        #expect(!model.learning && model.dictionaryEnabled && model.preset == .openAI)
        model.acceptPractice()
        model.preset = .bedrock
        #expect(AppModel(preferences: AppModel.settingsDomain(bundleID: id)).complete)
        #expect(legacy.string(forKey: "preset") == "Old" && legacy.bool(forKey: "complete"))
    }
}
