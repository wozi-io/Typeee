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
    var pending: String?
    var reads = 0
    var updateOnRead = 3
    var denyPaste = false
    var movedCaret: NSRange?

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
                                  frame: nil, value: text, selection: selection)
    }

    func select(_ range: NSRange, in field: AccessibilityField) throws { selection = range }

    func replaceSelection(with text: String, in field: AccessibilityField) throws -> PasteboardLease? {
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
    @Test func findsPasteByItsShortcutInAnyLanguage() {
        typealias Entry = PasteAction.MenuEntry
        #expect(PasteAction.isCommandV(key: "v", modifiers: 0))
        #expect(!PasteAction.isCommandV(key: "V", modifiers: 1))
        #expect(!PasteAction.isCommandV(key: nil, modifiers: 0))
        let file = [Entry(title: "New", key: "N", modifiers: 0), Entry(title: "Save", key: "S", modifiers: 0)]
        func edit(_ paste: String, _ style: String) -> [Entry] {
            [Entry(title: "Undo", key: "Z", modifiers: 0), Entry(title: nil), Entry(title: "Cut", key: "X", modifiers: 0),
             Entry(title: "Copy", key: "C", modifiers: 0), Entry(title: paste, key: "V", modifiers: 0),
             Entry(title: style, key: "V", modifiers: 3)]
        }
        #expect(PasteAction.choose([file, edit("Paste", "Paste and Match Style")]) == .item(menu: 1, index: 4))
        #expect(PasteAction.choose([file, edit("Einsetzen", "Einsetzen und Stil anpassen")]) == .item(menu: 1, index: 4))
        #expect(PasteAction.choose([file, edit("ペースト", "ペーストしてスタイルを合わせる")]) == .item(menu: 1, index: 4))

        // A user remapped Paste in English. Command-V now does something else.
        var remapped = edit("Paste", "Paste and Match Style")
        remapped[4].modifiers = 6
        remapped[5].modifiers = 0
        #expect(PasteAction.choose([file, remapped]) == .unsafe)
        // Disabled until the clipboard has text: the shortcut is still safe.
        var disabled = edit("Coller", "Coller et adapter le style")
        disabled[4].enabled = false
        #expect(PasteAction.choose([file, disabled]) == .shortcut)
        // An Edit menu without Command-V.
        var missing = edit("Coller", "Coller et adapter le style")
        missing.remove(at: 4)
        #expect(PasteAction.choose([file, missing]) == .unsafe)
        // No menus, or none that edit text.
        #expect(PasteAction.choose([]) == .shortcut)
        #expect(PasteAction.choose([file]) == .shortcut)
        // Another menu also uses Command-V: keep the one beside Cut and Copy.
        let view = [Entry(title: "Vista", key: "V", modifiers: 0)]
        #expect(PasteAction.choose([file, view, edit("Pegar", "Pegar con el mismo estilo")]) == .item(menu: 2, index: 4))
        // An Edit menu without Command-V never lends the shortcut to another menu's command.
        #expect(PasteAction.choose([file, view, missing]) == .unsafe)
        // Two Command-V items beside Cut and Copy are ambiguous.
        var twice = edit("Paste", "Paste and Go")
        twice[5].modifiers = 0
        #expect(PasteAction.choose([file, twice]) == .unsafe)
    }

    @Test(arguments: ["com.apple.TextEdit", "com.apple.MobileSMS", "com.apple.iChat", "sh.paseo.desktop",
                      "com.anysphere.sand", "com.tencent.xinWeChat", "org.example.editor"], [true, false])
    func allEditorsPasteOnceAndUndoExactly(bundle: String, selected: Bool) async throws {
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
        field.text = prefix + original + suffix
        let target = NSRange(location: prefix.utf16.count, length: original.utf16.count)
        let inserted = NSRange(location: target.location, length: corrected.utf16.count)
        field.selection = selected ? target : NSRange(location: NSMaxRange(target), length: 0)
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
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
        #expect(board.pasteboardItems?.isEmpty == true)

        _ = try await editor.replace(after, with: before.text)
        #expect(field.text.utf8.elementsEqual((prefix + original + suffix).utf8))
        #expect(field.selection == NSRange(location: NSMaxRange(target), length: 0))
        #expect(field.sentRanges == [target, inserted])
        #expect(field.reads == 3)
        #expect(board.pasteboardItems?.isEmpty == true)
    }

    @Test(arguments: ["org.example.editor", "com.apple.TextEdit", "com.anysphere.sand"], [false, true])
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
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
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
        #expect(board.string(forType: .string) == "unchanged")
    }

    @Test func delayedPasteAndUndoUseOneCommandEach() async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.setString("preexisting content", forType: .string)
        let field = DelayedPasteField(board: board)
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif
        let before = try editor.capture()
        let after = try await editor.replace(before, with: "the correct")
        #expect(field.text == "Check the correct spelling")
        #expect(field.selection == NSRange(location: 17, length: 0))
        #expect(field.dispatched == 1)
        #expect(board.string(forType: .string) == "preexisting content")
        _ = try await editor.replace(after, with: before.text)
        #expect(field.text == "Check teh spelling")
        #expect(field.dispatched == 2)
        #expect(board.string(forType: .string) == "preexisting content")
    }

    @Test func unconfirmedPasteInUnknownEditorStopsAfterOneCommand() async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("before", forType: .string))
        let field = DelayedPasteField(board: board, bundle: "org.example.editor")
        field.updateOnRead = .max
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif
        let before = try editor.capture()
        do {
            _ = try await editor.replace(before, with: "the")
            Issue.record("Accepted an unconfirmed paste")
        } catch EditorError.unchangedAfterWrite {}
        #expect(field.dispatched == 1)
        #expect(field.text == "Check teh spelling")
        #expect(board.string(forType: .string) == "before")
    }

    @Test func cancellationNeverReplacesANewerCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        let field = DelayedPasteField(board: board)
        field.updateOnRead = .max
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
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
    }
}

