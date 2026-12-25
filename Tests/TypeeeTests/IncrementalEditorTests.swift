import AppKit
import Testing
@testable import Typeee

/// Simulates the AX read/write boundary, with optional paste through a private board.
@MainActor
private final class IncrementalField: AccessibilityAccess {
    private let element = AXUIElementCreateApplication(getpid())
    var text: String
    var selection: NSRange
    var pid = getpid()
    var bundle = "test.editor"
    var board: NSPasteboard?
    var newerClipboard = false
    var corruptWrite = false
    /// Never put the caret after a trailing line break.
    var stopsBeforeFinalBreak = false
    private(set) var ranges: [NSRange] = []
    private(set) var payloads: [String] = []
    private(set) var moves: [NSRange] = []

    init(_ text: String, selection: NSRange = NSRange(location: 0, length: 0)) {
        self.text = text
        self.selection = selection
    }

    func read() -> AccessibilityField {
        AccessibilityField(pid: pid, bundleIdentifier: bundle,
                           element: element, frame: nil, value: text, selection: selection)
    }

    func select(_ range: NSRange, in field: AccessibilityField) throws {
        try field.check(read())
        moves.append(range)
        selection = range
        settleCaret()
    }

    private func settleCaret() {
        guard stopsBeforeFinalBreak, text.hasSuffix("\n"),
              selection == NSRange(location: text.utf16.count, length: 0) else { return }
        selection.location -= 1
    }

    private func apply(_ value: String, to field: AccessibilityField) throws {
        try field.check(read())
        let range = try #require(AccessibilityField.exactRange(selection, in: text))
        ranges.append(selection)
        payloads.append(value)
        text.replaceSubrange(range, with: value)
        if corruptWrite { text += "!" }
        selection = NSRange(location: selection.location + value.utf16.count, length: 0)
        settleCaret()
    }

    func replaceSelection(with value: String, in field: AccessibilityField) throws -> PasteboardLease? {
        try #require(selection.length > 0 && !value.isEmpty)
        guard let board else {
            try apply(value, to: field)
            return nil
        }
        try #require(board.name != .general)
        let lease = try PasteboardLease.prepare(value, board: board)
        let payload = try #require(board.string(forType: .string))
        try apply(payload, to: field)
        if newerClipboard {
            newerClipboard = false
            board.clearContents()
            board.setString("newer", forType: .string)
        }
        return lease
    }
}

