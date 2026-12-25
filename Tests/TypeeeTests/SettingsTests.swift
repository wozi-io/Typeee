import AppKit
import SwiftUI
import Testing
import TypeeeCore
@testable import Typeee

struct SettingsTests {
    private struct SheetProbe: NSViewRepresentable {
        let view = NSView()
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    @MainActor @Test func providerSheetGrowsAndShrinksWithItsContent() async throws {
        _ = NSApplication.shared
        let name = "Typeee.SettingsTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: defaults, credentials: SavedKeys())
        let probe = SheetProbe()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 396),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // Keep one sheet open while swapping in each provider's draft.
        window.contentView = NSHostingView(rootView: Color.clear.sheet(isPresented: .constant(true)) {
            ProviderForm(model: model, setup: false).id(model.preset).background(probe)
        })

        for preset in [Preset.openAI, .bedrock, .openAI] {
            model.preset = preset
            model.provider = preset.defaults
            if preset == .bedrock { model.provider.extraJSON = "{}" }
            let expected = NSHostingView(rootView: ProviderForm(model: model, setup: false)).fittingSize
            let deadline = ContinuousClock.now + .seconds(2)
            while probe.view.window?.contentView?.bounds.size != expected && .now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let sheet = try #require(probe.view.window)
            #expect(!sheet.isVisible)
            #expect(sheet.contentView?.bounds.size == expected)
        }
    }

    @Test func sampleResponseTimeUsesTheShortMessageTargets() {
        let cases: [(Int, ProviderTestResult.Speed)] = [
            (125, .fast), (1_500, .fast), (1_501, .moderate), (2_900, .moderate),
            (3_000, .moderate), (3_001, .slow), (4_800, .slow), (14_900, .slow),
        ]
        for (milliseconds, speed) in cases {
            let result = ProviderTestResult(sample: "I received the message.", elapsed: .milliseconds(milliseconds))
            #expect(result.speed == speed)
            #expect(!result.time.isEmpty)
        }
    }

    @Test func pasteReviewsEachLineWithoutReplacingExistingSpellings() throws {
        let entries = WordList(" Tanjong \r\nAiko\n\nTypeee\nKira42\rYu\u{304}ki\nTypeee\nA\npasscode",
                               existing: ["Aiko", "Akari"])
        #expect(entries.words == ["Tanjong", "Typeee", "Yūki"])
        #expect(entries.issues == [1: .saved, 4: .characters, 6: .duplicate, 7: .length, 8: .unsafe])
        #expect(entries.firstError == "Line 2 · Already saved")
        let updated = try #require(Vocabulary(spellings: ["Aiko", "Akari"] + entries.words))
        #expect(updated.words.map(\.spelling) == ["Aiko", "Akari", "Tanjong", "Typeee", "Yūki"])
        #expect(Vocabulary(spellings: ["Typeee", "Typeee"]) == nil)
        #expect(Vocabulary(spellings: ["Kira42"]) == nil)
        #expect(WordList("Yūki\nYu\u{304}ki").issues == [1: .duplicate])
    }

    @Test func findUsesWholeLineRangesForAppKit() {
        let text = "😀\r\nAiko\n\nYūki\nKiko\n"
        let lines = WordList.matches(" iK ", in: text).map { (text as NSString).substring(with: $0) }
        #expect(lines == ["Aiko", "Kiko"])
        #expect(WordList.matches("ū", in: text).count == 1)
        #expect(WordList.matches(" ", in: text).isEmpty)
        #expect(WordList.matches("unused", in: text).isEmpty)
    }

