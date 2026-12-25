import ApplicationServices
import Foundation
import Testing
@testable import Typeee

@MainActor
struct AccessibilityEditorTests {
    @Test func largeFieldSelectionSurvivesIncrementalChangesAndUndo() async throws {
        let passage = "teh example"
        let original = passage + "中文本" + String(repeating: "a", count: 11_986)
        let host = FakeField(original, selection: NSRange(location: 0, length: passage.utf16.count))
        host.clipValue = true
        let editor = host.makeEditor()
        let target = try editor.capture()
        #expect(target.text == passage)
        let preview = try await editor.replaceIncrement(target, with: "the first example")
        let final = try await editor.replaceIncrement(preview, with: "the example")
        let undo = try await editor.finishIncrement(final)
        #expect(host.text == "the example" + original.dropFirst(passage.count))
        _ = try await editor.replace(undo, with: passage)
        #expect(host.text == original)
        #expect(host.writes == 3)
    }

    @Test func aSelectionPastThePrefixCanBeEditedAndUndone() async throws {
        let prefix = String(repeating: "文", count: 4_800)
        let host = FakeField(prefix + "teh!", selection: NSRange(location: 4_800, length: 3))
        host.clipValue = true
        let editor = host.makeEditor()
        let target = try editor.capture()
        #expect(target.text == "teh")
        let undo = try await editor.replace(target, with: "the first")
        #expect(host.text == prefix + "the first!")
        _ = try await editor.replace(undo, with: target.text)
        #expect(host.text == prefix + "teh!")
    }

    @Test func wholeFieldLimitUsesAllCharactersEvenWhenAXValueIsClipped() throws {
        let host = FakeField(String(repeating: "文", count: 4_804))
        host.clipValue = true
        let editor = host.makeEditor()
        #expect(throws: EditorError.tooLong(4_804)) { try editor.capture() }
        host.text = String(repeating: "文", count: 3_360)
        #expect(try editor.capture().text == host.text)
        #expect(host.writes == 0)
    }

    @Test func changesBeyondThePrefixBlockWritesAndInvalidateSameSizeReplacements() async throws {
        let host = FakeField("teh" + String(repeating: "a", count: 12_000),
                             selection: NSRange(location: 0, length: 3))
        host.clipValue = true
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.text += "!"
        await expectFailure(.changed, editor, target, with: "the")
        #expect(host.writes == 0)
        let next = try editor.capture()
        host.afterWriteRead = { $0.text = $0.text.dropLast() + "?" }
        await expectFailure(.unexpectedResult, editor, next, with: "the")
        #expect(host.text.hasSuffix("?"))
        #expect(host.writes == 1)
    }

    @Test func rejectsGrowthBeyondRangeBudgetBeforeSelectingOrWriting() async throws {
        let host = FakeField(String(repeating: "a", count: AccessibilityText.rangeLimit),
                             selection: NSRange(location: 0, length: 1))
        host.clipValue = true
        let editor = host.makeEditor()
        await expectFailure(.rejected, editor, try editor.capture(), with: "ab")
        #expect(host.selectionWrites == 0 && host.writes == 0)
    }

    @Test func selectionAndUndoPreserveSurroundingUnicode() async throws {
        let prefix = "🙋🏽‍♀️ e\u{301}\n"
        let suffix = "\n\nhttps://example.org "
        let original = "  teh 👋  "
        let correction = "  the 👋!  "
        let host = FakeField(prefix + original + suffix,
                             selection: NSRange(location: prefix.utf16.count, length: original.utf16.count))
        let editor = host.makeEditor()
        let target = try editor.capture()
        #expect(target.isSelection)
        #expect(target.text == original)
        let undo = try await editor.replace(target, with: correction)
        #expect(host.text == prefix + correction + suffix)
        #expect(host.selection == NSRange(location: (prefix + correction).utf16.count, length: 0))
        #expect(undo.text == correction)
        _ = try await editor.replace(undo, with: original)
        #expect(host.text.utf8.elementsEqual((prefix + original + suffix).utf8))
        #expect(host.writes == 2)
    }

    @Test func collapsedCaretTargetsWholeField() async throws {
        let host = FakeField("  helllo\n", selection: NSRange(location: 3, length: 0))
        let editor = host.makeEditor()
        let target = try editor.capture()
        #expect(!target.isSelection)
        #expect(target.text == host.text)
        let fixed = try await editor.replace(target, with: "  hello\n")
        #expect(host.text == "  hello\n")
        #expect(host.selection == NSRange(location: host.text.utf16.count, length: 0))
        _ = try await editor.replace(fixed, with: target.text)
        #expect(host.text == target.text)
    }

    @Test func enforcesTargetLimitsAndRejectsBrokenUTF16Ranges() throws {
        let host = FakeField(" \t\n")
        let editor = host.makeEditor()
        #expect(throws: EditorError.empty) { try editor.capture() }
        host.text = String(repeating: "👋", count: 4_001)
        #expect(throws: EditorError.tooLong(4_001)) { try editor.capture() }
        host.selection = NSRange(location: 1, length: 1)
        #expect(throws: EditorError.unreadable) { try editor.capture() }
        host.selection = NSRange(location: 2, length: 8_000)
        let target = try editor.capture()
        #expect(target.text.count == 4_000)
        host.text = "e\u{301}"
        host.selection = NSRange(location: 0, length: 1)
        #expect(throws: EditorError.unreadable) { try editor.capture() }
        #expect(host.writes == 0)
    }

    @Test func refusesToOverwriteChangedTextFieldOrRange() async throws {
        let host = FakeField("café")
        let editor = host.makeEditor()
        let snapshot = try editor.capture()
        host.text = "cafe\u{301}"
        await expectFailure(.changed, editor, snapshot, with: "coffee")
        host.text = snapshot.text
        host.selection = NSRange(location: 1, length: 0)
        await expectFailure(.changed, editor, snapshot, with: "coffee")
        host.selection = NSRange(location: 0, length: 0)
        host.element = AXUIElementCreateSystemWide()
        await expectFailure(.cancelled, editor, snapshot, with: "coffee")
        #expect(host.writes == 0)
    }

    @Test func refusesUndoIfUserHasTyped() async throws {
        let host = FakeField("teh")
        let editor = host.makeEditor()
        let undo = try await editor.replace(editor.capture(), with: "the")
        host.text += " fox"
        await expectFailure(.changed, editor, undo, with: "teh")
        #expect(host.text == "the fox")
        #expect(host.writes == 1)
    }

    @Test func refusesUnexpectedSelectionAndNeverRepeatsAnUnverifiedWrite() async throws {
        let host = FakeField("teh")
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.ignoreSelection = true
        await expectFailure(.changed, editor, target, with: "the")
        #expect(host.writes == 0)
        host.ignoreSelection = false
        host.ignoreWrite = true
        await expectFailure(.unchangedAfterWrite, editor, target, with: "the")
        #expect(host.readBacks > 1)
        #expect(host.writes == 1)
    }

