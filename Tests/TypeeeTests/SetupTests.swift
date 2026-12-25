import AppKit
import SwiftUI
import Testing
import TypeeeCore
@testable import Typeee

/// Setup as people use it: one hidden window, driven through the model and the keyboard.
@MainActor
final class SetupWindow {
    let model: AppModel
    let window: NSWindow
    let host: NSHostingView<AnyView>
    private(set) var accessRequests = 0
    private let suite = "Typeee.SetupTests." + UUID().uuidString
    private let defaults: UserDefaults

    init(appleReady: Bool = false, keys: any CredentialStore = SetupKeys(), appearance: NSAppearance? = nil,
         localReady: Bool = false, localStore: LocalModelStore? = nil, localModel: LocalModel = .standard,
         localRuntime: LocalRuntime = .pinned, localDownloads: URLSessionConfiguration? = nil) throws {
        _ = NSApplication.shared
        defaults = try #require(UserDefaults(suiteName: suite))
        // Never touch the real Application Support folder from a test.
        let store = localStore ?? LocalModelStore(root: FileManager.default.temporaryDirectory
            .appending(component: "TypeeeModels-" + UUID().uuidString))
        model = AppModel(preferences: defaults, credentials: keys, appleReady: appleReady, localReady: localReady,
                         localStore: store, localModel: localModel, localRuntime: localRuntime,
                         localDownloads: localDownloads)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 460),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = appearance
        host = NSHostingView(rootView: AnyView(RootView(model: model)))
        host.sizingOptions = []
        host.safeAreaRegions = []
        window.contentView = host
        window.setFrame(NSRect(x: 0, y: 0, width: 480, height: 460), display: false)
        // Return presses the main button, which would otherwise open System Settings on this Mac.
        model.askForAccess = { [weak self] _ in self?.accessRequests += 1 }
        model.sendSample = { _, _, _ in throw ProviderError.offline }
        model.warmLocalModel = { _ in }
        model.relaunch = nil
    }

    func close() {
        window.close()
        defaults.removePersistentDomain(forName: suite)
    }

    /// Other tests share the main thread, so allow far longer than any of this needs.
    func wait(_ seconds: Double = 15, until done: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !done() && .now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        return done()
    }

    /// Presses until the result shows, because a button can appear a frame after the model changes.
    func press(_ key: () -> Bool, until done: () -> Bool) async -> Bool {
        await wait { done() || (key() && done()) }
    }

    @discardableResult
    func press(_ key: String, code: UInt16) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        return window.performKeyEquivalent(with: event)
    }
    @discardableResult func pressReturn() -> Bool { press("\r", code: 36) }
    @discardableResult func pressEscape() -> Bool { press("\u{1b}", code: 53) }
}

final class SetupKeys: CredentialStore, @unchecked Sendable {
    var keys: [String: String] = [:]
    func read(_ identity: String) throws -> String { keys[identity] ?? "" }
    func save(_ key: String, for identity: String) throws { keys[identity] = key }
}

@MainActor
struct SetupTests {
    private static let openAI = {
        var settings = Preset.openAI.defaults
        settings.model = "gpt-4.1-mini"
        return settings
    }()