    @MainActor @Test func editorKeepsDraftAndSelectionWhenReviewingAPaste() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var draft = "Aiko\nTypeee"
        var incoming: String?
        var found = false
        let control = WordEditor.Control()
        let field = WordEditor(text: Binding(get: { draft }, set: { draft = $0 }),
                               control: control, onPaste: { incoming = $0 }, onFind: { found = true })
        let host = NSHostingView(rootView: field.frame(width: 400, height: 190))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 190),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let editor = try #require(control.view)
        let selection = try #require(WordList.matches("typ", in: draft).first)
        control.select(selection, focus: true)
        #expect(editor.selectedRange() == selection)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "f",
            charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        #expect(editor.performKeyEquivalent(with: event))
        #expect(found)
        board.setString("Akari\nAiko", forType: .string)
        #expect(editor.reviewIfNeeded(from: board))
        #expect(incoming == "Akari\nAiko")
        #expect(editor.string == draft && editor.selectedRange() == selection)
        board.clearContents()
        board.setString("Tanjong", forType: .string)
        #expect(!editor.reviewIfNeeded(from: board))
        editor.insertText("Tanjong", replacementRange: selection)
        #expect(draft == "Aiko\nTanjong")
        editor.selectAll(nil)
        #expect(editor.reviewIfNeeded(from: board))
        #expect(incoming == "Tanjong")
        #expect(draft == "Aiko\nTanjong")
    }

    @Test func largeTransferHasNoEntryCap() throws {
        let words = (0..<10_000).map { index in
            "Xyz" + String([0, 1, 2].map { power in
                Character(Unicode.Scalar(97 + (index / [1, 26, 676][power]) % 26)!)
            })
        }
        let entries = WordList(words.joined(separator: "\n"))
        #expect(entries.issues.isEmpty)
        #expect(entries.words == words)
        let dictionary = try #require(Vocabulary(spellings: entries.words))
        #expect(dictionary.count == 10_000)
        let copied = dictionary.words.map(\.spelling).joined(separator: "\n")
        #expect(Vocabulary(spellings: WordList(copied).words) == dictionary)
    }

    /// A dictionary folder and settings of its own, removed at the end.
    @MainActor private func withWords(_ body: @MainActor (UserDefaults, URL) throws -> Void) throws {
        let name = "Typeee.SettingsTests." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        try body(defaults, directory)
    }

    private func words(_ spellings: String...) throws -> Vocabulary { try #require(Vocabulary(spellings: spellings)) }

    @MainActor @Test func everyProviderSharesOneEncryptedDictionary() throws {
        try withWords { defaults, directory in
            let model = AppModel(preferences: defaults, credentials: TestKey(), wordsDirectory: directory, appleReady: false)
            let saved = try words("Typeee", "Yūki")
            try model.saveDictionary(saved)
            #expect(model.dictionaryCount == 2)
            model.provider = Preset.foundationModels.defaults
            model.refreshDictionaryCount()
            #expect(model.dictionaryCount == 2)
            #expect(try model.dictionary() == saved)
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            #expect(files.count == 1)
            #expect(try Data(contentsOf: files[0]).range(of: Data("Typeee".utf8)) == nil)
            try model.saveDictionary(Vocabulary())
            #expect(model.dictionaryCount == 0)
            #expect(try model.dictionary().count == 0)
        }
    }

    @MainActor @Test func oldListsJoinTheSharedDictionaryOnce() throws {
        try withWords { defaults, directory in
            let keys = SavedKeys(vocabularyKey: true)
            var server = Preset.custom.defaults, local = server
            server.baseURL = "https://example.com/v1"
            local.baseURL = "http://localhost:1234/v1"
            let vault = VocabularyVault(credentials: keys, directory: directory)
            try vault.save(words("Typeee", "Yūki"), as: Preset.openAI.defaults.identity)
            try vault.save(words("Typeee", "Aiko"), as: Preset.foundationModels.defaults.identity)
            try vault.save(words("Kira"), as: server.identity)
            try vault.save(words("Tanjong"), as: local.identity)
            // A saved key is the only trace of a server the user no longer uses.
            try keys.save("key", for: server.identity)
            @MainActor func open() -> AppModel {
                AppModel(preferences: defaults, credentials: keys, wordsDirectory: directory, appleReady: false)
            }
            func files() throws -> Int {
                try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasSuffix(".merged") }.count
            }

            let model = open()
            #expect(try model.dictionary() == words("Typeee", "Yūki", "Aiko", "Kira"))
            #expect(try files() == 5, "The old lists stay, beside the shared one")
            // A word deleted after the merge must not come back.
            try model.saveDictionary(words("Typeee", "Kira"))
            #expect(try open().dictionary() == words("Typeee", "Kira"))
            // The local server never had a key. Its list joins when it is used again.
            model.provider = local
            #expect(try model.dictionary() == words("Typeee", "Kira", "Tanjong"))

            try model.saveDictionary(Vocabulary())
            #expect(try files() == 1, "Clearing removes the old copies too")
            #expect(try open().dictionary().count == 0)
        }
    }

    @MainActor @Test func aDamagedOrLockedListIsNeverLost() throws {
        try withWords { defaults, directory in
            let keys = SavedKeys(vocabularyKey: true)
            let vault = VocabularyVault(credentials: keys, directory: directory)
            try vault.save(words("Damaged"), as: Preset.openAI.defaults.identity)
            let damaged = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
            try Data("not a list".utf8).write(to: damaged)
            try vault.save(words("Aiko"), as: Preset.foundationModels.defaults.identity)
            let model = AppModel(preferences: defaults, credentials: keys, wordsDirectory: directory, appleReady: false)

            keys.locked = true
            #expect(throws: CredentialError.self) { try model.dictionary() }
            model.refreshDictionaryCount()
            #expect(model.dictionaryCount == nil, "Unavailable, not empty")
            keys.locked = false
            #expect(try model.dictionary() == words("Aiko"))
            #expect(try Data(contentsOf: damaged) == Data("not a list".utf8))

            // Without the old key the old lists can’t be opened, but a new dictionary still works.
            let fresh = VocabularyVault(credentials: SavedKeys(), directory: directory.appending(path: "Fresh"))
            try FileManager.default.createDirectory(at: directory.appending(path: "Fresh"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: damaged, to: directory.appending(path: "Fresh/" + damaged.lastPathComponent))
            try fresh.mergeOldLists(of: [Preset.openAI.defaults.identity])
            try fresh.save(words("New"))
            #expect(try fresh.load() == words("New"))
        }
    }

    @MainActor @Test func keyFileIsReadAgainAndNeverCopied() throws {
        func key(_ signed: String) -> String {
            let url = "bedrock.amazonaws.com/?X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20991212%2Fus-east-1%2Fbedrock%2Faws4_request"
                + "&X-Amz-Date=\(signed)&X-Amz-Expires=3600"
            return "bedrock-api-key-" + Data(url.utf8).base64EncodedString()
        }
        let name = "TypeeeTests." + UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file)
        }
        let store = SavedKeys()
        let model = AppModel(preferences: defaults, credentials: store)
        var settings = Preset.bedrock.defaults
        settings.model = "example-model"
        try model.connect(settings, preset: .bedrock, key: "pasted")
        #expect(store.keys == [settings.identity: "pasted"])
        #expect(try model.key(for: model.provider) == "pasted")

        settings.keyFile = file.path
        let first = key("20991212T010000Z"), renewed = key("20991212T020000Z")
        try "bedrock: \(first)".write(to: file, atomically: true, encoding: .utf8)
        try model.connect(settings, preset: .bedrock, key: model.key(for: settings))
        #expect(store.keys == [settings.identity: ""])
        let saved = try #require(defaults.data(forKey: "provider"))
        #expect(!String(decoding: saved, as: UTF8.self).contains("bedrock-api-key-"))

        let reopened = AppModel(preferences: defaults, credentials: store)
        #expect(reopened.provider.keyFile == file.path)
        #expect(try reopened.key(for: reopened.provider) == first)
        try "bedrock: \(renewed)".write(to: file, atomically: true, encoding: .utf8)
        #expect(try reopened.key(for: reopened.provider) == renewed)
    }

    @MainActor @Test func writingStyleResetCanBeUndoneWithoutCrashing() async throws {
        _ = NSApplication.shared
        var draft = "Use British spelling."
        let control = StyleEditor.Control()
        let host = NSHostingView(rootView: StyleEditor(
            text: Binding(get: { draft }, set: { draft = $0 }), control: control
        ).frame(width: 400, height: 118))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 118),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()

        let view = try #require(control.view)
        #expect(view.string == "Use British spelling.")
        #expect(window.makeFirstResponder(view))
        // Insert an edit on one event turn, then Reset on the next turn, then Undo (⌘Z).
        let end = NSRange(location: view.string.utf16.count, length: 0)
        #expect(view.shouldChangeText(in: end, replacementString: " Keep i lowercase."))
        view.replaceCharacters(in: end, with: " Keep i lowercase.")
        view.didChangeText()
        #expect(draft == "Use British spelling. Keep i lowercase.")
        try await Task.sleep(for: .milliseconds(20))

        #expect(control.clear())
        #expect(draft.isEmpty && view.string.isEmpty)
        try await Task.sleep(for: .milliseconds(20))

        view.undoManager?.undo()
        #expect(view.string == "Use British spelling. Keep i lowercase.")
        #expect(draft == "Use British spelling. Keep i lowercase.")
        view.undoManager?.redo()
        #expect(view.string.isEmpty && draft.isEmpty)
    }

    @MainActor @Test func providerSheetPreservesDraftsShowsDownloadProgressAndTryAgain() throws {
        // Switching providers keeps unsaved entries per preset, and closing clears them.
        var drafts = ProviderDrafts()
        var openAI = Preset.openAI.defaults
        openAI.model = "gpt-4.1-mini"
        drafts.save(.init(settings: openAI, apiKey: "sk-typed", keyIdentity: openAI.identity, advanced: true), for: .openAI)
        var bedrock = Preset.bedrock.defaults
        bedrock.model = "anthropic.claude"
        drafts.save(.init(settings: bedrock, apiKey: "ABSK-typed", keyIdentity: bedrock.identity, advanced: false), for: .bedrock)
        #expect(drafts.entry(for: .openAI)?.apiKey == "sk-typed")
        #expect(drafts.entry(for: .openAI)?.settings.model == "gpt-4.1-mini")
        #expect(drafts.entry(for: .bedrock)?.apiKey == "ABSK-typed")
        drafts.clear()
        #expect(drafts.entry(for: .openAI) == nil && drafts.entry(for: .bedrock) == nil)

        // Button title shows Download <size> when missing, and Try Again if already downloaded but first start failed.
        #expect(ProviderForm.actionTitle(
            loading: false, preset: .local, download: .missing, localInstalled: false,
            downloadBytes: 2_750_000_000, downloadSize: "2.75 GB", appleIssue: nil, hasResult: false, setup: true
        ) == "Download 2.75 GB")
        #expect(ProviderForm.actionTitle(
            loading: false, preset: .local, download: .failed("Start failed"), localInstalled: true,
            downloadBytes: 0, downloadSize: "Zero KB", appleIssue: nil, hasResult: false, setup: false
        ) == "Try Again")

        // Settings AI provider row surfaces active local-model downloads even when another provider is active.
        let name = "Typeee.SettingsTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = AppModel(preferences: defaults, credentials: SavedKeys(), appleReady: false, localReady: true)
        model.preset = .openAI
        model.localDownload = .downloading(DownloadProgress(written: 1_200_000_000, total: 2_750_000_000, secondsLeft: 360))
        #expect(SettingsPage.providerSummary(for: model) == "Downloading 44% · 6 min left")
        model.localDownload = .verifying
        #expect(SettingsPage.providerSummary(for: model) == "Checking download…")
        model.localDownload = .preparing
        #expect(SettingsPage.providerSummary(for: model) == "Preparing local model…")
        model.localDownload = .installed
        #expect(SettingsPage.providerSummary(for: model) == "OpenAI")
    }

    private final class SavedKeys: CredentialStore {
        var keys: [String: String] = [:]
        var locked = false
        init(vocabularyKey: Bool = false) {
            if vocabularyKey { keys["vocabulary-key-v1"] = Data(repeating: 7, count: 32).base64EncodedString() }
        }
        func read(_ identity: String) throws -> String {
            if locked { throw CredentialError.unavailable }
            return keys[identity] ?? ""
        }
        func save(_ key: String, for identity: String) throws { keys[identity] = key }
        func identities() -> [String] { Array(keys.keys) }
    }

    private struct TestKey: CredentialStore {
        func read(_ identity: String) throws -> String {
            #expect(identity == "vocabulary-key-v1")
            return Data(repeating: 7, count: 32).base64EncodedString()
        }

        func save(_ key: String, for identity: String) throws { Issue.record("Unexpected credential write") }
    }
}
