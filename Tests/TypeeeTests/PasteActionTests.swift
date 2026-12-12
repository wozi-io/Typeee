import AppKit
import Testing
@testable import Typeee

@MainActor
private final class DelayedPasteField: AccessibilityAccess {
    let board: NSPasteboard
    let bundle: String
    let element = AXUIElementCreateApplication(getpid())
    var text = "Check teh spelling"
    var selection = NSRange(location: 6, length: 3)
    private(set) var sentRanges: [NSRange] = []
    var dispatched: Int { sentRanges.count }
    var writes = 0
    var pending: String?
    var reads = 0
    var updateOnRead = 3
    var denyPaste = false
    var movedCaret: NSRange?

    var canSetText = true

    init(board: NSPasteboard, bundle: String = "com.openai.codex") {
        self.board = board
        self.bundle = bundle
    }

    func read() throws -> AccessibilityField {
        if let next = pending {
            reads += 1
            if reads >= updateOnRead {
                let range = try #require(Range(selection, in: text))
                text.replaceSubrange(range, with: next)
                selection = NSRange(location: selection.location + next.utf16.count, length: 0)
                pending = nil
            }
        }
        return AccessibilityField(pid: getpid(), bundleIdentifier: bundle, element: element,
                                  frame: nil, value: text, selection: selection, canSetText: canSetText)
    }

    func select(_ range: NSRange, in field: AccessibilityField) throws { selection = range }

    func replaceSelection(with text: String, in field: AccessibilityField) throws {
        writes += 1
        throw EditorError.rejected
    }

    func pasteSelectionIfSupported(_ text: String, in field: AccessibilityField) throws -> PasteboardLease? {
        guard field.usesPaste else { return nil }
        try #require(board.name != .general)
        try #require(field.selection == selection && selection.length > 0)
        if denyPaste {
            if let movedCaret { selection = movedCaret }
            throw EditorError.pasteAccessDenied
        }
        let lease = try PasteboardLease.prepare(text, board: board)
        pending = board.string(forType: .string)
        reads = 0
        sentRanges.append(selection)
        return lease
    }
}

@MainActor
struct PasteActionTests {
    @Test func knownPastePreferencesAreExact() {
        #expect(EditorHost("com.openai.codex").prefersPaste)
        #expect(EditorHost("sh.paseo.desktop") == .paseo)
        #expect(EditorHost("sh.paseo.desktop").prefersPaste)
        #expect(EditorHost("com.anysphere.sand") == .grokBot)
        #expect(EditorHost("com.anysphere.sand").prefersPaste)
        #expect(!EditorHost("com.anysphere.sand.electron-helper").prefersPaste)
        #expect(!EditorHost("com.todesktop.230313mzl4w4u92").prefersPaste)
        #expect(EditorHost("com.tencent.xinWeChat") == .weChat)
        #expect(EditorHost("com.tencent.xinWeChat").prefersPaste)
        #expect(!EditorHost("com.tencent.xinWeChat.helper").prefersPaste)
        #expect(!EditorHost("sh.paseo.desktop.extension").prefersPaste)
        #expect(!EditorHost("sh.paseo").prefersPaste)
        #expect(!EditorHost("com.apple.TextEdit.fake").prefersPaste)
        #expect(!EditorHost("com.apple.MobileSMS.extension").prefersPaste)
        #expect(!EditorHost("org.example.editor").prefersPaste)
    }

    @Test func requiresExactPasteCommand() {
        #expect(PasteAction.matches(title: "Paste", key: "V", modifiers: 0, enabled: true))
        #expect(!PasteAction.matches(title: "Paste and Go", key: "v", modifiers: 0, enabled: true))
        #expect(!PasteAction.matches(title: "Paste", key: "v", modifiers: 1, enabled: true))
        #expect(!PasteAction.matches(title: "Paste", key: "V", modifiers: 0, enabled: false))
        #expect(!PasteAction.matches(title: "Paste", key: nil, modifiers: 0, enabled: true))
    }

    @Test(arguments: ["com.apple.TextEdit", "com.apple.MobileSMS", "com.apple.iChat", "sh.paseo.desktop",
                      "com.anysphere.sand", "com.tencent.xinWeChat", "org.example.editor"], [true, false])
    func supportedEditorsPasteOnceAndUndoExactly(bundle: String, selected: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.pasteboardItems?.isEmpty == true)