    @Test func returnTestsThenContinuesAndEscapeStops() async throws {
        let setup = try SetupWindow()
        defer { setup.close() }
        // Needs no key, and unlike Apple's model it looks the same on every Mac.
        setup.model.provider = Preset.codex.defaults
        setup.model.preset = .codex
        var sent = 0, stopped = 0
        setup.model.sendSample = { _, _, _ in
            sent += 1
            guard sent == 1 else { return "I received the message." }
            do { try await Task.sleep(for: .seconds(60)) } catch { stopped += 1; throw error }
            return ""
        }
        setup.model.receiveAccess(.working)
        #expect(setup.model.stage == .provider)
        #expect(await setup.press(setup.pressReturn) { sent == 1 })
        #expect(await setup.press(setup.pressEscape) { stopped == 1 })
        #expect(setup.model.stage == .provider)
        #expect(await setup.press(setup.pressReturn) { sent == 2 })
        // The reply turns Test into Continue. Only another press moves on.
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.model.stage == .provider)
        #expect(await setup.press(setup.pressReturn) { setup.model.stage == .practice })
        #expect(sent == 2)
        #expect(setup.model.preset == .codex)
    }

    @Test func returnAsksForAccessAndSetupContinuesByItself() async throws {
        let setup = try SetupWindow()
        defer { setup.close() }
        #expect(await setup.press(setup.pressReturn) { setup.accessRequests == 1 })
        #expect(setup.model.waitingForAccess && setup.model.stage == .permission)
        setup.model.receiveAccess(.working)
        #expect(!setup.model.waitingForAccess && setup.model.stage == .provider)
    }

    @Test func newInstallStartsWithAppleOnlyWhenThisMacCanRunIt() throws {
        let name = "Typeee.SetupTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func open(_ ready: Bool) -> AppModel {
            AppModel(preferences: defaults, credentials: SetupKeys(), appleReady: ready, localReady: false)
        }
        #expect(open(true).preset == .foundationModels)
        #expect(open(true).provider == Preset.foundationModels.defaults)
        #expect(open(false).preset == .openAI)
        // Someone who already chose a provider keeps it.
        try open(false).connect(Self.openAI, preset: .openAI, key: "key")
        #expect(open(true).preset == .openAI)
        #expect(open(true).provider == Self.openAI)
    }

    @Test func newInstallStartsWithTheBuiltInModelWhenThisMacCanRunIt() throws {
        let name = "Typeee.SetupTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let models = FileManager.default.temporaryDirectory.appending(component: "TypeeeModels-" + UUID().uuidString)
        func open(apple: Bool, local: Bool) -> AppModel {
            AppModel(preferences: defaults, credentials: SetupKeys(), appleReady: apple, localReady: local,
                     localStore: LocalModelStore(root: models))
        }
        // The built-in model wins over Apple's, even before its download.
        let fresh = open(apple: true, local: true)
        #expect(fresh.preset == .local)
        #expect(fresh.provider == Preset.local.defaults)
        #expect(fresh.provider.kind == .local && fresh.provider.identity == "local:on-device")
        #expect(fresh.localDownload == .missing)
        #expect(fresh.localBlocker == nil)
        let unsupported = open(apple: true, local: false)
        #expect(unsupported.preset == .foundationModels)
        #expect(unsupported.localBlocker != nil)
        // Someone who already chose a provider keeps it after the update.
        try open(apple: true, local: false).connect(Self.openAI, preset: .openAI, key: "key")
        #expect(open(apple: true, local: true).preset == .openAI)
        #expect(open(apple: true, local: true).provider == Self.openAI)
    }

    @Test func builtInModelDownloadsDuringSetupThenTestsThenContinues() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: "TypeeeModels-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalModelStore(root: root)
        let setup = try SetupWindow(localReady: true, localStore: store, localModel: SetupDownloads.model,
                                    localRuntime: SetupDownloads.runtime, localDownloads: SetupDownloads.configuration)
        defer { setup.close() }
        var samples = 0
        setup.model.sendSample = { _, settings, key in
            #expect(settings.kind == .local && key.isEmpty)
            samples += 1
            return "I received the message."
        }
        #expect(setup.model.preset == .local && setup.model.localDownload == .missing)
        // The app ships without the runtime or the model. Download fetches both.
        #expect(setup.model.localDownloadSize == ByteCountFormatter.string(
            fromByteCount: SetupDownloads.runtime.bytes + SetupDownloads.model.bytes, countStyle: .file))
        setup.model.receiveAccess(.working)
        // Return starts the download. When both files check out, the sample runs without another press.
        #expect(await setup.press(setup.pressReturn) { setup.model.localDownload == .installed })
        #expect(await setup.wait { samples == 1 })
        #expect(store.isRuntimeInstalled(SetupDownloads.runtime) && store.isInstalled(SetupDownloads.model))
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.model.stage == .provider)
        #expect(await setup.press(setup.pressReturn) { setup.model.stage == .practice })
        #expect(setup.model.provider.kind == .local && samples == 1)
    }

    @Test func localModelPanelKeepsOneHeightAndSupportsDeletingDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: "TypeeeModels-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalModelStore(root: root)
        let setup = try SetupWindow(localReady: true, localStore: store, localModel: SetupDownloads.model,
                                    localRuntime: SetupDownloads.runtime, localDownloads: SetupDownloads.configuration)
        defer { setup.close() }
        var notified = 0
        setup.model.notifyLocalReady = { _ in notified += 1 }
        setup.model.sendSample = { _, _, _ in "I received the message." }

        // Measure LocalModelPanel across every state — height must never jump.
        let states: [LocalDownload] = [
            .missing,
            .downloading(DownloadProgress(written: 1_200_000_000, total: 2_750_000_000, secondsLeft: 360)),
            .verifying,
            .preparing,
            .installed,
            .failed("Couldn’t start the local model. Try again."),
        ]
        var heights: [CGFloat] = []
        for state in states {
            setup.model.localDownload = state
            let host = NSHostingView(rootView: LocalModelPanel(
                model: setup.model, selectedModelID: .constant(SetupDownloads.model.id), setup: false
            ).frame(width: 400))
            heights.append(host.fittingSize.height)
        }
        #expect(Set(heights).count == 1, "LocalModelPanel changed height across states: \(heights)")

        // Progress text uses plain GB + ETA formatting.
        let progress = DownloadProgress(written: 1_200_000_000, total: 2_750_000_000, secondsLeft: 360)
        #expect(progress.detail == "1.2 of 2.75 GB · about 6 min left")
        #expect(progress.summary == "Downloading 44% · 6 min left")

        // Downloading fires notifyLocalReady, and Delete Download removes the model cleanly.
        setup.model.localDownload = .missing
        setup.model.downloadLocalModel()
        #expect(await setup.wait { setup.model.localDownload == .installed })
        #expect(notified == 1 && setup.model.localInstalled)
        setup.model.deleteLocalModel()
        #expect(!setup.model.localInstalled && setup.model.localDownload == .missing)
    }

    @Test func threeSlowPracticeTapsTrackMissesAndChangingKeyResetsThem() async throws {
        let setup = try SetupWindow()
        defer { setup.close() }
        setup.model.practiceTapGap = { 30_000_000 }
        setup.model.stage = .practice
        #expect(await setup.wait { setup.model.practiceView?.window != nil })
        for expected in 1...3 {
            setup.model.practiceKey = KeyFeedback(down: false, taps: 1, used: true, misses: setup.model.practiceKey.misses)
            #expect(await setup.wait { setup.model.practiceKey.taps == 0 && setup.model.practiceKey.misses == expected })
        }
        setup.model.trigger = .leftOption
        #expect(setup.model.practiceKey.misses == 0)
    }

    @Test func userCanChoose4BModelEvenWhenDefaultIs2B() throws {
        let name = "Typeee.SetupTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(component: "TypeeeModels-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalModelStore(root: root)

        let model = AppModel(preferences: defaults, credentials: SetupKeys(), appleReady: false, localReady: true,
                             localStore: store, localModel: .compact)
        #expect(model.preset == .local && model.preset.rawValue == "Local Model")
        #expect(model.localModel == .compact)

        model.selectLocalModel(.standard)
        #expect(model.localModel == .standard && model.localDownload == .missing)

        var chosen = Preset.local.defaults
        chosen.model = LocalModel.standard.id
        try model.connect(chosen, preset: .local, key: "")
        #expect(model.provider.model == "qwen3.5-4b")
        #expect(model.localModel == .standard)

        // Relaunching restores the explicitly selected 4B model even on a compact-default Mac.
        let reloaded = AppModel(preferences: defaults, credentials: SetupKeys(), appleReady: false, localReady: true,
                                localStore: store, localModel: .compact)
        #expect(reloaded.preset == .local && reloaded.provider.model == "qwen3.5-4b")
        #expect(reloaded.localModel == .standard)

        // Old saved preset name "Built-in Model" still resolves to .local.
        defaults.removeObject(forKey: "provider")
        defaults.set("Built-in Model", forKey: "preset")
        let migrated = AppModel(preferences: defaults, credentials: SetupKeys(), appleReady: false, localReady: false,
                                localStore: store, localModel: .compact)
        #expect(migrated.preset == .local)
    }

    @Test func eachStepTakesTheKeyboardAndChangeProviderKeepsTheKey() async throws {
        let setup = try SetupWindow()
        defer { setup.close() }
        func keyField() -> NSSecureTextField? {
            func find(_ view: NSView) -> NSSecureTextField? {
                (view as? NSSecureTextField) ?? view.subviews.lazy.compactMap(find).first
            }
            return find(setup.host)
        }
        setup.model.receiveAccess(.working)
        #expect(await setup.wait { keyField()?.currentEditor() != nil }, "The API key has the cursor")
        #expect(keyField()?.stringValue == "")

        try setup.model.connect(Self.openAI, preset: .openAI, key: "saved-key")
        #expect(!setup.model.movedBack)
        #expect(await setup.wait { setup.model.practiceView.map { setup.window.firstResponder === $0 } ?? false })
        #expect(await setup.wait { keyField() == nil })

        setup.model.changeProvider()
        #expect(setup.model.stage == .provider && setup.model.movedBack)
        #expect(await setup.wait { keyField()?.stringValue == "saved-key" })
        #expect(await setup.wait { setup.model.practiceView == nil })
    }

    @Test func returnOnTheLastScreenMeansDone() async throws {
        let setup = try SetupWindow()
        defer { setup.close() }
        var closed = 0
        setup.model.close = { closed += 1 }
        setup.model.stage = .practice
        #expect(await setup.wait { setup.model.practiceView?.window != nil })
        let field = try #require(setup.model.practiceView)
        field.insertNewline(nil)
        #expect(closed == 0 && field.string == AppModel.sample + "\n")
        setup.model.stage = .finished
        field.insertNewline(nil)
        #expect(closed == 1 && field.string == AppModel.sample + "\n")
        #expect(setup.model.practiceView === field, "The sentence stays the same view, so Undo still works")
    }

    @Test func bothDotsEmptyAfterASlowTapButNotDuringAFix() async throws {
        let setup = try SetupWindow()
        defer { setup.close() }
        setup.model.stage = .practice
        #expect(await setup.wait { setup.model.practiceView?.window != nil })
        setup.model.practiceKey = KeyFeedback(taps: 1, used: true)
        #expect(await setup.wait { setup.model.practiceKey.taps == 0 })
        setup.model.working = true
        setup.model.practiceKey = KeyFeedback(taps: 2, used: true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(setup.model.practiceKey.taps == 2)
        setup.model.working = false
        #expect(await setup.wait { setup.model.practiceKey.taps == 0 })
    }

    @Test func marksOnlyTheWordsThatAFixChanged() {
        func changed(_ old: String, _ new: String) -> [String] {
            PracticeTextView.changedWords(from: old, to: new).map { (new as NSString).substring(with: $0) }
        }
        let fixed = "Typeee fixes the words you mistype, so you can keep your hands on the keyboard."
        #expect(changed(AppModel.sample, fixed) == ["the", "your", "keyboard"])
        #expect(changed(AppModel.sample, AppModel.sample).isEmpty)
        #expect(changed("wait 👋🏾 teh end", "wait 👋🏾 the end") == ["the"])
        #expect(changed("a b", "a … b").isEmpty)
        for mistake in AppModel.mistakes { #expect(AppModel.sample.contains(mistake)) }
    }

    /// Set TYPEEE_RENDER_UI=1 to save each state of the connection test as an image.
    @Test func everyTestResultStaysOnTheProviderStep() async throws {
        let output = ProcessInfo.processInfo.environment["TYPEEE_RENDER_UI"] == "1"
            ? FileManager.default.temporaryDirectory.appending(path: "Typeee-Setup-" + UUID().uuidString) : nil
        if let output {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            print("Setup renders: " + output.path)
        }
        let reply = "I received the message."
        let states: [(String, Preset, Result<String, ProviderError>?)] = [
            ("testing", .openAI, nil), ("passed", .openAI, .success(reply)),
            ("rejected", .openAI, .failure(.unauthorized)), ("passed-bedrock", .bedrock, .success(reply)),
            ("rejected-bedrock", .bedrock, .failure(.unauthorized)), ("passed-apple", .foundationModels, .success(reply)),
        ]
        for dark in output == nil ? [false] : [false, true] {
            for (name, preset, outcome) in states {
                let keys = SetupKeys()
                let setup = try SetupWindow(keys: keys, appearance: NSAppearance(named: dark ? .darkAqua : .aqua))
                defer { setup.close() }
                var settings = preset.defaults
                if settings.model.isEmpty, preset != .foundationModels { settings.model = "gpt-4.1-mini" }
                setup.model.receiveAccess(.working)
                let key = preset == .foundationModels ? "" : preset == .bedrock ? "ABSKexample" : "saved-key"
                try setup.model.connect(settings, preset: preset, key: key)
                setup.model.changeProvider()
                var sent = 0, answered = false
                setup.model.sendSample = { _, _, _ in
                    sent += 1
                    guard let outcome else { try await Task.sleep(for: .seconds(60)); return "" }
                    answered = true
                    return try outcome.get()
                }
                #expect(await setup.press(setup.pressReturn) { sent == 1 }, "\(name)")
                #expect(await setup.wait { answered || outcome == nil })
                try await Task.sleep(for: .milliseconds(output == nil ? 50 : 600))
                #expect(sent == 1 && setup.model.stage == .provider && setup.accessRequests == 0)
                if let output {
                    let bitmap = try #require(setup.host.bitmapImageRepForCachingDisplay(in: setup.host.bounds))
                    setup.host.cacheDisplay(in: setup.host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!
                        .write(to: output.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }
}

/// Serves a tiny runtime archive and model so setup's download runs without the network.
final class SetupDownloads: URLProtocol {
    static let modelBody = Data("hello".utf8)

    static let archive: Data = {
        let work = FileManager.default.temporaryDirectory.appending(component: "TypeeeSetupRuntime-" + UUID().uuidString)
        let folder = work.appending(component: "llama-setup")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! Data("#!/bin/sh\n".utf8).write(to: folder.appending(component: "llama-server"))
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appending(component: "llama-server").path)
        try! Data("MIT".utf8).write(to: folder.appending(component: "LICENSE"))
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", work.appending(component: "r.tar.gz").path, "-C", work.path, "llama-setup"]
        try! tar.run()
        tar.waitUntilExit()
        defer { try? FileManager.default.removeItem(at: work) }
        return try! Data(contentsOf: work.appending(component: "r.tar.gz"))
    }()

    static func sha256(_ data: Data) -> String {
        let task = Process(), input = Pipe(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        task.arguments = ["-a", "256"]
        task.standardInput = input
        task.standardOutput = output
        try! task.run()
        input.fileHandleForWriting.write(data)
        try! input.fileHandleForWriting.close()
        task.waitUntilExit()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: " ").first.map(String.init) ?? ""
    }

    static let runtime = LocalRuntime(tag: "setup", url: URL(string: "https://setup.test/runtime.tar.gz")!,
                                      bytes: Int64(archive.count), sha256: sha256(archive),
                                      files: ["llama-server", "LICENSE"])
    static let model = LocalModel(name: "Tiny", file: "tiny.gguf", url: URL(string: "https://setup.test/tiny.gguf")!,
                                  bytes: Int64(modelBody.count), sha256: sha256(modelBody), context: 256)

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SetupDownloads.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "setup.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.url?.path() == "/runtime.tar.gz" ? Self.archive : Self.modelBody
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": String(body.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
