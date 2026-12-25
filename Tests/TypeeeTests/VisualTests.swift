#if DEBUG
import AppKit
import SwiftUI
import Testing
import TypeeeCore
@testable import Typeee

@MainActor
@Test func hudFitsContentAndStaysCentred() throws {
    _ = NSApplication.shared
    let hud = HUD()
    let content = hud.preview(.working)
    let panel = try #require(content.window)
    let material = try #require(panel.contentView)
    #expect(!panel.canBecomeKey && !panel.canBecomeMain)
    if #available(macOS 27, *) {
        let glass = try #require(material as? NSGlassEffectView)
        #expect(glass.contentView === content)
        #expect(glass.style == .regular)
        #expect(glass.cornerRadius == 16)
    } else {
        let frost = try #require(material as? NSVisualEffectView)
        #expect(frost.material == .popover)
        #expect(frost.blendingMode == .behindWindow)
    }

    let button = try #require(content.subviews.compactMap { $0 as? NSButton }.first)
    let title = try #require(content.subviews.compactMap { $0 as? NSTextField }.first)
    #expect(button.isHidden)
    let workingSize = panel.frame.size
    let avatar = try #require(content.subviews.compactMap { $0 as? HUDFace }.first)
    let place = avatar.frame
    let top = panel.frame.maxY
    // The preview screen is 1440 points wide. Windows sit on whole points, so allow half a point.
    #expect(abs(panel.frame.midX - 720) <= 0.5)
    #expect(workingSize.height == 48)
    #expect(workingSize.width == 50 + ceil(title.intrinsicContentSize.width) + 16)
    #expect(!panel.hasShadow)
    let states: [HUD.State] = [
        .fixed, .unchanged, .notice("Original restored"), .notice("Cancelled"),
        .notApplied("Select text first", detail: "Select text and try again."),
        .notApplied("Text changed", "Copy Original"), .notApplied("Not applied", "Copy Fix"),
        .failed("Your OpenAI key isn’t working", "Check API Key"), .failed("You’re offline", nil),
    ]
    for state in states {
        _ = hud.preview(state)
        material.layoutSubtreeIfNeeded()
        #expect(abs(panel.frame.midX - 720) <= 0.5)
        #expect(panel.frame.maxY == top && panel.frame.height == 48)
        #expect(avatar.frame == place)
        if !title.isHidden {
            // Allow for the cell insets so short labels such as “Fixed” never truncate.
            #expect(title.frame.width >= title.intrinsicContentSize.width + 4)
        }
        if button.isHidden {
            #expect(panel.frame.width == 50 + ceil(title.intrinsicContentSize.width) + 16)
        } else {
            // Every action HUD keeps a visible reason before its button.
            #expect(!title.isHidden && !title.stringValue.isEmpty)
            #expect(button.frame.minX > title.frame.minX)
            #expect(button.frame.maxX == panel.frame.width)
            let hit = NSPoint(x: button.frame.midX, y: button.frame.midY)
            #expect(material.hitTest(content.convert(hit, to: material.superview)) === button)
        }
    }
    for phase in [0.0, 0.5, 0.95] {
        let working = hud.preview(.working, phase: phase)
        #expect(working.subviews.compactMap { ($0 as? NSTextField)?.stringValue } == ["Fixing…"])
        #expect(panel.frame.size == workingSize && button.isHidden)
    }
    var acted = false
    hud.onAction = { acted = true }
    hud.triggerName = "Left Option"
    hud.learned = "Typeee"
    let fixed = hud.preview(.fixed)
    material.layoutSubtreeIfNeeded()
    #expect(fixed === content)
    #expect(panel.contentView === material)
    #expect(content.bounds.size == material.bounds.size)
    #expect(content.bounds.height == workingSize.height)
    #expect(content.bounds.width > workingSize.width)
    #expect(content.subviews.compactMap { ($0 as? NSTextField)?.stringValue } == ["Fixed · Saving Typeee"])
    #expect(!button.isHidden && button.title == "Undo")
    #expect(button.accessibilityHelp() == "Double-tap Left Option to undo")
    #expect(title.toolTip == "Saving Typeee")
    #expect(title.accessibilityHelp() == title.toolTip)
    let point = NSPoint(x: button.frame.midX, y: button.frame.midY)
    #expect(material.hitTest(content.convert(point, to: material.superview)) === button)
    button.performClick(nil)
    #expect(acted)
    _ = hud.preview(.working)
    #expect(title.toolTip == nil && title.accessibilityHelp() == nil)
    #expect(button.isHidden && button.toolTip == nil && button.accessibilityHelp() == nil)
    #expect(!panel.isVisible)
}