    @Test func excludesPrivateAndNoneditableContexts() {
        for identifier in [
            "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
            "dev.warp.Warp-Stable", "com.termius-dmg.mac", "com.cmuxterm.app",
            "example.VirtualTerminal", "example.shell", "org.example.VT100",
        ] {
            #expect(throws: EditorError.terminal) {
                try AccessibilityPolicy.checkApp(identifier, pid: 1, secureInput: false)
            }
        }
        #expect(throws: EditorError.secure) {
            try AccessibilityPolicy.checkApp("example", pid: 1, secureInput: true)
        }
        #expect(throws: EditorError.unfocused) {
            try AccessibilityPolicy.checkApp("example", pid: ProcessInfo.processInfo.processIdentifier, secureInput: false)
        }
        #expect(throws: EditorError.secure) {
            try AccessibilityPolicy.checkRole("AXTextField", subrole: "AXSecureTextField")
        }
        #expect(throws: EditorError.unsupported) {
            try AccessibilityPolicy.checkRole("AXWebArea", subrole: nil)
        }
    }

    @Test func acceptsEditableControlsAcrossAppsButRejectsReadOnlySurfaces() throws {
        try AccessibilityPolicy.checkRole("AXTextField", subrole: "AXSearchField")
        try AccessibilityPolicy.checkRole("AXComboBox", subrole: nil)
        try AccessibilityPolicy.checkRole("AXGroup", subrole: nil, editable: true)
        try AccessibilityPolicy.checkRole("AXWebArea", subrole: nil, editable: true)
        for role in ["AXWebArea", "AXGroup", "AXStaticText", "AXButton"] {
            #expect(throws: EditorError.unsupported) {
                try AccessibilityPolicy.checkRole(role, subrole: nil)
            }
        }
        #expect(throws: EditorError.unsupported) {
            try AccessibilityPolicy.checkRole("AXTextArea", subrole: nil, editable: false)
        }
        #expect(throws: EditorError.unsupported) {
            try AccessibilityPolicy.checkRole("AXTextField", subrole: nil, editable: true, enabled: false)
        }
    }

    @Test func editableCredentialsAreStillProtected() throws {
        for role in ["AXTextField", "AXComboBox", "AXGroup", "AXWebArea"] {
            #expect(throws: EditorError.secure) {
                try AccessibilityPolicy.checkRole(role, subrole: "AXSecureTextField", editable: true)
            }
        }
        #expect(throws: EditorError.secure) {
            try AccessibilityPolicy.checkRole("AXSecureTextField", subrole: nil, editable: true)
        }
        for label in ["currentPassword", "Secure text field", "Passcode", "Enter your PIN", "otp",
                      "one-time-code", "API Key", "CVV", "登录密码", "驗證碼"] {
            #expect(throws: EditorError.secure) {
                try AccessibilityPolicy.checkSensitiveField([nil, "AXTextField", label])
            }
        }
        try AccessibilityPolicy.checkSensitiveField(["Shopping list", "Write a message", "Pinboard", "Topic"])
    }

    @Test func rejectsEmbeddedTerminalMetadataInAnyHost() throws {
        for label in [
            "Terminal input", "xterm-helper-textarea", "Integrated Terminal", "PowerShell",
            "Shell prompt", "debug console", "AXVT100View", "VT", "command line", "zsh",
        ] {
            #expect(throws: EditorError.terminal) {
                try AccessibilityPolicy.checkMetadata(["AXTextArea", nil, "text area", label])
            }
        }
        try AccessibilityPolicy.checkMetadata(["AXTextArea", nil, "Code editor", "Write a message"])
        try AccessibilityPolicy.checkApp("com.microsoft.VSCode", pid: 1, secureInput: false)
        #expect(throws: EditorError.terminal) {
            try AccessibilityPolicy.checkApp("org.example", pid: 1, secureInput: false, name: "SSH Terminal")
        }
    }

    @Test func codeEditorsAllowOrdinaryMultilineFieldsAndSelections() async throws {
        for identifier in ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "com.cursor.cursor"] {
            let host = FakeField("teh\nnext!")
            host.identifier = identifier
            let editor = host.makeEditor()
            let whole = try editor.capture()
            #expect(!whole.isSelection && whole.text == "teh\nnext!")
            let fixed = try await editor.replace(whole, with: "the\nnext!")
            _ = try await editor.replace(fixed, with: whole.text)
            host.selection = NSRange(location: 0, length: 8)
            let target = try editor.capture()
            #expect(target.isSelection && target.text == "teh\nnext")
            let undo = try await editor.replace(target, with: "the\nnext line")
            #expect(host.text == "the\nnext line!")
            _ = try await editor.replace(undo, with: target.text)
            #expect(host.text == whole.text)
        }
    }

    @Test func delayedSelectionReplacementIsVerifiedAndUndoable() async throws {
        let host = FakeField("👋 teh!", selection: NSRange(location: 3, length: 3))
        let editor = host.makeEditor()
        let target = try editor.capture()
        // The setter accepts the edit but the next two AX reads see stale state.
        host.ignoreWrite = true
        host.afterWriteRead = { field in
            if field.readBacks == 3 {
                field.text = "👋 the fox!"
                field.selection = NSRange(location: 10, length: 0)
            }
        }
        let undo = try await editor.replace(target, with: "the fox")
        #expect(host.readBacks >= 3)
        #expect(host.writes == 1)
        #expect(undo.text == "the fox")
        #expect(host.selectionWrites == 0)
        host.ignoreWrite = false
        host.afterWriteRead = nil
        _ = try await editor.replace(undo, with: target.text)
        #expect(host.text == "👋 teh!")
        #expect(host.writes == 2)
    }

    @Test func neverReplaysAnIgnoredSelectionWrite() async throws {
        let host = FakeField("teh fox", selection: NSRange(location: 0, length: 3))
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.ignoreWrite = true
        await expectFailure(.unchangedAfterWrite, editor, target, with: "the")
        #expect(host.readBacks > 1)
        #expect(host.writes == 1)
        #expect(host.selectionWrites == 0)
        #expect(host.text == "teh fox")
    }

    @Test func wholeFieldWriteWaitsForRequestedSelection() async throws {
        let host = FakeField("teh", selection: NSRange(location: 1, length: 0))
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.ignoreSelection = true
        var observedRanges: [NSRange] = []
        host.afterSelectionRead = { field in
            observedRanges.append(field.selection)
            #expect(field.writes == 0)
            if observedRanges.count == 2 { field.selection = NSRange(location: 0, length: 3) }
        }
        _ = try await editor.replace(target, with: "the")
        #expect(observedRanges.count == 2)
        #expect(host.selectionWrites == 1)
        #expect(host.writes == 1)
        #expect(host.text == "the")
    }

    @Test func temporaryInconsistencyCanSettleWithoutRewriting() async throws {
        let host = FakeField("teh", selection: NSRange(location: 0, length: 3))
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.afterWriteRead = { field in
            if field.readBacks == 1 { throw EditorError.changed }
            if field.readBacks == 2 { throw EditorError.unreadable }
        }
        _ = try await editor.replace(target, with: "the")
        #expect(host.readBacks >= 3)
        #expect(host.writes == 1)
        #expect(host.text == "the")
    }

    @Test(arguments: [true, false])
    func stopsPollingIfFocusOrTextChanges(changeFocus: Bool) async throws {
        let host = FakeField("teh", selection: NSRange(location: 0, length: 3))
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.ignoreWrite = true
        host.afterWriteRead = { field in
            guard field.readBacks == 2 else { return }
            if changeFocus { field.element = AXUIElementCreateSystemWide() }
            else { field.text = "More typing" }
        }
        await expectFailure(.unexpectedResult, editor, target, with: "the")
        #expect(host.readBacks == 2)
        #expect(host.writes == 1)
        #expect(host.selectionWrites == 0)
        #expect(host.text == (changeFocus ? "teh" : "More typing"))
    }

    @Test func cancellationStopsPollingBeforeAnotherRead() async throws {
        let host = FakeField("teh", selection: NSRange(location: 0, length: 3))
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.ignoreWrite = true
        let operation = Task { @MainActor in
            _ = try await editor.replace(target, with: "the")
        }
        host.afterWriteRead = { _ in
            // Schedule cancellation on the next main-actor turn, during the wait.
            Task { @MainActor in operation.cancel() }
        }
        defer { host.afterWriteRead = nil }
        do {
            try await operation.value
            Issue.record("A cancelled replacement returned a snapshot")
        } catch is CancellationError {}
        #expect(host.readBacks == 1)
        #expect(host.writes == 1)
        #expect(host.selectionWrites == 0)
    }

    @Test func delayedCaretNeedsNoAdditionalTextWrite() async throws {
        let host = FakeField("teh", selection: NSRange(location: 0, length: 3))
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.afterWriteRead = { field in
            // The host already reports corrected text but still shows the selection.
            field.selection = field.readBacks < 3 ? NSRange(location: 0, length: 3)
                                                  : NSRange(location: 3, length: 0)
        }
        let undo = try await editor.replace(target, with: "the")
        #expect(host.readBacks >= 3)
        #expect(host.writes == 1)
        #expect(host.selectionWrites <= 1)
        #expect(undo.text == "the")
        try editor.verify(undo)
    }

    @Test(arguments: [true, false])
    func caretStepStillRejectsASelectionOrChangedText(changesText: Bool) async throws {
        let host = FakeField("teh", selection: NSRange(location: 0, length: 3))
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.afterWriteRead = { field in
            field.selection = NSRange(location: 0, length: changesText ? 0 : 3)
            if changesText, field.readBacks > 1 { field.text = "the user kept typing" }
        }
        await expectFailure(.unexpectedResult, editor, target, with: "the")
        #expect(host.writes == 1)
    }

    @Test func textMarkerSnapshotValidatesUTF16BoundariesPrefixAndExactBytes() throws {
        let reply = "👋 e\u{301} I like this a lot. This is one if the good design too"
        let quoted = "\nOn 13 Dec 2026, Kevin wrote:\nHi Xinyang"
        let full = reply + quoted
        let start = "👋 e\u{301} ".utf16.count
        let selected = "I like this a lot. This is one if the good design too"
        let resolved = try TextMarkerSnapshot.resolve(
            text: full, selected: selected,
            startIndex: start, endIndex: start + selected.utf16.count,
            prefixLength: start
        )
        #expect(resolved == NSRange(location: start, length: selected.utf16.count))
        #expect(try TextMarkerSnapshot.resolve(
            text: full, selected: selected,
            startIndex: start, endIndex: start + selected.utf16.count,
            prefixLength: nil
        ) == resolved)
        #expect(try TextMarkerSnapshot.resolve(
            text: full, selected: "",
            startIndex: full.utf16.count, endIndex: full.utf16.count,
            prefixLength: full.utf16.count
        ) == NSRange(location: full.utf16.count, length: 0))

        #expect(throws: TextMarkerSnapshot.ValidationError.invalidSelection) {
            try TextMarkerSnapshot.resolve(text: full, selected: "", startIndex: -1, endIndex: 0, prefixLength: nil)
        }
        #expect(throws: TextMarkerSnapshot.ValidationError.invalidSelection) {
            try TextMarkerSnapshot.resolve(text: full, selected: "", startIndex: 5, endIndex: 3, prefixLength: nil)
        }
        #expect(throws: TextMarkerSnapshot.ValidationError.invalidValue) {
            try TextMarkerSnapshot.resolve(text: full, selected: "", startIndex: 0, endIndex: full.utf16.count + 1, prefixLength: 0)
        }
        // Splits the leading surrogate pair or combining accent.
        #expect(throws: TextMarkerSnapshot.ValidationError.invalidBoundary) {
            try TextMarkerSnapshot.resolve(text: full, selected: "", startIndex: 1, endIndex: 2, prefixLength: 1)
        }
        #expect(throws: TextMarkerSnapshot.ValidationError.invalidBoundary) {
            try TextMarkerSnapshot.resolve(text: full, selected: "", startIndex: 3, endIndex: 4, prefixLength: 3)
        }
        // Prefix length mismatch catches element-vs-document index drift even on a collapsed caret.
        #expect(throws: TextMarkerSnapshot.ValidationError.inconsistentSelection) {
            try TextMarkerSnapshot.resolve(text: full, selected: "", startIndex: start, endIndex: start, prefixLength: start + 1)
        }
        // Canonical-equivalent UTF-8 mismatch (NFD vs NFC) is rejected.
        #expect(throws: TextMarkerSnapshot.ValidationError.inconsistentSelection) {
            try TextMarkerSnapshot.resolve(text: "café", selected: "cafe\u{301}", startIndex: 0, endIndex: 4, prefixLength: 0)
        }
    }

    @Test func textMarkerModeFixesMailSelectionPreservesQuoteAndRejectsModeSwitch() async throws {
        let reply = "I like this a lot. This is one if the good design too"
        let quoted = "\nOn 13 Dec 2026, Kevin wrote:\nHi Xinyang"
        let host = FakeField(reply + quoted, selection: NSRange(location: 0, length: reply.utf16.count))
        host.identifier = "com.apple.mail"
        host.selectionMode = .textMarkers
        let editor = host.makeEditor()
        let target = try editor.capture()
        #expect(target.isSelection && target.text == reply && target.bundleIdentifier == "com.apple.mail")

        let fixed = "I like this a lot. This is one of the best designs too"
        let after = try await editor.replace(target, with: fixed)
        #expect(host.text == fixed + quoted)
        #expect(host.selection == NSRange(location: fixed.utf16.count, length: 0))

        // Undo selects the replaced range and restores the exact original reply.
        _ = try await editor.replace(after, with: reply)
        #expect(host.text == reply + quoted)

        // Switching selection mode invalidates the captured snapshot.
        let beforeSwitch = try editor.capture()
        host.selectionMode = .range
        await expectFailure(.cancelled, editor, beforeSwitch, with: fixed)
    }

    // An older WebKit's report of a Mail draft with a nested list, captured from a contenteditable
    // web view. Its indices, lengths and AXValue all skip the markers.
    private static let listReport = "Hello there,\n• First item has a tpyo\n• Second item\n◦ Nested item with a tpyo\n◦ Another nested\nThanks"
    private static let listText = "Hello there,\nFirst item has a tpyo\nSecond item\nNested item with a tpyo\nAnother nested\nThanks"

    @Test func listMarkersWebKitAddsNeverReachTheFieldText() throws {
        let text = Self.listText
        let canonical = try TextMarkerSnapshot.canonical(Self.listReport, length: text.utf16.count) { _, _, _ in
            Issue.record("Markers that add up need no further reads")
            return true
        }
        #expect(canonical.text == text && canonical.leading == 0)

        // Both WebKit versions put the marker on a selection that starts the nested line.
        let nested = (text as NSString).range(of: "Nested item with a tpyo")
        #expect(try TextMarkerSnapshot.resolve(
            text: text, selected: "◦ Nested item with a tpyo",
            startIndex: nested.location, endIndex: NSMaxRange(nested), prefixLength: nested.location
        ) == nested)
        let word = (text as NSString).range(of: "tpyo", options: .backwards)
        #expect(try TextMarkerSnapshot.resolve(
            text: text, selected: "tpyo", startIndex: word.location, endIndex: NSMaxRange(word), prefixLength: word.location
        ) == word)
        // Older WebKit also marks each later list line of a longer selection.
        let lines = (text as NSString).range(of: "Second item\nNested item")
        #expect(try TextMarkerSnapshot.resolve(
            text: text, selected: "• Second item\n◦ Nested item",
            startIndex: lines.location, endIndex: NSMaxRange(lines), prefixLength: lines.location
        ) == lines)
        #expect(throws: TextMarkerSnapshot.ValidationError.inconsistentSelection) {
            try TextMarkerSnapshot.resolve(text: text, selected: "◦ Nested item with a typo",
                                           startIndex: nested.location, endIndex: NSMaxRange(nested), prefixLength: nil)
        }

        // Newer WebKit adds no marker after the start of the range.
        #expect(try TextMarkerSnapshot.canonical(text, length: text.utf16.count) { _, _, _ in true } == (text, 0))
        // When the draft opens with a list, newer WebKit counts that marker in the prefix length.
        let opening = try TextMarkerSnapshot.canonical("• First\nSecond", length: 12) { _, _, _ in false }
        #expect(opening == ("First\nSecond", 2))
        for prefix in [6, 8] {
            #expect(try TextMarkerSnapshot.resolve(text: opening.text, selected: "Second", startIndex: 6, endIndex: 12,
                                                   prefixLength: prefix, leading: opening.leading) == NSRange(location: 6, length: 6))
        }
        #expect(throws: TextMarkerSnapshot.ValidationError.inconsistentSelection) {
            try TextMarkerSnapshot.resolve(text: opening.text, selected: "Second", startIndex: 6, endIndex: 12,
                                           prefixLength: 7, leading: opening.leading)
        }
    }

    @Test func typedBulletsAreToldApartFromListMarkers() throws {
        // Captured from WebKit: numbered, lettered, roman, square and CSS string markers, a typed
        // dash inside a list item, and a typed dash on a plain line, which has no marker.
        let report = "Intro line\n1. One\n2. Two\na. Alpha\nb. Beta\ni. Roman one\n■ Square\n- Dash string\n–En dash no space\n• - typed dash in item\n- typed dash line\nDone bold end"
        let text = "Intro line\nOne\nTwo\nAlpha\nBeta\nRoman one\nSquare\nDash string\nEn dash no space\n- typed dash in item\n- typed dash line\nDone bold end"
        let markers = [nil, "1. ", "2. ", "a. ", "b. ", "i. ", "■ ", "- ", "–", "• ", nil, nil]
        var starts: [Int: String] = [:]
        var offset = 0
        for (line, marker) in zip(text.split(separator: "\n", omittingEmptySubsequences: false), markers) {
            starts[offset] = marker
            offset += line.utf16.count + 1
        }
        // Like WebKit, an index range that starts a list line reads with that line's marker.
        func reading(_ start: Int, _ line: Substring, _ marker: Substring) throws -> Bool {
            let range = NSRange(location: start, length: line.utf16.count - marker.utf16.count)
            let reported = (starts[start] ?? "") + (text as NSString).substring(with: range)
            guard let marked = TextMarkerSnapshot.lineHasMarker(line, marker: marker, reported: reported) else {
                throw EditorError.unreadable
            }
            return marked
        }
        var checked = 0
        let canonical = try TextMarkerSnapshot.canonical(report, length: text.utf16.count) { start, line, marker in
            checked += 1
            return try reading(start, line, marker)
        }
        #expect(canonical == (text, 0))
        #expect(checked == 10)

        // Newer WebKit marks only the start of the range, so a later typed dash stands out.
        let opening = try TextMarkerSnapshot.canonical("1. One\nTwo\n- typed", length: 15) { start, line, marker in
            let reported = (start == 0 ? "1. " : "") + ("One\nTwo\n- typed" as NSString)
                .substring(with: NSRange(location: start, length: line.utf16.count - marker.utf16.count))
            guard let marked = TextMarkerSnapshot.lineHasMarker(line, marker: marker, reported: reported) else {
                throw EditorError.unreadable
            }
            return marked
        }
        #expect(opening == ("One\nTwo\n- typed", 3))

        // Without an answer from the editor, an unbalanced read fails instead of guessing.
        #expect(throws: EditorError.unreadable) {
            try TextMarkerSnapshot.canonical(report, length: text.utf16.count) { _, _, _ in throw EditorError.unreadable }
        }
        // Nothing explains an extra image placeholder, so the read fails.
        #expect(throws: TextMarkerSnapshot.ValidationError.invalidValue) {
            try TextMarkerSnapshot.canonical("Logo \u{FFFC}\nHi", length: 8) { _, _, _ in true }
        }
        #expect(TextMarkerSnapshot.lineHasMarker("- typed", marker: "- ", reported: "x typ") == nil)
    }

    @Test func rangeTextMayCarryOnlyListMarkersBeyondTheField() {
        #expect(TextMarkerSnapshot.matches("◦ Nested", "Nested"))
        #expect(TextMarkerSnapshot.matches("12. Nested\n• Next", "Nested\nNext"))
        #expect(!TextMarkerSnapshot.matches("xyz Nested", "Nested"))
        #expect(!TextMarkerSnapshot.matches("◦ Nested", "Nestee"))
        #expect(!TextMarkerSnapshot.matches("• \nNext", "\nNext"))
        #expect(!TextMarkerSnapshot.matches("• Nested", "Nested\nNext"))
        #expect(!TextMarkerSnapshot.matches("• cafe\u{301}", "café"))
    }

    @Test func textMarkerFixesWriteEachChangedLineOnItsOwn() async throws {
        let draft = "Hi Kevin,\nFirst item has a tpyo\nNested item with a tpyo\nThanks"
        let fixed = "Hi Kevin,\nFirst item has a typo\nNested item with a typo\nThanks"
        let host = FakeField(draft)
        host.identifier = "com.apple.mail"
        host.selectionMode = .textMarkers
        let editor = host.makeEditor()
        let after = try await editor.replace(try editor.capture(), with: fixed)
        #expect(host.text == fixed)
        #expect(host.payloads == ["yp", "yp"])
        #expect(host.selection == NSRange(location: fixed.utf16.count, length: 0))
        #expect(after.text == fixed)

        // Undo restores the same lines, again one at a time.
        let restored = try await editor.replace(after, with: draft)
        #expect(host.text == draft && host.payloads == ["yp", "yp", "py", "py"])

        // A stream update spanning both lines also writes them separately.
        let streamed = try await editor.replaceIncrement(restored, with: fixed)
        #expect(host.text == fixed && host.payloads.suffix(2) == ["yp", "yp"])
        #expect(streamed.text == fixed)

        // A reply that joins two lines would merge list items, so nothing is written.
        let joined = "Hi Kevin, First item has a typo\nNested item with a typo\nThanks"
        await expectFailure(.rejected, editor, try editor.capture(), with: joined)
        #expect(host.writes == 6)

        // Any other field still takes such a reply, as one paste.
        host.selectionMode = .range
        _ = try await editor.replace(try editor.capture(), with: joined)
        #expect(host.text == joined && host.payloads.last == joined)
    }

    // TextEdit reports a nested list without its markers. Each item's level lives only in its
    // paragraph style, and a paste takes the style where it starts, so a paste over the line
    // break between two items would move the second item to the first one's level.
    @Test func plainFixesNeverPasteOverALineBreak() async throws {
        let draft = "Intro with bold text.\n\nTet mesage inside a list\nalso nestedlist\n"
        let fixed = "Intro with bold text.\n\nTest message inside a list\nAlso a nested list\n"
        let host = FakeField(draft)
        host.identifier = "com.apple.TextEdit"
        let editor = host.makeEditor()
        // One stream update changes both items. Each is pasted on its own.
        let streamed = try await editor.replaceIncrement(try editor.capture(), with: fixed)
        #expect(host.text == fixed && streamed.text == fixed)
        #expect(host.payloads == ["st mes", "Also a nested "])
        let after = try await editor.finishIncrement(streamed)
        #expect(host.selection == NSRange(location: fixed.utf16.count, length: 0))

        // Undo restores the same two items instead of pasting the whole field.
        _ = try await editor.replace(after, with: draft)
        #expect(host.text == draft && host.payloads.suffix(2) == ["t me", "also nested"])
        #expect(host.replaced.count == 4 && !host.replaced.contains { $0.contains(where: \.isNewline) })
    }

    @Test(arguments: ["\r", "\r\n", "\u{2029}"])
    func everyKindOfLineBreakStaysUntouched(_ separator: String) async throws {
        // Word ends its paragraphs with "\r".
        let draft = ["Frist item", "Secnod item"].joined(separator: separator)
        let fixed = ["First item", "Second item"].joined(separator: separator)
        let host = FakeField(draft)
        let editor = host.makeEditor()
        let after = try await editor.replace(try editor.capture(), with: fixed)
        #expect(host.text == fixed && after.text == fixed)
        #expect(host.payloads == ["ir", "on"])
        #expect(!host.replaced.contains { $0.contains(where: \.isNewline) })

        // A reply that changes the kind of break goes out as one paste.
        let changed = ["First item", "Second item"].joined(separator: separator == "\r" ? "\n" : "\r")
        _ = try await editor.replace(after, with: changed)
        #expect(host.text == changed && host.payloads.last == changed)
    }

    @Test func separateCRAndLFDoNotPassAsOneCRLF() async throws {
        // Filtering into a String concatenates "\r" + "\n" into one "\r\n", hiding that three lines
        // became two. WebKit must reject without writing; range fields must fall back to one paste.
        let draft = "cat\rdog\nfox"
        let collapsed = "Cat\r\nDog"
        let web = FakeField(draft)
        web.selectionMode = .textMarkers
        await expectFailure(.rejected, web.makeEditor(), try web.makeEditor().capture(), with: collapsed)
        #expect(web.writes == 0 && web.text == draft)

        let plain = FakeField(draft)
        let editor = plain.makeEditor()
        _ = try await editor.replace(try editor.capture(), with: collapsed)
        #expect(plain.text == collapsed && plain.payloads == [collapsed])
    }

    @Test func changedLineBreakFallbackStillProtectsAttachments() async throws {
        // In a range field with an attachment, joining two lines falls back from line-by-line
        // editing to attachment-only splitting — never a single paste over U+FFFC.
        let image = "\u{FFFC}"
        let draft = "Frist\nSecnod \(image) end"
        let joined = "First Second \(image) end"
        let host = FakeField(draft)
        let editor = host.makeEditor()
        _ = try await editor.replace(try editor.capture(), with: joined)
        #expect(host.text == joined)
        #expect(!host.replaced.contains { $0.contains(image) })

        // Dropping the attachment alongside a line break change is still turned away untouched.
        let beforeDrop = host.text
        let writesBeforeDrop = host.writes
        await expectFailure(.rejected, editor, try editor.capture(), with: "First\nSecond end")
        #expect(host.writes == writesBeforeDrop && host.text == beforeDrop)
    }

    @Test(arguments: [1, 2])
    func aLineThatFailsAfterAnotherIsReportedAsUncertain(failing write: Int) async throws {
        let draft = "Frist line\nSecnod line"
        let host = FakeField(draft)
        host.selectionMode = .textMarkers
        host.rejectedWrite = write
        let editor = host.makeEditor()
        // The first failure leaves the field untouched. A later one leaves the earlier line fixed.
        await expectFailure(write == 1 ? .rejected : .unexpectedResult, editor, try editor.capture(),
                            with: "First line\nSecond line")
        #expect(host.text == (write == 1 ? draft : "First line\nSecnod line"))
    }

    @Test func attachmentsAreNeverPastedOver() async throws {
        let image = "\u{FFFC}"
        let draft = "Look at teh photo\(image) and teh chart\(image) below"
        let fixed = "Look at the photo\(image) and the chart\(image) below"
        let host = FakeField(draft)
        let editor = host.makeEditor()
        // A fix with changes on both sides of an attachment pastes each side on its own.
        let after = try await editor.replace(try editor.capture(), with: fixed)
        #expect(host.text == fixed && after.text == fixed)
        #expect(host.payloads == ["he", "he"])
        #expect(host.selection == NSRange(location: fixed.utf16.count, length: 0))

        // Undo restores the same parts, never the whole passage.
        let restored = try await editor.replace(after, with: draft)
        #expect(host.text == draft && host.payloads.suffix(2) == ["eh", "eh"])

        // A stream update that spans the attachment is split too.
        let streamed = try await editor.replaceIncrement(restored, with: fixed)
        _ = try await editor.finishIncrement(streamed)
        #expect(host.text == fixed)
        #expect(!host.replaced.contains { $0.contains(image) })
    }

    @Test func aReplyThatDropsOrAddsAnAttachmentIsNotWritten() async throws {
        let image = "\u{FFFC}"
        let draft = "teh photo\(image) is here"
        let host = FakeField(draft)
        let editor = host.makeEditor()
        for reply in ["The photo is here", "The \(image)photo\(image) is here"] {
            await expectFailure(.rejected, editor, try editor.capture(), with: reply)
        }
        #expect(host.writes == 0 && host.text == draft)
        // Text typed right after an attachment borrows the next neighbor, not the attachment.
        _ = try await editor.replace(try editor.capture(), with: "teh photo\(image)! is here")
        #expect(host.text == "teh photo\(image)! is here" && host.payloads == ["! "])
        // Words moved across an attachment are written around it, which stays where it was.
        _ = try await editor.replace(try editor.capture(), with: "The \(image)photo! is here")
        #expect(host.text == "The \(image)photo! is here")
        #expect(!host.replaced.contains { $0.contains(image) })
    }

    @Test func aStreamedFixSplitsTheWholeTargetAroundAttachments() async throws {
        // The changed span alone starts at the space before the image, so it has no neighbor of
        // its own to borrow. The whole target does.
        let image = "\u{FFFC}"
        let draft = "photo \(image) and teh chart"
        let fixed = "photo\(image) and the chart"
        let host = FakeField(draft)
        let editor = host.makeEditor()
        let streamed = try await editor.replaceIncrement(try editor.capture(), with: fixed)
        #expect(host.text == fixed && streamed.text == fixed)
        #expect(host.payloads == ["o", "he"])
        let done = try await editor.finishIncrement(streamed)
        #expect(host.selection == NSRange(location: fixed.utf16.count, length: 0))
        _ = try await editor.replace(done, with: draft)
        #expect(host.text == draft)
        #expect(!host.replaced.contains { $0.contains(image) })
    }

    @Test(arguments: [false, true])
    func aLineByLineFixIsTurnedAwayBeforeItsFirstPaste(streaming: Bool) async throws {
        // An attachment dropped on the second line must stop the fix before the first line changes.
        let image = "\u{FFFC}"
        let draft = "Hi teh\nphoto \(image) and teh"
        let host = FakeField(draft)
        host.selectionMode = .textMarkers
        let editor = host.makeEditor()
        let target = try editor.capture()
        do {
            _ = streaming ? try await editor.replaceIncrement(target, with: "Hi the\nphoto and the")
                : try await editor.replace(target, with: "Hi the\nphoto and the")
            Issue.record("Wrote a reply that drops an attachment")
        } catch { #expect((error as? EditorError) == .rejected) }
        #expect(host.writes == 0 && host.text == draft)
        let fixed = "Hi the\nphoto\(image) and the"
        _ = streaming ? try await editor.replaceIncrement(target, with: fixed) : try await editor.replace(target, with: fixed)
        #expect(host.text == fixed && host.payloads == ["he", "o", "he"])
    }

    @Test func attachmentsInsideChangedLinesAreSkippedLineByLine() async throws {
        let image = "\u{FFFC}"
        let draft = "Hi,\nteh \(image) teh\nBye"
        let fixed = "Hi,\nthe \(image) the\nBye"
        let host = FakeField(draft)
        host.selectionMode = .textMarkers
        let editor = host.makeEditor()
        _ = try await editor.replace(try editor.capture(), with: fixed)
        #expect(host.text == fixed && host.payloads == ["he", "he"])
        #expect(!host.replaced.contains { $0.contains(image) })
    }

    @Test func attachmentEditsKeepEveryAttachmentInPlace() throws {
        let image: Character = "\u{FFFC}"
        #expect(AccessibilityEditor.isAttachment(image))
        #expect(AccessibilityEditor.isAttachment("\u{FFFC}\u{301}"))
        #expect(!AccessibilityEditor.isAttachment("a"))
        let edits = try AccessibilityEditor.edits(from: "ab\(image)cd\(image)", to: "aB\(image)cd\(image)",
                                                  keeping: AccessibilityEditor.isAttachment)
        #expect(edits.map { "\($0.offset):\($0.old)>\($0.new)" } == ["1:b>B"])
        #expect(throws: EditorError.rejected) {
            try AccessibilityEditor.edits(from: "a\(image)b", to: "ab", keeping: AccessibilityEditor.isAttachment)
        }
        // Text between two attachments that is all new has nothing to paste over.
        #expect(throws: EditorError.rejected) {
            try AccessibilityEditor.edits(from: "\(image)\(image)", to: "\(image)x\(image)",
                                          keeping: AccessibilityEditor.isAttachment)
        }
        let span = try #require(AccessibilityEditor.changedSpan("a\(image)b"[...], "a\(image)xb"[...]))
        #expect(span.old == "b" && span.new == "xb")
        #expect(AccessibilityEditor.changedSpan("\(image)"[...], "\(image)x"[...]) == nil)
    }

    @Test func textTheAppHidesIsNeverOverwritten() async throws {
        // Notes counts a collapsed section in its ranges but leaves it out of what it shows.
        let note = "Title\nTeh hidden line\nTeh visible line."
        let hiddenLine = NSRange(location: 6, length: 16)
        let host = FakeField(note)
        host.hidden = HiddenText(span: hiddenLine, inSelection: false)
        let editor = host.makeEditor()
        // A fix of the whole field would paste over the collapsed section.
        #expect(throws: EditorError.partlyHidden) { try editor.capture() }

        // A selection outside it works as usual.
        host.selection = NSRange(location: 22, length: 3)
        let target = try editor.capture()
        #expect(target.text == "Teh")
        _ = try await editor.replace(target, with: "The")
        #expect(host.text == "Title\nTeh hidden line\nThe visible line.")

        // A selection that includes it is refused.
        host.selection = NSRange(location: 0, length: 26)
        host.hidden = HiddenText(span: hiddenLine, inSelection: true)
        #expect(throws: EditorError.partlyHidden) { try editor.capture() }
        #expect(host.writes == 1)
        #expect(!EditorError.partlyHidden.mayBeHiddenText)
    }

    // MARK: Local checks, as in Notes

    @Test func localChecksReadOnlyAroundTheEditAfterCapture() async throws {
        let note = String(repeating: "Lorem ipsum dolor sit amet. ", count: 40) + "Fix teh word." + String(repeating: " Tail text.", count: 40)
        let host = FakeField(note, selection: (note as NSString).range(of: "teh"))
        host.checksLocally = true
        let editor = host.makeEditor()
        let target = try editor.capture()
        #expect(host.wholeReads == 1)
        // Notes recalculates a result far from the edit without changing the length.
        let far = (note as NSString).range(of: "Lorem")
        host.text = (host.text as NSString).replacingCharacters(in: far, with: "Ipsum")
        _ = try await editor.replace(target, with: "the")
        #expect(host.text.contains("Fix the word."))
        #expect(host.wholeReads == 1)
        #expect(host.localReads > 0)
    }

    @Test func wholeChecksStillCatchAChangeFarFromTheEdit() async throws {
        let note = "Lorem ipsum. Fix teh word."
        let host = FakeField(note, selection: (note as NSString).range(of: "teh"))
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.text = "Ipsum ipsum. Fix teh word."
        await expectFailure(.changed, editor, target, with: "the")
        #expect(host.writes == 0)
    }

    @Test func localChecksCatchAShiftOrANearbyEdit() async throws {
        let note = "Intro. Fix teh word here."
        // Text added anywhere changes the length.
        let host = FakeField(note, selection: (note as NSString).range(of: "teh"))
        host.checksLocally = true
        let editor = host.makeEditor()
        let target = try editor.capture()
        host.text = "More intro. Fix teh word here."
        await expectFailure(.changed, editor, target, with: "the")
        // A same-length edit next to the target shows in the window.
        let second = FakeField(note, selection: (note as NSString).range(of: "teh"))
        second.checksLocally = true
        let secondEditor = second.makeEditor()
        let secondTarget = try secondEditor.capture()
        second.text = "Intro. Fix teh ward here."
        await expectFailure(.changed, secondEditor, secondTarget, with: "the")
        #expect(host.writes == 0 && second.writes == 0)
    }

    @Test func aLocalReadBackHasToSeeTheFixTwice() async throws {
        let note = "Fix teh word."
        let host = FakeField(note, selection: (note as NSString).range(of: "teh"))
        host.checksLocally = true
        let editor = host.makeEditor()
        let target = try editor.capture()
        let before = ContinuousClock.now
        _ = try await editor.replace(target, with: "the")
        #expect(host.text == "Fix the word.")
        #expect(host.readBacks >= 2)
        #expect(before.duration(to: .now) >= .milliseconds(80))
    }

    @Test func aLocalFixSeenOnceThenGoneIsNotAccepted() async throws {
        let note = "Fix teh word."
        let host = FakeField(note, selection: (note as NSString).range(of: "teh"))
        host.checksLocally = true
        host.afterWriteRead = { field in
            if field.readBacks >= 2 { field.text = note }
        }
        let editor = host.makeEditor()
        let target = try editor.capture()
        // The fix showed once and the caret moved, so it may have been written.
        await expectFailure(.unexpectedResult, editor, target, with: "the")
        #expect(host.writes == 1)

        // A write that never lands leaves the text and the selection alone.
        let ignored = FakeField(note, selection: (note as NSString).range(of: "teh"))
        ignored.checksLocally = true
        ignored.ignoreWrite = true
        let ignoredEditor = ignored.makeEditor()
        await expectFailure(.unchangedAfterWrite, ignoredEditor, try ignoredEditor.capture(), with: "the")
    }

    @Test func notesPastesWholeWords() async throws {
        let span = try #require(AccessibilityEditor.changedSpan("Look at teh chart"[...], "Look at the chart"[...],
                                                                wholeWords: true))
        #expect(span.old == "teh" && span.new == "the")
        let narrow = try #require(AccessibilityEditor.changedSpan("Look at teh chart"[...], "Look at the chart"[...]))
        #expect(narrow.old == "eh" && narrow.new == "he")
        // Never past an attachment, and never past the piece.
        let image = "\u{FFFC}"
        let beside = try #require(AccessibilityEditor.changedSpan("teh\(image)x"[...], "the\(image)x"[...], wholeWords: true))
        #expect(beside.old == "teh" && beside.new == "the")
        // Punctuation already keeps a paste apart from the next word.
        let punctuated = try #require(AccessibilityEditor.changedSpan("(teh)."[...], "(the)."[...], wholeWords: true))
        #expect(punctuated.old == "teh" && punctuated.new == "the")
        let path = try #require(AccessibilityEditor.changedSpan("example.com/teh/x"[...], "example.com/the/x"[...],
                                                                wholeWords: true))
        #expect(path.old == "teh" && path.new == "the")
        let comma = try #require(AccessibilityEditor.changedSpan("word, next"[...], "word; next"[...], wholeWords: true))
        #expect(comma.old == "," && comma.new == ";")
        // A run of letters with no spaces, as in Japanese, grows only so far.
        let run = String(repeating: "あ", count: 50)
        let long = try #require(AccessibilityEditor.changedSpan("\(run)x\(run)"[...], "\(run)y\(run)"[...], wholeWords: true))
        #expect(long.old.utf16.count == 1 + 2 * AccessibilityEditor.wordLimit)

        let note = "Title\nLook at teh chart\nand teh table."
        let host = FakeField(note)
        host.identifier = "com.apple.Notes"
        host.selection = NSRange(location: (note as NSString).length, length: 0)
        let editor = host.makeEditor()
        let target = try editor.capture()
        _ = try await editor.replace(target, with: "Title\nLook at the chart\nand the table.")
        #expect(host.payloads == ["the", "the"])
        #expect(host.replaced == ["teh", "teh"])
        #expect(host.text == "Title\nLook at the chart\nand the table.")
    }

    @Test func fieldReadingsCompareOnlyWhatTheySaw() {
        let element = AXUIElementCreateSystemWide()
        let part = FieldReading(pid: 1, bundleIdentifier: "x", element: element, selectionMode: .range,
                                selection: NSRange(location: 0, length: 0), count: 9, seen: .part(NSRange(location: 2, length: 3), "cde"))
        #expect(part.shows("abcdefghi"))
        #expect(part.shows("xxcdexxxx"))
        #expect(!part.shows("abcdefgh"))
        #expect(!part.shows("abCdefghi"))
        let skipped = FieldReading(pid: 1, bundleIdentifier: "x", element: element, selectionMode: .range,
                                   selection: NSRange(location: 0, length: 0), count: 9, seen: .skipped)
        #expect(!skipped.shows("abcdefghi"))
        let composed = "e\u{301}"
        let whole = FieldReading(pid: 1, bundleIdentifier: "x", element: element, selectionMode: .range,
                                 selection: NSRange(location: 0, length: 0), count: 1, seen: .whole("\u{E9}"))
        #expect(!whole.shows(composed) && whole.shows(composed, exactly: false))
    }

    @Test func localChecksHandleLongerFixesPiecesStreamsAndUndo() async throws {
        // A fix that changes the length.
        let note = "Fix teh word."
        let host = FakeField(note, selection: (note as NSString).range(of: "teh"))
        host.checksLocally = true
        let editor = host.makeEditor()
        let target = try editor.capture()
        let after = try await editor.replace(target, with: "the best")
        #expect(host.text == "Fix the best word.")
        // Typeee's Undo, then the original selection.
        let restored = try await editor.replace(after, with: "teh")
        #expect(host.text == note)
        try await editor.restoreSelection(of: target, after: restored)
        #expect(host.selection == (note as NSString).range(of: "teh"))
        #expect(host.wholeReads == 1)

        // A whole note in pieces, as Notes gets.
        let lines = "Title\nLook at teh chart\nand teh table."
        let notes = FakeField(lines, selection: NSRange(location: (lines as NSString).length, length: 0))
        notes.identifier = "com.apple.Notes"
        notes.checksLocally = true
        let notesEditor = notes.makeEditor()
        let whole = try notesEditor.capture()
        let fixed = try await notesEditor.replace(whole, with: "Title\nLook at the big chart\nand the table.")
        #expect(notes.text == "Title\nLook at the big chart\nand the table.")
        #expect(notes.payloads == ["the big", "the"])
        _ = try await notesEditor.replace(fixed, with: lines)
        #expect(notes.text == lines)
        #expect(notes.wholeReads == 1)

        // A stream of partial fixes.
        let streamed = FakeField("Fix teh wrod now.")
        streamed.selection = NSRange(location: 17, length: 0)
        streamed.checksLocally = true
        let streamEditor = streamed.makeEditor()
        let start = try streamEditor.capture()
        let step = try await streamEditor.replaceIncrement(start, with: "Fix the wrod now.")
        let next = try await streamEditor.replaceIncrement(step, with: "Fix the word now.")
        _ = try await streamEditor.finishIncrement(next)
        #expect(streamed.text == "Fix the word now.")
        #expect(streamed.wholeReads == 1)
    }

    @Test func howAFieldIsCheckedStaysFixedForTheWholeFix() async throws {
        let note = "Fix teh word."
        let host = FakeField(note, selection: (note as NSString).range(of: "teh"))
        let editor = host.makeEditor()
        let target = try editor.capture()
        // The app starts to look like it needs local checks halfway through.
        host.afterWriteRead = { $0.checksLocally = true }
        let after = try await editor.replace(target, with: "the")
        let before = host.wholeReads
        _ = try await editor.replace(after, with: "teh")
        #expect(host.text == note)
        #expect(host.wholeReads > before)
        #expect(host.localReads == 0)
    }

    @Test func aLocalWriteThatLandedElsewhereIsNotCalledUnwritten() async throws {
        // Same length, so only the caret shows that the paste went to the first "teh".
        let note = "teh one " + String(repeating: "x", count: 40) + " teh two"
        let second = (note as NSString).range(of: "teh", options: .backwards)
        let host = FakeField(note, selection: second)
        host.checksLocally = true
        host.afterWriteRead = { field in
            guard field.readBacks == 1 else { return }
            field.text = "the one " + String(repeating: "x", count: 40) + " teh two"
            field.selection = NSRange(location: 3, length: 0)
        }
        let editor = host.makeEditor()
        let target = try editor.capture()
        await expectFailure(.unexpectedResult, editor, target, with: "the")
        #expect(host.writes == 1)
    }

    @Test func windowsKeepWholeCharacters() throws {
        let text = "👨‍👩‍👧 \(String(repeating: "a", count: 40))teh\(String(repeating: "b", count: 40)) 🇫🇷"
        let focus = (text as NSString).range(of: "teh")
        let window = try #require(AccessibilityField.window(around: focus, in: text))
        #expect(window.location == focus.location - 32 && window.length == 3 + 64)
        let short = "🇫🇷teh🇫🇷"
        let all = try #require(AccessibilityField.window(around: (short as NSString).range(of: "teh"), in: short))
        #expect(all == NSRange(location: 0, length: (short as NSString).length))
        #expect(AccessibilityField.window(around: NSRange(location: 1, length: 1), in: "🇫🇷") == nil)
        // An emoji that would cross the 32-unit edge stays out.
        let edge = "👍" + String(repeating: "a", count: 31) + "teh"
        let edgeWindow = try #require(AccessibilityField.window(around: (edge as NSString).range(of: "teh"), in: edge))
        #expect(edgeWindow == NSRange(location: 2, length: 34))
    }

    private func expectFailure(_ expected: EditorError, _ editor: AccessibilityEditor,
                               _ target: EditorSnapshot, with text: String) async {
        do {
            _ = try await editor.replace(target, with: text)
            Issue.record("Unexpectedly accepted replacement, expected \(expected)")
        } catch { #expect((error as? EditorError) == expected) }
    }

    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
    @Test func theLogNamesWhyAWriteAroundAttachmentsWasTurnedAway() async throws {
        let host = FakeField("teh photo\u{FFFC} is here")
        let editor = host.makeEditor()
        await expectFailure(.rejected, editor, try editor.capture(), with: "The photo is here")
        let report = try String(contentsOf: editor.debugLog.file, encoding: .utf8)
        #expect(report.contains(WriteTrace.Step.keptChanged.rawValue))
        #expect(!report.contains("photo"))
    }

    @Test func verifiedReplacementLogsOnlyStructuralDetails() async throws {
        try await checkDiagnostic([.matched, .verified], error: nil)
    }

    @Test func unchangedReadBackIsReportedWithoutRetrying() async throws {
        try await checkDiagnostic([.unchanged, .oldValue], error: .unchangedAfterWrite) { $0.ignoreWrite = true }
    }

    @Test func unexpectedTextIsClassifiedWithoutSavingIt() async throws {
        try await checkDiagnostic([.different, .uncertain]) { host in
            host.afterWriteRead = { $0.text = "PrivateHostValue635" }
        }
    }

    @Test func unavailableReadBackIsDistinctFromAnUnchangedValue() async throws {
        try await checkDiagnostic([.unreadable, .uncertain]) { host in
            host.afterWriteRead = { _ in throw EditorError.unreadable }
        }
    }

    @Test func caretMismatchIsLoggedWithoutFailingVerifiedText() async throws {
        try await checkDiagnostic([.matched, .positionCaret, .confirmCaret, .caretMismatch, .verified], error: nil) { host in
            host.afterWriteRead = { $0.selection = NSRange(location: 0, length: 0) }
        }
    }

    @Test func leftoverSelectionReportsThatTheTextWasAlreadyVerified() async throws {
        try await checkDiagnostic([.matched, .positionCaret, .confirmCaret, .caretMismatch, .uncertain]) { host in
            host.afterWriteRead = { $0.selection = NSRange(location: 0, length: 1) }
        }
    }

    @Test func lostFocusCancelsBeforeAnyWrite() async throws {
        try await checkDiagnostic([.cancelled], error: .cancelled) { $0.element = AXUIElementCreateSystemWide() }
    }

    private func checkDiagnostic(
        _ outcome: [WriteTrace.Step], error: EditorError? = .unexpectedResult,
        configure: (FakeField) -> Void = { _ in }
    ) async throws {
        let source = "PrivatePrefix418 PrivateSelection623 PrivateSuffix812"
        let host = FakeField(source, selection: (source as NSString).range(of: "PrivateSelection623"))
        host.identifier = "private.host.identifier"
        let editor = host.makeEditor()
        let snapshot = try editor.capture()
        configure(host)
        if let error {
            await expectFailure(error, editor, snapshot, with: "PrivateReplacement734")
        } else {
            _ = try await editor.replace(snapshot, with: "PrivateReplacement734")
        }
        let cancelled = error == .cancelled
        #expect(host.writes == (cancelled ? 0 : 1))
        #expect(!editor.debugLog.fileError)
        let report = try String(contentsOf: editor.debugLog.file, encoding: .utf8)
        #expect(!report.lowercased().contains("private"))
        #expect(report.contains("rangeUTF16="))
        #expect(report.contains("inputUTF16="))
        #expect(report.contains("outputUTF16="))
        let start: [WriteTrace.Step] = cancelled ? [.selection, .preflight] : [.selection, .preflight, .write, .readBack]
        for step in start + outcome {
            #expect(report.contains(step.rawValue))
        }
    }
    #endif
}

