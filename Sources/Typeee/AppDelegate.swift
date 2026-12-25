import AppKit
import SwiftUI
import TypeeeCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel()
    private let listener = KeyListener()
    private lazy var fixes = FixController(model: model)
    private var status: NSStatusItem!
    private var window: NSWindow?
    private var watch: Task<Void, Never>?
    private var suspensions = Set<Notification.Name>()
    private var locked: Bool { !suspensions.isEmpty }
    private var lastIcon: String?
    private var checkedAccess = false
    private let launched = ContinuousClock.now
    private var startupNotice = StartupNotice()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditingCommands()
        WriteTrace.event(.launched)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        ReplacementLog.shared.onChange = { [weak self] in
            self?.lastIcon = nil
            self?.refreshMenu()
        }
        #endif
        listener.key = model.trigger
        listener.onTrigger = { [weak self] in
            guard let self, !self.locked else { return }
            self.fixes.trigger()
        }
        listener.onFirstTap = { [weak self] in
            guard let self, !self.locked else { return }
            self.fixes.prepare()
        }
        listener.onInterrupt = { [weak self] mouse in self?.fixes.interrupt(mouse: mouse) }
        listener.onKey = { [weak self] down, taps in
            guard let self, !self.locked, self.model.stage == .practice else { return }
            let misses = taps == 2 ? 0 : self.model.practiceKey.misses
            self.model.practiceKey = KeyFeedback(down: down, taps: taps, used: true, misses: misses)
        }
        listener.onMiss = { [weak self] in
            guard let self, !self.locked, self.model.stage == .practice, !self.model.working else { return }
            self.model.practiceKey.misses += 1
        }
        fixes.showSettings = { [weak self] in self?.present() }
        fixes.statusChanged = { [weak self] in self?.refreshMenu() }
        #if TYPEEE_DISTRIBUTION
        model.updates.start(whenIdle: { [weak self] in
            guard let self else { return false }
            return !locked && !model.working
        })
        #endif
        model.onChange = { [weak self] in
            guard let self else { return }
            self.listener.key = self.model.trigger
            self.refreshMenu()
            self.resize()
        }
        model.onDictionaryChange = { [weak self] in self?.fixes.interrupt(silent: true) }
        model.close = { [weak self] in self?.window?.performClose(nil) }
        model.relaunch = { [weak self] in self?.relaunch() }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(suspend), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(suspend), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(resume), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(suspend), name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(resume), name: .init("com.apple.screenIsUnlocked"), object: nil)
        center.addObserver(self, selector: #selector(resume), name: NSWorkspace.didWakeNotification, object: nil)
        checkAccess()
        refreshMenu()
        if !model.complete { present(automatically: true) }
        watch = Task {
            while !Task.isCancelled {
                let interval = Access.pollInterval(visible: window?.isVisible == true, status: model.access)
                do { try await Task.sleep(for: interval) } catch { break }
                guard !locked else { continue }
                checkAccess()
                if startupNotice.shouldOpen(model.access, complete: model.complete, elapsed: .now - launched) {
                    present(automatically: true)
                }
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard status != nil, !locked else { return }
        checkAccess()
    }

    func applicationWillTerminate(_ notification: Notification) {
        PasteboardLease.restoreOutstanding()
        listener.stop()
        fixes.interrupt(silent: true)
        watch?.cancel()
        // The built-in model's server is a child process. Don't leave it holding memory.
        LocalModelRuntime.shared.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        present()
        return true
    }

    @objc private func appChanged(_ notification: Notification) {
        if model.working { fixes.interrupt(focusChanged: true) }
    }

    @objc private func suspend(_ notification: Notification) {
        suspensions.insert(notification.name)
        listener.stop()
        fixes.interrupt(silent: true)
    }

    @objc private func resume(_ notification: Notification) {
        switch notification.name {
        case NSWorkspace.didWakeNotification: suspensions.remove(NSWorkspace.willSleepNotification)
        case NSWorkspace.sessionDidBecomeActiveNotification: suspensions.remove(NSWorkspace.sessionDidResignActiveNotification)
        default: suspensions.remove(.init("com.apple.screenIsLocked"))
        }
        if !locked { checkAccess() }
    }

    private func checkAccess() {
        guard !locked else { return }
        let trusted = AXIsProcessTrusted()
        let readable = Access.canRead()
        let next = Access.status(
            trusted: trusted, readable: readable, paused: model.paused,
            startListener: { listener.start() }
        )
        if next != .working {
            listener.stop()
            if model.access == .working { fixes.interrupt(silent: true) }
        }
        let previous = model.access
        let waiting = model.stage == .permission && model.requestedAccess && window != nil
        model.receiveAccess(next)
        if !checkedAccess || previous != next {
            checkedAccess = true
            let step: WriteTrace.Step = switch next {
            case .working: .permissionGranted
            case .broken: .permissionBroken
            case .missing: .permissionMissing
            case .shortcutUnavailable: .shortcutUnavailable
            }
            WriteTrace.event(step, .access(trusted: trusted, readable: readable, listening: listener.running, paused: model.paused))
        }
        if previous != next {
            lastIcon = nil
            refreshMenu()
            resize()
            // The user is in System Settings, where they just turned access on. Bring Setup back,
            // either to continue or to ask for the second permission.
            if waiting && (next == .working || next == .shortcutUnavailable) { present() }
        }
    }

    private func relaunch() {
        guard !model.working else { return }
        model.relaunchFailed = false
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        Task {
            do {
                let replacement = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
                guard replacement.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                    model.relaunchFailed = true
                    return
                }
                NSApp.terminate(nil)
            } catch { model.relaunchFailed = true }
        }
    }

    // Accessory apps have no default Edit menu. Route shortcuts through the
    // first responder so SecureField, TextEditor and the practice view keep native editing.
    private func installEditingCommands() {
        let main = NSMenu()
        let application = NSMenu(title: "Typeee")
        addSettingsCommands(to: application)
        application.addItem(withTitle: "Quit Typeee", action: #selector(quit), keyEquivalent: "q").target = self
        main.addItem(withTitle: "Typeee", action: nil, keyEquivalent: "").submenu = application
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }

    func addSettingsCommands(to menu: NSMenu) {
        menu.addItem(withTitle: "Settings…", action: #selector(presentFromMenu), keyEquivalent: ",").target = self
        #if TYPEEE_DISTRIBUTION
        menu.addItem(model.updates.menuItem())
        #else
        menu.addItem(withTitle: "Check for Updates…", action: #selector(openReleases), keyEquivalent: "").target = self
        #endif
    }

    #if !TYPEEE_DISTRIBUTION
    @objc private func openReleases() {
        NSWorkspace.shared.open(URL(string: "https://github.com/wozi-io/Typeee/releases")!)
    }
    #endif

    private func refreshMenu() {
        let attention = model.access != .working
        let icon = model.paused ? "Paused" : attention ? "NeedsAttention" : model.working ? "Working" : "Ready"
        let feedback = model.menuBarOnly && !attention && !model.paused ? fixes.menuStatus : nil
        let savedRecovery = feedback == nil && !attention && !model.paused ? fixes.recovery : nil
        // Transient results and saved recovery offers can share the same base icon.
        if feedback == nil && savedRecovery == nil && lastIcon == icon { return }
        lastIcon = feedback == nil && savedRecovery == nil ? icon : nil
        let label: String
        var symbol: String?
        var recovery: String?
        switch feedback {
        case .working:
            label = "Fixing…"
        case .fixed:
            label = "Fixed · Double-tap \(model.trigger.rawValue) to undo"
            symbol = "checkmark.circle.fill"
        case .unchanged:
            label = "No changes"
            symbol = "equal.circle.fill"
        case .notice(let message):
            label = message
            symbol = "info.circle.fill"
        case .failed(let message, let action, let detail), .notApplied(let message, let action, let detail):
            label = detail ?? message
            recovery = action
            symbol = "exclamationmark.triangle.fill"
        case nil:
            label = "Typeee"
        }
        if let button = status.button {
            let image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: label) }
                ?? typeeeImage("MenuBarIcon" + icon)
            image.size = NSSize(width: 18, height: 18)
            button.image = image
            let description = feedback == nil ? label : "Typeee · " + label
            button.toolTip = description
            button.setAccessibilityLabel(description)
        }
        let menu = NSMenu()
        func add(_ title: String, _ selector: Selector, _ shortcut: String = "") {
            menu.addItem(withTitle: title, action: selector, keyEquivalent: shortcut).target = self
        }
        if feedback != nil {
            let item = menu.addItem(withTitle: String(label.prefix(60)), action: nil, keyEquivalent: "")
            item.toolTip = label
            if let recovery { menu.addItem(fixes.recoveryItem(recovery)) }
            menu.addItem(.separator())
        } else if let savedRecovery {
            let item = menu.addItem(withTitle: String(savedRecovery.reason.prefix(60)), action: nil, keyEquivalent: "")
            item.toolTip = savedRecovery.detail
            menu.addItem(fixes.recoveryItem(savedRecovery.button, perform: savedRecovery.perform))
            menu.addItem(.separator())
        }
        if attention {
            add("Fix Typeee’s Access…", #selector(presentFromMenu))
            menu.addItem(.separator())
        }
        add(model.paused ? "Resume Typeee" : "Pause Typeee", #selector(pause))
        addSettingsCommands(to: menu)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        addDebugMenu(to: menu)
        #endif
        menu.addItem(.separator())
        add("Quit Typeee", #selector(quit), "q")
        status.menu = menu
    }

    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
    private func addDebugMenu(to menu: NSMenu) {
        let log = ReplacementLog.shared
        guard log.isEnabled || log.hasFile || log.fileError else { return }
        let submenu = NSMenu(title: "Debug Log")
        menu.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        if log.fileError {
            submenu.addItem(withTitle: "Couldn’t update the local log", action: nil, keyEquivalent: "").isEnabled = false
            submenu.addItem(.separator())
        }
        if log.hasFile {
            submenu.addItem(withTitle: "Open Log", action: #selector(openLog), keyEquivalent: "").target = self
            submenu.addItem(withTitle: "Show in Finder", action: #selector(revealLog), keyEquivalent: "").target = self
            submenu.addItem(withTitle: "Copy Path", action: #selector(copyLogPath), keyEquivalent: "").target = self
            submenu.addItem(withTitle: "Delete Log…", action: #selector(deleteLog), keyEquivalent: "").target = self
        } else {
            submenu.addItem(withTitle: "No log yet", action: nil, keyEquivalent: "").isEnabled = false
        }
    }

    @objc private func openLog() { ReplacementLog.shared.openInTextEdit() }
    @objc private func revealLog() { ReplacementLog.shared.reveal() }
    @objc private func copyLogPath() { ReplacementLog.shared.copyPath() }
    @objc private func deleteLog() {
        let alert = NSAlert()
        alert.messageText = "Delete the debug log?"
        alert.informativeText = ReplacementLog.shared.deletionMessage
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete Log").hasDestructiveAction = true
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn { ReplacementLog.shared.delete() }
    }
    #endif

    @objc private func pause() {
        model.paused.toggle()
        if model.paused { listener.stop(); fixes.interrupt(silent: true) }
        else { checkAccess() }
        refreshMenu()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func presentFromMenu() {
        // Let the status menu finish restoring focus before requesting it for Settings.
        DispatchQueue.main.async { [weak self] in self?.present() }
    }

    private func present(automatically: Bool = false) {
        if model.complete { model.stage = .settings }
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 460),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Typeee"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            #if TYPEEE_DISTRIBUTION
            model.updates.settingsWindow = window
            #endif
            let host = NSHostingView(rootView: RootView(model: model))
            host.sizingOptions = []
            host.safeAreaRegions = []
            window.contentView = host
            self.window = window
            resize()
            window.center()
        }
        guard let window else { return }
        resize()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if automatically {
            NSApp.activate()
        } else {
            // An accessory app can be visible without taking keyboard focus from the editor.
            NSApp.activate(ignoringOtherApps: true)
            if !NSApp.isActive { window.orderFrontRegardless() }
        }
        if model.stage == .practice, let field = model.practiceView { window.makeFirstResponder(field) }
    }

    private func resize() {
        guard let window else { return }
        let settings = model.stage == .settings
        window.title = settings ? "Typeee Settings" : "Typeee"
        let height = settings ? SettingsPage.height(for: model.access) : 460
        let old = window.frame
        window.setFrame(NSRect(x: old.midX - 240, y: old.maxY - height, width: 480, height: height), display: true)
    }

    func windowWillClose(_ notification: Notification) {
        self.window = nil
        if model.complete {
            model.stage = .settings
        }
    }
}