@MainActor
@Test func hudGrowsFromTheMiddle() async throws {
    _ = NSApplication.shared
    let name = "TypeeeTests." + UUID().uuidString
    let preferences = try #require(UserDefaults(suiteName: name))
    defer { preferences.removePersistentDomain(forName: name) }
    let screen = try #require(NSScreen.screens.first)
    let hud = HUD(preferences: preferences)
    let panel = try #require(hud.preview(.fixed).window)
    let fixed = panel.frame.width
    _ = hud.preview(.working)
    let working = panel.frame.width
    let moving = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    func settle(_ duration: Duration) async throws {
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            #expect(abs(panel.frame.midX - screen.visibleFrame.midX) <= 0.5)
            #expect(panel.frame.maxY == screen.frame.maxY - 200)
            try await Task.sleep(for: .milliseconds(4))
        }
    }

    hud.show(.working, near: screen.frame)
    try await settle(.milliseconds(60))
    #expect(panel.frame.width == working)
    hud.show(.fixed, near: screen.frame)
    // The resize starts from the current width instead of jumping to the new one.
    #expect(panel.frame.width == (moving ? working : fixed))
    // Interrupt the growth, then let it finish.
    try await settle(.milliseconds(60))
    let interrupted = panel.frame.width
    hud.show(.working, near: screen.frame)
    #expect(panel.frame.width == (moving ? interrupted : working))
    try await settle(.milliseconds(400))
    #expect(panel.frame.width == working)
    hud.show(.fixed, near: screen.frame)
    try await settle(.milliseconds(400))
    #expect(panel.frame.width == fixed)
    hud.hide()
    try await Task.sleep(for: .milliseconds(200))
    #expect(!panel.isVisible)
}

@MainActor
@Test func hudDragsVerticallyAndRemembersItsPlace() throws {
    _ = NSApplication.shared
    let name = "TypeeeTests." + UUID().uuidString
    let preferences = try #require(UserDefaults(suiteName: name))
    defer { preferences.removePersistentDomain(forName: name) }
    let laptop = NSRect(x: 0, y: 0, width: 1470, height: 956)
    let display = NSRect(x: -738, y: 956, width: 2560, height: 1440)
    let hud = HUD(preferences: preferences)
    let content = hud.preview(.working, screen: laptop)
    let panel = try #require(content.window)
    #expect(panel.frame.maxY == laptop.maxY - 200)

    // Every point except the button starts a drag, even over the label and the avatar.
    let material = try #require(panel.contentView)
    for view in content.subviews where !view.isHidden {
        let point = NSPoint(x: view.frame.midX, y: view.frame.midY)
        #expect(material.hitTest(content.convert(point, to: material.superview)) === content)
    }
    #expect(content.acceptsFirstMouse(for: nil))

    // A press that doesn't move keeps the default.
    hud.beginDrag(at: 740)
    #expect(HUD.dragging && hud.containsMouse)
    hud.endDrag()
    #expect(!HUD.dragging && preferences.object(forKey: "hudOffset") == nil)

    // The panel follows the pointer, and a new state keeps the place mid-drag.
    hud.beginDrag(at: 740)
    hud.drag(to: 690)
    #expect(panel.frame.maxY == laptop.maxY - 250)
    _ = hud.preview(.fixed, screen: laptop)
    #expect(abs(panel.frame.midX - laptop.midX) <= 0.5 && panel.frame.maxY == laptop.maxY - 250)
    // It stays on the screen, and comes back with the pointer.
    hud.drag(to: 5000)
    #expect(panel.frame.maxY == laptop.maxY - 8)
    hud.drag(to: -5000)
    #expect(panel.frame.minY == laptop.minY + 8)
    hud.drag(to: 690)
    #expect(panel.frame.maxY == laptop.maxY - 250)
    hud.endDrag()
    hud.drag(to: 100)
    #expect(panel.frame.maxY == laptop.maxY - 250)

    // The next launch and a taller screen measure from the same edge.
    let next = HUD(preferences: preferences)
    let moved = try #require(next.preview(.working, screen: display).window)
    #expect(moved.frame.maxY == display.maxY - 250)
    #expect(abs(moved.frame.midX - display.midX) <= 0.5)
    next.beginDrag(at: 0)
    next.drag(to: -5000)
    next.endDrag()
    #expect(moved.frame.minY == display.minY + 8)
    _ = next.preview(.working, screen: laptop)
    #expect(moved.frame.minY == laptop.minY + 8)
}