@MainActor
private final class FakeField: AccessibilityAccess {
    var text: String
    var selection: NSRange
    var element = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
    var identifier = "example"
    var selectionMode: AccessibilitySelectionMode = .range
    var clipValue = false
    var ignoreSelection = false
    var ignoreWrite = false
    var writes = 0
    var payloads: [String] = []
    /// The text each paste replaced.
    var replaced: [String] = []
    var hidden: HiddenText?
    var rejectedWrite: Int?
    var selectionWrites = 0
    var readBacks = 0
    var afterSelectionRead: ((FakeField) -> Void)?
    var afterWriteRead: ((FakeField) throws -> Void)?
    /// Like Notes: recheck by length and the text around an edit.
    var checksLocally = false
    var wholeReads = 0
    var localReads = 0

    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
    private let scratch = FileManager.default.temporaryDirectory
        .appending(path: "Typeee-Diagnostic-\(UUID().uuidString)", directoryHint: .isDirectory)

    deinit { try? FileManager.default.removeItem(at: scratch) }
    #endif

    func makeEditor() -> AccessibilityEditor {
        let editor = AccessibilityEditor(access: self)
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        editor.debugLog = ReplacementLog(directory: scratch)
        #endif
        return editor
    }

    init(_ text: String, selection: NSRange = NSRange(location: 0, length: 0)) {
        self.text = text
        self.selection = selection
    }

