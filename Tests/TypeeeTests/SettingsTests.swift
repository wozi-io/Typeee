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

    @MainActor @Test func savesAndClearsOnlyTheActiveEncryptedDictionary() throws {
        let name = "Typeee.SettingsTests." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(preferences: defaults, credentials: TestKey(), wordsDirectory: directory)
        let openAI = model.provider.identity
        let words = try #require(Vocabulary(spellings: ["Typeee", "Yūki"]))
        try model.saveDictionary(words, for: openAI)
        #expect(model.dictionaryCount == 2)
        model.provider = Preset.foundationModels.defaults
        model.refreshDictionaryCount()
        #expect(model.dictionaryCount == 0)
        #expect(throws: CredentialError.self) { try model.saveDictionary(words, for: openAI) }
        try model.saveDictionary(words, for: model.provider.identity)
        try model.saveDictionary(Vocabulary(), for: model.provider.identity)
        #expect(model.dictionaryCount == 0)
        #expect(try model.vault.load(model.provider.identity).count == 0)
        #expect(try model.vault.load(openAI) == words)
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

    private final class SavedKeys: CredentialStore {
        var keys: [String: String] = [:]
        func read(_ identity: String) throws -> String { keys[identity] ?? "" }
        func save(_ key: String, for identity: String) throws { keys[identity] = key }
    }

    private struct TestKey: CredentialStore {
        func read(_ identity: String) throws -> String {
            #expect(identity == "vocabulary-key-v1")
            return Data(repeating: 7, count: 32).base64EncodedString()
        }

        func save(_ key: String, for identity: String) throws { Issue.record("Unexpected credential write") }
    }
}