@MainActor
@Test func hudAnchorsBelowSetupAndAnnouncesStatesToVoiceOver() throws {
    _ = NSApplication.shared
    let name = "TypeeeTests." + UUID().uuidString
    let preferences = try #require(UserDefaults(suiteName: name))
    defer { preferences.removePersistentDomain(forName: name) }
    let screen = NSRect(x: 0, y: 0, width: 1470, height: 956)
    let setupWindow = NSRect(x: 495, y: 248, width: 480, height: 460)
    let hud = HUD(preferences: preferences)

    // Sits 26 pt below the Setup window without changing the saved user hudOffset.
    let anchored = try #require(hud.preview(.working, screen: screen, below: setupWindow).window)
    #expect(anchored.frame.maxY == setupWindow.minY - 26)
    #expect(abs(anchored.frame.midX - setupWindow.midX) <= 0.5)
    #expect(preferences.object(forKey: "hudOffset") == nil)

    // Falls back above the window when there isn't room below it.
    let lowWindow = NSRect(x: 495, y: 20, width: 480, height: 460)
    let above = try #require(hud.preview(.working, screen: screen, below: lowWindow).window)
    #expect(above.frame.minY == lowWindow.maxY + 26)

    // Live show posts clear VoiceOver announcements.
    var spoken: [(String, NSAccessibilityPriorityLevel)] = []
    hud.announce = { spoken.append(($0, $1)) }
    hud.triggerName = "Left Option"
    hud.learned = "Typeee"
    hud.show(.fixed, near: screen)
    hud.show(.notApplied("Stopped partway", "Copy Original", detail: "The fix stopped partway. Check your text."), near: screen)
    hud.hide()
    #expect(spoken.count == 2)
    #expect(spoken[0].0 == "Fixed · Saving Typeee. Double-tap Left Option to undo." && spoken[0].1 == .high)
    #expect(spoken[1].0 == "The fix stopped partway. Check your text. Copy Original." && spoken[1].1 == .high)
}