        // Reproduce the 11 → 12 UTF-16 unit edit with the caret at the end.
        // With a selection, keep the surrounding emoji and decomposed accent intact.
        let prefix = selected ? "👋 cafe\u{301} " : ""
        let suffix = selected ? " 今天 🐾" : ""
        let original = "I love teh!"
        let corrected = "I love them!"
        let field = DelayedPasteField(board: board, bundle: bundle)
        if bundle == "org.example.editor" {
            #expect(try !field.read().usesPaste)
            field.canSetText = false
        }
        #expect(try field.read().usesPaste)
        field.text = prefix + original + suffix
        let target = NSRange(location: prefix.utf16.count, length: original.utf16.count)
        let inserted = NSRange(location: target.location, length: corrected.utf16.count)
        field.selection = selected ? target : NSRange(location: NSMaxRange(target), length: 0)
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif
        let before = try editor.capture()
        #expect(before.bundleIdentifier == bundle)
        #expect(before.isSelection == selected)
        #expect(before.text == original)

        let after = try await editor.replace(before, with: corrected)
        #expect(after.text == corrected)
        #expect(field.text.utf8.elementsEqual((prefix + corrected + suffix).utf8))
        #expect(field.selection == NSRange(location: NSMaxRange(inserted), length: 0))
        #expect(field.sentRanges == [target])
        #expect(field.reads == 3)
        #expect(field.writes == 0)
        #expect(board.pasteboardItems?.isEmpty == true)

        _ = try await editor.replace(after, with: before.text)
        #expect(field.text.utf8.elementsEqual((prefix + original + suffix).utf8))
        #expect(field.selection == NSRange(location: NSMaxRange(target), length: 0))
        #expect(field.sentRanges == [target, inserted])
        #expect(field.reads == 3)
        #expect(field.writes == 0)
        #expect(board.pasteboardItems?.isEmpty == true)
    }

    @Test(arguments: ["com.apple.TextEdit", "sh.paseo.desktop", "com.anysphere.sand", "com.tencent.xinWeChat"], [false, true])
    func deniedPasteLeavesOriginalOrNewUserCaret(bundle: String, userMoved: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.setString("unchanged", forType: .string)
        let field = DelayedPasteField(board: board, bundle: bundle)
        let caret = NSRange(location: 4, length: 0)
        field.selection = caret
        field.denyPaste = true
        if userMoved { field.movedCaret = NSRange(location: 1, length: 0) }
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif
        let before = try editor.capture()
        do {
            _ = try await editor.replace(before, with: "Check the spelling")
            Issue.record("Expected clipboard access to fail")
        } catch {
            #expect(error as? EditorError == .pasteAccessDenied)
        }
        #expect(field.selection == (field.movedCaret ?? caret))
        #expect(field.dispatched == 0)
        #expect(field.writes == 0)
        #expect(board.string(forType: .string) == "unchanged")
    }

    @Test func delayedPasteAndUndoUseOneCommandEach() async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.setString("preexisting content", forType: .string)
        let field = DelayedPasteField(board: board)
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif
        let before = try editor.capture()
        let after = try await editor.replace(before, with: "the correct")
        #expect(field.text == "Check the correct spelling")
        #expect(field.selection == NSRange(location: 17, length: 0))
        #expect(field.dispatched == 1)
        #expect(field.writes == 0)
        #expect(board.string(forType: .string) == "preexisting content")
        _ = try await editor.replace(after, with: before.text)
        #expect(field.text == "Check teh spelling")
        #expect(field.dispatched == 2)
        #expect(field.writes == 0)
        #expect(board.string(forType: .string) == "preexisting content")
    }

    @Test func cancellationNeverReplacesANewerCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        let field = DelayedPasteField(board: board)
        field.updateOnRead = .max
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif
        let before = try editor.capture()
        let task = Task { _ = try await editor.replace(before, with: "the") }
        let end = ContinuousClock.now + .seconds(1)
        while field.dispatched == 0 && .now < end { await Task.yield() }
        #expect(field.dispatched == 1)
        task.cancel()
        board.clearContents()
        board.setString("new copy", forType: .string)
        do { _ = try await task.value; Issue.record("Cancelled paste accepted") }
        catch is CancellationError {}
        #expect(board.string(forType: .string) == "new copy")
        #expect(field.dispatched == 1)
        #expect(field.writes == 0)
    }
}

