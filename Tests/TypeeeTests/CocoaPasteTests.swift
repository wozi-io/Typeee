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

    /// The first AppKit menu action on a cold runner can take longer than
    /// the editor's paste deadline. Prove the private menu and text view
    /// are ready before starting the timed edit. Never retry a press.
    func prepareFixture() async throws {
        try #require(board.name != .general && view.string.isEmpty)
        let deadline = ContinuousClock.now + .seconds(5)
        _ = item.accessibilityPerformPress()
        while pressedRanges.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(pressedRanges == [NSRange(location: 0, length: 0)])
        try #require(view.string == board.string(forType: .string))
        pressedRanges.removeAll()
    }

    func replaceSelection(with text: String, in field: AccessibilityField) throws -> PasteboardLease? {
        try field.check(read())
        try #require(board.name != .general)
        try #require(menu.item(at: 0) === item)
        let lease = try PasteboardLease.prepare(text, board: board)
        // AppKit can enqueue a press and still return false. Dispatch only
        // once and let the editor verify the actual change asynchronously.
        _ = item.accessibilityPerformPress()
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
        window.contentView = view
        window.makeFirstResponder(view)
        let field = CocoaPasteField(view: view, board: board)
        try await field.prepareFixture()
        view.string = original
        let span = selection ? (original as NSString).range(of: "teh") : NSRange(location: 0, length: original.utf16.count)
        view.setSelectedRange(selection ? span : NSRange(location: NSMaxRange(span), length: 0))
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
        let undo = try await editor.replace(target, with: replacement)
        #expect(view.string.utf8.elementsEqual(corrected.utf8))
        #expect(view.selectedRange() == NSRange(location: NSMaxRange(inserted), length: 0))
        #expect(field.pressedRanges == [span])
        #expect(board.string(forType: .string) == "Fixture clipboard")

        _ = try await editor.replace(undo, with: target.text)
        #expect(view.string.utf8.elementsEqual(original.utf8))
        #expect(view.selectedRange() == NSRange(location: NSMaxRange(span), length: 0))
        #expect(field.pressedRanges == [span, inserted])
        #expect(board.string(forType: .string) == "Fixture clipboard")
        #expect(!window.isVisible)
    }
}