/// Run with TYPEEE_RENDER_UI=1 swift test --filter VisualTests.
/// Renders only in-process views in hidden windows. No screen capture or credentials required.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TYPEEE_RENDER_UI"] == "1"))
struct VisualTests {
    @Test func renderWindows() async throws {
        _ = NSApplication.shared
        let output = FileManager.default.temporaryDirectory.appending(path: "Typeee-UI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        print("Typeee previews at \(output.path)")
        let suite = "Typeee.VisualTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = output.appending(path: "Words")
        defer { try? FileManager.default.removeItem(at: directory) }
        let models = output.appending(path: "Models")
        defer { try? FileManager.default.removeItem(at: models) }
        let model = AppModel(preferences: defaults, credentials: PreviewCredentials(), wordsDirectory: directory,
                             localReady: true, localStore: LocalModelStore(root: models))
        model.launchAtLogin = true
        let names = ["Aadhya", "Aarav", "Aditya", "Aiko", "Ainsley", "Akari", "Alina", "Amara", "Anika", "Anushka", "Arjun"]
        let vocabulary = try #require(Vocabulary(spellings: names))
        try model.saveDictionary(vocabulary)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let settingsHeight: CGFloat = 438
        #else
        let settingsHeight: CGFloat = 396
        #endif
        let pages: [(String, Stage, AccessStatus, Preset, CGFloat)] = [
            ("permission", .permission, .missing, .openAI, 460),
            ("permission-waiting", .permission, .missing, .openAI, 460),
            ("permission-broken", .permission, .broken, .openAI, 460),
            ("permission-shortcut", .permission, .shortcutUnavailable, .openAI, 460),
            ("permission-shortcut-waiting", .permission, .shortcutUnavailable, .openAI, 460),
            ("provider", .provider, .working, .openAI, 460),
            ("provider-local", .provider, .working, .local, 460),
            ("provider-apple", .provider, .working, .foundationModels, 460),
            ("provider-codex", .provider, .working, .codex, 460),
            ("provider-claude", .provider, .working, .claudeCode, 460),
            ("bedrock", .provider, .working, .bedrock, 460),
            ("bedrock-file", .provider, .working, .bedrock, 460),
            ("custom", .provider, .working, .custom, 460),
            ("practice", .practice, .working, .openAI, 460),
            ("practice-misses", .practice, .working, .openAI, 460),
            ("finished", .finished, .working, .openAI, 460),
            ("settings", .settings, .working, .openAI, settingsHeight),
            ("settings-apple", .settings, .working, .foundationModels, settingsHeight),
            ("access-help", .settings, .broken, .openAI, settingsHeight + 120),
            ("access-retry", .settings, .missing, .openAI, settingsHeight + 120),
            ("access-shortcut", .settings, .shortcutUnavailable, .openAI, settingsHeight + 120),
        ]
        for dark in [false, true] {
            let theme = dark ? "dark" : "light"
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (name, stage, access, preset, height) in pages {
                model.stage = stage
                model.access = access
                model.requestedAccess = access != .working && name != "permission" && !name.hasSuffix("-shortcut")
                model.preset = preset
                model.provider = preset.defaults
                if name == "bedrock-file" { model.provider.keyFile = NSHomeDirectory() + "/.config/example/providers.yaml" }
                if name == "practice-misses" { model.practiceKey = KeyFeedback(down: false, taps: 0, used: true, misses: 3) }
                if name == "provider-local" { model.localDownload = .missing }
                model.provider.instructions = "Use British spelling. Keep my lowercase “i” in casual messages."
                if stage == .settings { #expect(SettingsPage.height(for: access) == height) }
                let size = NSSize(width: 480, height: height)
                // Forcing an active appearance on a hidden window can blank glass button snapshots.
                let content = RootView(model: model).environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.appearsActive, stage == .settings)
                let host = NSHostingView(rootView: content)
                host.sizingOptions = []
                host.safeAreaRegions = []
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.appearance = appearance
                window.contentView = host
                window.setFrame(NSRect(origin: .zero, size: size), display: false)
                try await Task.sleep(for: .milliseconds(35))
                if stage == .finished {
                    // Fix the sentence the way a correction does, while practice is still running.
                    let field = try #require(model.practiceView)
                    model.stage = .practice
                    model.working = true
                    field.replaceCharacters(in: NSRange(location: 0, length: field.string.utf16.count),
                        with: "Typeee fixes the words you mistype, so you can keep your hands on the keyboard.")
                    field.didChangeText()
                    model.working = false
                    model.stage = .finished
                    try await Task.sleep(for: .milliseconds(700))
                }
                #expect(host.bounds.size == size)
                try snapshot(host, to: output.appending(path: "\(name)-\(theme).png"))
                #expect(!window.isVisible)
                window.close()
            }

            func renderSheet(_ name: String, _ view: some View) async throws {
                let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.appearsActive, true))
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = appearance
                window.contentView = host
                try await Task.sleep(for: .milliseconds(50))
                window.setContentSize(host.fittingSize)
                #expect(host.bounds.width == 440)
                try snapshot(host, to: output.appending(path: "\(name)-\(theme).png"))
                window.close()
            }

            model.access = .working
            try await renderSheet("style", WritingStyleSheet(model: model))
            try await renderSheet("about", AboutSheet(model: model))
            #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
            let log = ReplacementLog(directory: output.appending(path: "Logs"), enabled: false)
            try await renderSheet("log-off", DebugLogSheet(log: log))
            log.setEnabled(true)
            try await renderSheet("log-on", DebugLogSheet(log: log))
            log.delete()
            #endif
            try await renderSheet("dictionary", WordsSheet(model: model))
            try await renderSheet("paste", PasteWordsSheet(existing: ["Aiko"],
                text: "Tanjong\nAiko\nTypeee\nKira42\nYūki") { _ in })
            for preset in Preset.allCases {
                model.preset = preset
                model.provider = preset.defaults
                if preset == .openAI { model.provider.model = "gpt-4.1-mini" }
                if preset == .claudeCode { model.provider.model = "sonnet" }
                if preset == .openRouter {
                    model.provider.model = "openai/gpt-4.1-mini"
                    model.provider.extraJSON = "{}"
                    try model.saveDictionary(Vocabulary())
                    try await renderSheet("empty-dictionary", WordsSheet(model: model))
                    try model.saveDictionary(vocabulary)
                }
                try await renderSheet("sheet-" + preset.rawValue, ProviderForm(model: model, setup: false))
                if preset == .local {
                    model.localDownload = .downloading(DownloadProgress(written: 1_200_000_000, total: 2_750_000_000, secondsLeft: 360))
                    try await renderSheet("sheet-local-downloading", ProviderForm(model: model, setup: false))
                    model.localDownload = .installed
                    try await renderSheet("sheet-local-installed", ProviderForm(model: model, setup: false))
                    model.localDownload = .missing
                }
                if preset == .bedrock {
                    model.provider.keyFile = NSHomeDirectory() + "/.config/example/providers.yaml"
                    try await renderSheet("sheet-bedrock-file", ProviderForm(model: model, setup: false))
                }
            }

            let help = NSHostingView(rootView: AppleModelHelp(finish: "Connect").background(Color(nsColor: .windowBackgroundColor)))
            let helpWindow = NSWindow(contentRect: NSRect(origin: .zero, size: help.fittingSize),
                                      styleMask: .borderless, backing: .buffered, defer: false)
            helpWindow.isReleasedWhenClosed = false
            helpWindow.appearance = appearance
            helpWindow.contentView = help
            try snapshot(help, to: output.appending(path: "apple-help-\(theme).png"))
            helpWindow.close()

            let hud = HUD()
            let states: [(String, HUD.State)] = [
                ("working", .working),
                ("fixed", .fixed),
                ("fixed-saving", .fixed),
                ("saving", .unchanged),
                ("unchanged", .unchanged),
                ("cancelled", .notice("Cancelled")),
                ("not-applied", .notApplied("Can’t replace text here", "Copy Fix")),
                ("error", .failed("Your OpenAI key isn’t working", "Check API Key")),
            ]
            for (name, state) in states {
                let saving = name == "fixed-saving" || name == "saving"
                if saving { hud.learned = "Typeee" }
                let view = hud.preview(state, appearance: appearance)
                #expect(view.window?.isVisible == false)
                #expect(view.bounds.height == 48)
                let labels = view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
                let help = view.subviews.compactMap { ($0 as? NSTextField)?.toolTip }
                #expect(help.contains("Saving Typeee") == saving)
                #expect(view.bounds.width == view.window?.frame.width)
                #expect(hud.learned == nil)
                if case .working = state { #expect(labels == "Fixing…") }
                if case .unchanged = state { #expect(labels == (saving ? "No changes · Saving Typeee" : "No changes")) }
                let material = try #require(view.window?.contentView)
                try snapshot(material, to: output.appending(path: "hud-\(name)-\(theme).png"))
            }

            let icons = NSView(frame: NSRect(x: 0, y: 0, width: 144, height: 32))
            icons.wantsLayer = true
            icons.layer?.backgroundColor = NSColor(white: dark ? 0.14 : 0.94, alpha: 1).cgColor
            let iconWindow = NSWindow(contentRect: icons.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            iconWindow.appearance = appearance
            iconWindow.isReleasedWhenClosed = false
            iconWindow.contentView = icons
            for (i, name) in ["Ready", "Working", "Paused", "NeedsAttention"].enumerated() {
                let icon = NSImageView(image: typeeeImage("MenuBarIcon" + name))
                icon.frame = NSRect(x: 9 + 36 * i, y: 7, width: 18, height: 18)
                icons.addSubview(icon)
            }
            try snapshot(icons, to: output.appending(path: "menu-\(theme).png"))
            iconWindow.close()
        }
    }

    private func snapshot(_ view: NSView, to file: URL) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let center = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        #expect(center.alphaComponent > 0, "Blank preview in \(file.lastPathComponent)")
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: file, options: .atomic)
    }
}

private struct PreviewCredentials: CredentialStore {
    func read(_ identity: String) throws -> String {
        identity == "vocabulary-key-v1" ? Data(repeating: 5, count: 32).base64EncodedString() : "preview-only"
    }
    func save(_ key: String, for identity: String) throws { throw CredentialError.unavailable }
}
#endif