    private func observe() throws {
        if writes > 0 {
            readBacks += 1
            try afterWriteRead?(self)
        } else if selectionWrites > 0 { afterSelectionRead?(self) }
    }

    func readAround(_ window: (Int) -> NSRange?, within duration: Duration) throws -> FieldReading {
        try observe()
        localReads += 1
        let count = text.utf16.count
        var seen = FieldReading.Seen.skipped
        if let span = window(count), span.location >= 0, NSMaxRange(span) <= count {
            seen = .part(span, (text as NSString).substring(with: span))
        }
        return FieldReading(pid: 1, bundleIdentifier: identifier, element: element, selectionMode: selectionMode,
                            selection: selection, count: count, seen: seen)
    }

    func read() throws -> AccessibilityField {
        try observe()
        wholeReads += 1
        var reported = text
        if clipValue {
            var bytes = text.utf8.prefix(10_000)
            while String(validating: bytes, as: UTF8.self) == nil { bytes = bytes.dropLast() }
            reported = String(decoding: bytes, as: UTF8.self)
        }
        let resolved = try AccessibilityText(reported) { range in
            guard NSMaxRange(range) <= text.utf16.count else { return nil }
            return (text as NSString).substring(with: range)
        }
        return AccessibilityField(pid: 1, bundleIdentifier: identifier, element: element,
                                  frame: nil, value: resolved.value, selection: selection,
                                  readLimit: resolved.readLimit, selectionMode: selectionMode, hidden: hidden,
                                  checksLocally: checksLocally)
    }

    func select(_ range: NSRange, in field: AccessibilityField) {
        selectionWrites += 1
        if !ignoreSelection { selection = range }
    }

    func replaceSelection(with replacement: String, in field: AccessibilityField) throws -> PasteboardLease? {
        writes += 1
        if writes == rejectedWrite { throw EditorError.rejected }
        guard !ignoreWrite else { return nil }
        payloads.append(replacement)
        let range = try #require(Range(selection, in: text))
        replaced.append(String(text[range]))
        text.replaceSubrange(range, with: replacement)
        selection = NSRange(location: selection.location + replacement.utf16.count, length: 0)
        return nil
    }
}
