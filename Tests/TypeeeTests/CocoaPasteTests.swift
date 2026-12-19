import AppKit
import ApplicationServices
import Testing
@testable import Typeee

/// A private menu targets only this receiver. Its action reads the test's
/// isolated pasteboard directly, never the system Paste command or a keystroke.
@MainActor
private final class CocoaPasteField: NSObject, AccessibilityAccess {
    private let element = AXUIElementCreateApplication(getpid())
    private let menu = NSMenu(title: "Edit")
    private let item = NSMenuItem(title: "Paste", action: nil, keyEquivalent: "v")
    private let board: NSPasteboard
    private let view: NSTextView
    private(set) var pressedRanges: [NSRange] = []

    init(view: NSTextView, board: NSPasteboard) {
        self.view = view
        self.board = board
        super.init()
        menu.autoenablesItems = false
        item.target = self
        item.action = #selector(readFixtureSelection(_:))
        item.isEnabled = true
        menu.addItem(item)
    }

    func read() throws -> AccessibilityField {
        guard let value = view.accessibilityValue() else { throw EditorError.unreadable }
        return AccessibilityField(pid: getpid(), bundleIdentifier: "org.example.editor",
                                  element: element, frame: nil, value: value,
                                  selection: view.accessibilitySelectedTextRange())
    }

    func select(_ range: NSRange, in field: AccessibilityField) throws {
        try field.check(read())
        view.setAccessibilitySelectedTextRange(range)
    }

    func pressPaste() {
        // AppKit can enqueue the action and still return false. Never retry.
        _ = item.accessibilityPerformPress()
    }

    func replaceSelection(with text: String, in field: AccessibilityField) throws -> PasteboardLease? {
        try field.check(read())
        try #require(board.name != .general)
        try #require(menu.item(at: 0) === item)
        let lease = try PasteboardLease.prepare(text, board: board)
        // Exercise the same target synchronously so scheduling a hidden
        // AppKit menu cannot consume the editor's verification deadline.
        menu.performActionForItem(at: 0)
        return lease
    }

    @objc private func readFixtureSelection(_ sender: NSMenuItem) {
        guard sender === item else { Issue.record("Unexpected menu sender"); return }
        pressedRanges.append(view.selectedRange())
        let accepted = view.readSelection(from: board)
        #expect(accepted)
    }
}

@MainActor
struct CocoaPasteTests {
    @Test func accessibilityPressDeliversOnePasteToThePrivateMenu() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Fixture clipboard", forType: .string))
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 120))
        view.isRichText = false
        view.string = "Replace me"
        let span = NSRange(location: 0, length: view.string.utf16.count)
        view.setSelectedRange(span)
        let field = CocoaPasteField(view: view, board: board)
        let lease = try PasteboardLease.prepare("Replacement", board: board)
        defer { _ = lease.restore() }
        let deadline = ContinuousClock.now + .seconds(5)
        field.pressPaste()
        while field.pressedRanges.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(field.pressedRanges == [span])
        #expect(view.string == "Replacement")
    }

    @Test(arguments: [false, true], [false, true])
    func replaceAndUndoInHiddenTextView(richText: Bool, selection: Bool) async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Fixture clipboard", forType: .string))

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = NSTextView(frame: try #require(window.contentView).bounds)
        view.isRichText = richText
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        let original = "👋 Fix teh typo.\nKeep this line."
        let corrected = "👋 Fix the first typo.\nKeep this line."
        view.string = original
        window.contentView = view
        window.makeFirstResponder(view)
        let span = selection ? (original as NSString).range(of: "teh") : NSRange(location: 0, length: original.utf16.count)
        view.setSelectedRange(selection ? span : NSRange(location: NSMaxRange(span), length: 0))
        let field = CocoaPasteField(view: view, board: board)
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif

        let target = try editor.capture()
        #expect(target.isSelection == selection)
        #expect(target.text == (selection ? "teh" : original))
        let replacement = selection ? "the first" : corrected
        let inserted = NSRange(location: span.location, length: replacement.utf16.count)
        // The whole field holds a line break, so only the changed part of the line is pasted.
        let pasted = selection ? span : (original as NSString).range(of: "eh")
        let restored = selection ? inserted : (corrected as NSString).range(of: "he first")
        let undo = try await editor.replace(target, with: replacement)
        #expect(view.string.utf8.elementsEqual(corrected.utf8))
        #expect(view.selectedRange() == NSRange(location: NSMaxRange(inserted), length: 0))
        #expect(field.pressedRanges == [pasted])
        #expect(board.string(forType: .string) == "Fixture clipboard")

        _ = try await editor.replace(undo, with: target.text)
        #expect(view.string.utf8.elementsEqual(original.utf8))
        #expect(view.selectedRange() == NSRange(location: NSMaxRange(span), length: 0))
        #expect(field.pressedRanges == [pasted, restored])
        #expect(board.string(forType: .string) == "Fixture clipboard")
        #expect(!window.isVisible)
    }

    // TextEdit keeps a list item's level only in its paragraph style, and a plain-text paste takes
    // the style where it starts. One paste over two items would move the nested one up a level.
    @Test func fixesKeepEachListItemsLevelInRichText() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Fixture clipboard", forType: .string))

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = NSTextView(frame: try #require(window.contentView).bounds)
        view.isRichText = true
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        let outer = NSTextList(markerFormat: .hyphen, options: 0)
        let inner = NSTextList(markerFormat: .hyphen, options: 0)
        let document = NSMutableAttributedString()
        for (text, lists) in [("Intro with bold text.\n\n", []), ("Tet mesage inside a list\n", [outer]),
                              ("also nestedlist", [outer, inner])] {
            let style = NSMutableParagraphStyle()
            style.textLists = lists
            style.headIndent = CGFloat(36 * lists.count)
            document.append(NSAttributedString(string: text, attributes: [.paragraphStyle: style]))
        }
        try #require(view.textStorage).setAttributedString(document)
        window.contentView = view
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        func levels() throws -> [Int] {
            let storage = try #require(view.textStorage)
            var levels: [Int] = []
            (storage.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: storage.length),
                                                             options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
                let style = range.length > 0 ? storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) : nil
                levels.append((style as? NSParagraphStyle)?.textLists.count ?? 0)
            }
            return levels
        }
        try #require(try levels() == [0, 0, 1, 2])

        let field = CocoaPasteField(view: view, board: board)
        let editor = AccessibilityEditor(access: field)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif
        let original = view.string
        let fixed = "Intro with bold text.\n\nTest message inside a list\nAlso a nested list"
        let target = try editor.capture()
        // One stream update changes both items.
        let streamed = try await editor.replaceIncrement(target, with: fixed)
        #expect(view.string.utf8.elementsEqual(fixed.utf8))
        #expect(try levels() == [0, 0, 1, 2])

        let undo = try await editor.finishIncrement(streamed)
        _ = try await editor.replace(undo, with: original)
        #expect(view.string.utf8.elementsEqual(original.utf8))
        #expect(try levels() == [0, 0, 1, 2])
        #expect(field.pressedRanges.count == 4)
        #expect(board.string(forType: .string) == "Fixture clipboard")
    }
}