@MainActor
struct IncrementalEditorTests {
    @Test func interruptedAfterSelectionNeverDispatchesPaste() async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.setString("untouched", forType: .string)
        let caret = NSRange(location: 3, length: 0)
        let field = IncrementalField("Try teh example", selection: caret)
        field.board = board
        let editor = AccessibilityEditor(access: field)
        let snapshot = try editor.capture()
        do {
            _ = try await editor.replaceIncrement(snapshot, with: "Try the example", allowWrite: {
                field.moves.isEmpty
            })
            Issue.record("Wrote after cancellation")
        } catch EditorError.cancelled {}
        #expect(!field.moves.isEmpty)
        #expect(field.ranges.isEmpty)
        #expect(field.selection == caret)
        #expect(field.text == "Try teh example")
        #expect(board.string(forType: .string) == "untouched")
    }

    @Test func selectedEditsStayLocalAndUndoRestoresOriginalTarget() async throws {
        let prefix = "👋🏽 cafe\u{301} ["
        let original = "teh cot.\n"
        let full = prefix + original + "] end"
        let start = prefix.utf16.count
        let selected = NSRange(location: start, length: original.utf16.count)
        let host = IncrementalField(full, selection: selected)
        let editor = AccessibilityEditor(access: host)
        let before = try editor.capture()
        let first = try await editor.replaceIncrement(before, with: "the cot.\n")
        #expect(first.isSelection && first.text == "the cot.\n")
        try editor.verify(first)
        let last = try await editor.replaceIncrement(first, with: "the cat.\n")
        #expect(host.payloads == ["he", "a"])
        #expect(host.ranges == [NSRange(location: start + 1, length: 2), NSRange(location: start + 5, length: 1)])
        #expect(host.selection == NSRange(location: start + 6, length: 0))
        let done = try await editor.finishIncrement(last)
        #expect(done.isSelection && done.text == "the cat.\n")
        #expect(host.selection == NSRange(location: NSMaxRange(selected), length: 0))
        let moves = host.moves
        _ = try await editor.finishIncrement(done)
        #expect(host.moves == moves)
        _ = try await editor.replace(done, with: before.text)
        // The selection holds a line break, so Undo pastes only the changed part of its line.
        #expect(host.ranges.last == NSRange(location: start + 1, length: 5))
        #expect(host.selection == NSRange(location: NSMaxRange(selected), length: 0))
        #expect(host.text.utf8.elementsEqual(full.utf8))
    }

    @Test func wholeFieldUsesByteExactGraphemesAndHandlesChangingLengths() async throws {
        let original = "  cafe\u{301} 🦦\n"
        let host = IncrementalField(original)
        let editor = AccessibilityEditor(access: host)
        let before = try editor.capture()
        let same = try await editor.replaceIncrement(before, with: original)
        #expect(host.moves.isEmpty && host.payloads.isEmpty)
        let changed = try await editor.replaceIncrement(same, with: "  café 🦦\n")
        #expect(!changed.isSelection)
        #expect(host.ranges == [NSRange(location: 5, length: 2)])
        #expect(host.payloads.first?.utf8.count == 2)
        let final = "  café 🦦!\n"
        let update = try await editor.replaceIncrement(changed, with: final)
        #expect(host.ranges.last == NSRange(location: "  café ".utf16.count, length: "🦦".utf16.count))
        #expect(host.payloads.last == "🦦!")
        #expect(host.text.utf8.elementsEqual(final.utf8))
        let done = try await editor.finishIncrement(update)
        #expect(host.selection.location == final.utf16.count)
        _ = try await editor.replace(done, with: before.text)
        #expect(host.text.utf8.elementsEqual(original.utf8))
    }

    @Test(arguments: ["com.apple.TextEdit", "com.anysphere.sand", "test.editor"])
    func pasteAnchorsStayInSelectionAndRespectNewerClipboard(bundle: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        let host = IncrementalField("[🦦x]", selection: NSRange(location: 1, length: 3))
        host.bundle = bundle
        host.board = board
        let editor = AccessibilityEditor(access: host)
        let before = try editor.capture()
        let first = try await editor.replaceIncrement(before, with: "A🦦x")
        #expect(board.string(forType: .string) == "original")
        host.newerClipboard = true
        let second = try await editor.replaceIncrement(first, with: "A🦦x!")
        #expect(board.string(forType: .string) == "newer")
        let third = try await editor.replaceIncrement(second, with: "A🦦!")
        let last = try await editor.replaceIncrement(third, with: "🦦!")
        #expect(host.payloads == ["A🦦", "x!", "🦦", "🦦"])
        #expect(host.ranges == [NSRange(location: 1, length: 2), NSRange(location: 4, length: 1),
                                NSRange(location: 2, length: 3), NSRange(location: 1, length: 3)])
        #expect(host.text == "[🦦!]")
        _ = try await editor.replace(last, with: before.text)
        #expect(host.text == "[🦦x]")
        #expect(board.string(forType: .string) == "newer")
    }

    @Test(arguments: [true, false])
    func rollbackRestoresOriginalSelectionOrInsertionPoint(selected: Bool) async throws {
        let text = "🦦 teh fox"
        let range = NSRange(location: 3, length: selected ? 3 : 0)
        let host = IncrementalField(text, selection: range)
        let editor = AccessibilityEditor(access: host)
        let original = try editor.capture()
        let changed = try await editor.replaceIncrement(original, with: selected ? "their" : "🦦 their fox")
        let restored = try await editor.replace(changed, with: original.text)
        #expect(host.text == text && host.selection != range)
        try await editor.restoreSelection(of: original, after: restored)
        try editor.verify(original)
        #expect(host.selection == range && host.payloads.count == 2)
    }

    @Test func caretStoppedBeforeFinalBreakIsNotAFailedEdit() async throws {
        let text = "teh fox\n"
        let insertion = NSRange(location: 2, length: 0)
        let host = IncrementalField(text, selection: insertion)
        host.stopsBeforeFinalBreak = true
        let editor = AccessibilityEditor(access: host)
        let original = try editor.capture()
        let step = try await editor.replaceIncrement(original, with: "the fox\n")
        let done = try await editor.finishIncrement(step)
        #expect(host.text == "the fox\n" && host.selection == NSRange(location: 7, length: 0))
        try editor.verify(done)
        // Undo replaces the whole target, so its caret stops early too.
        let undone = try await editor.replace(done, with: original.text)
        #expect(host.text == text && host.payloads.count == 2)
        try await editor.restoreSelection(of: original, after: undone)
        #expect(host.selection == insertion)
    }

    @Test func rollbackCannotMoveAUserCaretOrCrossFields() async throws {
        let host = IncrementalField("teh fox", selection: NSRange(location: 0, length: 3))
        let editor = AccessibilityEditor(access: host)
        let original = try editor.capture()
        let changed = try await editor.replaceIncrement(original, with: "the")
        let restored = try await editor.replace(changed, with: original.text)
        let moves = host.moves
        host.selection = NSRange(location: 1, length: 0)
        do {
            try await editor.restoreSelection(of: original, after: restored)
            Issue.record("Overwrote a newer caret")
        } catch EditorError.changed {}
        host.selection = NSRange(location: 3, length: 0)
        host.text += "!"
        do {
            try await editor.restoreSelection(of: original, after: restored)
            Issue.record("Moved the caret in modified text")
        } catch EditorError.changed {}
        host.text = "teh fox"
        host.pid += 1
        do {
            try await editor.restoreSelection(of: original, after: restored)
            Issue.record("Moved the caret after a focus switch")
        } catch EditorError.cancelled {}
        #expect(host.moves == moves && host.payloads.count == 2)
    }

    @Test func staleSnapshotsCannotWriteOrMoveCaret() async throws {
        let host = IncrementalField("teh two")
        let editor = AccessibilityEditor(access: host)
        let snapshot = try editor.capture()
        let step = try await editor.replaceIncrement(snapshot, with: "the two")
        let moves = host.moves
        host.selection = NSRange(location: 0, length: 0)
        do {
            _ = try await editor.finishIncrement(step)
            Issue.record("Moved a user caret")
        } catch EditorError.changed {}
        host.selection = NSRange(location: 3, length: 0)
        host.text += "!"
        do {
            _ = try await editor.replaceIncrement(step, with: "the two")
            Issue.record("Skipped verification on an unchanged update")
        } catch EditorError.changed {}
        host.pid += 1
        do {
            _ = try await editor.replaceIncrement(step, with: "the three")
            Issue.record("Retargeted a stream")
        } catch EditorError.cancelled {}
        #expect(host.payloads == ["he"] && host.moves == moves)
        #expect(host.text == "the two!")
    }

    @Test func refusesUnsafeBoundaryAndNeverRetriesAnUnconfirmedEdit() async throws {
        let host = IncrementalField("abc", selection: NSRange(location: 1, length: 1))
        let editor = AccessibilityEditor(access: host)
        let before = try editor.capture()
        for invalid in ["", "\u{301}x"] {
            do {
                _ = try await editor.replaceIncrement(before, with: invalid)
                Issue.record("Accepted an empty target or merged across the selection")
            } catch EditorError.rejected {}
        }
        #expect(host.payloads.isEmpty && host.moves.isEmpty)
        host.corruptWrite = true
        do {
            _ = try await editor.replaceIncrement(before, with: "B")
            Issue.record("Accepted the wrong field contents")
        } catch EditorError.unexpectedResult {}
        #expect(host.payloads == ["B"])
        #expect(host.text == "aBc!")
    }
}
