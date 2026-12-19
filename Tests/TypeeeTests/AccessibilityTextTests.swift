import Foundation
import Testing
@testable import Typeee

struct AccessibilityTextTests {
    @Test(arguments: [0, 9_996, 10_001, 20_000])
    func unrelatedSizesNeverProbe(_ size: Int) throws {
        let value = String(repeating: "a", count: size)
        let result = try AccessibilityText(value) { _ in
            Issue.record("Unexpected AXStringForRange call")
            return nil
        }
        #expect(result.value == value && result.readLimit == nil)
    }

    @Test(arguments: [9_997, 9_998, 9_999, 10_000])
    func byteBoundaryCanPrecedeAFourByteScalar(_ bytes: Int) throws {
        let prefix = String(repeating: "x", count: bytes)
        let full = prefix + "🙂\ne\u{301}"
        var reads = 0
        var probes = 0
        let result = try AccessibilityText(prefix) { range in
            if range.length == 0 {
                probes += 1
                return range.location <= full.utf16.count ? "" : nil
            }
            reads += 1
            #expect(range == NSRange(location: 0, length: full.utf16.count))
            return full
        }
        #expect(result.value.utf8.elementsEqual(full.utf8))
        #expect(reads == 1 && probes <= 25)
    }

    @Test func ambiguousOrUnsupportedRangeReadsCannotReturnThePrefix() {
        let prefix = String(repeating: "x", count: 10_000)
        #expect(throws: EditorError.unreadable) { try AccessibilityText(prefix) { _ in nil } }
        #expect(throws: EditorError.unreadable) { try AccessibilityText(prefix) { _ in "" } }
        #expect(throws: EditorError.unreadable) { try AccessibilityText(prefix) { _ in "x" } }
        #expect(throws: EditorError.cancelled) {
            try AccessibilityText(prefix) { _ in throw EditorError.cancelled }
        }
        #expect(throws: EditorError.unreadable) {
            try AccessibilityText(prefix) { range in
                if range.length > 0 { return prefix }
                return range.location <= 12_000 ? "" : nil
            }
        }
    }

    @Test func changingPrefixOrGrowthDuringFullReadInvalidatesTheSnapshot() {
        let prefix = String(repeating: "x", count: 10_000)
        #expect(throws: EditorError.changed) {
            try AccessibilityText(prefix) { range in
                if range.length > 0 { return "y" + prefix.dropFirst() }
                return range.location <= 10_000 ? "" : nil
            }
        }
        var grew = false
        #expect(throws: EditorError.changed) {
            try AccessibilityText(prefix) { range in
                if range.length > 0 {
                    grew = true
                    return prefix
                }
                return range.location <= 10_000 || grew ? "" : nil
            }
        }
    }

    @Test func notesStoredTextIsReadByRangeWhenItsValueLeavesTextOut() throws {
        // Notes' value leaves out a collapsed section. Its ranges, selected text and character
        // count follow the stored text.
        let stored = "Title\nHidden line\nTeh visible line."
        let shown = "Title\nTeh visible line."
        let selection = NSRange(location: 18, length: 3)
        #expect(RangeText.disagreement(shown, range: selection, selected: "Teh") == .selectedText)
        #expect(RangeText.disagreement(stored, range: selection, selected: "Teh") == nil)
        let span = try #require(RangeText.changedSpan(stored: stored, shown: shown))
        #expect((stored as NSString).substring(with: span) == "Hidden line\n")
        #expect(!RangeText.includes(selection, span))
        #expect(RangeText.includes(NSRange(location: 0, length: 8), span))
        #expect(!RangeText.includes(NSRange(location: 3, length: 0), span))
    }

    @Test func rewrittenOrAddedTextIsFoundToo() throws {
        // Math Notes shows "2×3" for a stored "2*3".
        let math = try #require(RangeText.changedSpan(stored: "Sum 2*3=6", shown: "Sum 2×3=6"))
        #expect(math == NSRange(location: 5, length: 1))
        // Text the app only adds marks a point between two stored characters.
        let added = try #require(RangeText.changedSpan(stored: "ab", shown: "aXb"))
        #expect(added == NSRange(location: 1, length: 0))
        #expect(RangeText.includes(NSRange(location: 0, length: 2), added))
        #expect(!RangeText.includes(NSRange(location: 1, length: 1), added))
        #expect(RangeText.changedSpan(stored: "same", shown: "same") == nil)
    }

    @Test func rangesOutsideTheTextOrInsideACharacterDisagree() {
        #expect(RangeText.disagreement("abc", range: NSRange(location: 2, length: 2), selected: nil) == .outOfBounds)
        #expect(RangeText.disagreement("👋", range: NSRange(location: 1, length: 1), selected: nil) == .boundary)
        #expect(RangeText.disagreement("abc", range: NSRange(location: 3, length: 0), selected: "") == nil)
    }

    /// A field whose ranges count `stored` and whose value is `shown`, the way Notes reports a
    /// note. `shownRange` is how it shows one range. Counts reads by range.
    @MainActor
    private func resolve(stored: String, shown: String, count: Int?, range: NSRange, selected: String?,
                         shownRange: ((NSRange) -> String?)? = nil, reads: inout Int) throws -> RangeText.Contents {
        var calls = 0
        defer { reads = calls }
        return try RangeText.resolve(
            value: shown, count: count, range: range, selected: selected,
            complete: { try AccessibilityText($0) { _ in nil } },
            stored: { length in
                calls += 1
                return length == stored.utf16.count ? stored : nil
            },
            shown: shownRange ?? { _ in nil })
    }

    @MainActor
    @Test func anAppThatShowsItsTextAsStoredIsReadAsAlways() throws {
        var reads = 0
        let text = "Teh visible line."
        let result = try resolve(stored: text, shown: text, count: text.utf16.count,
                                 range: NSRange(location: 0, length: 3), selected: "Teh", reads: &reads)
        #expect(result.value == text && result.hidden == nil && result.readLimit == nil)
        #expect(reads == 0)
    }

    @MainActor
    @Test func aCollapsedSectionBeforeTheCaretIsFoundByTheCount() throws {
        // The caret lies inside the shown text, so the value alone looks fine. A fix of the whole
        // value would paste over the collapsed section.
        let stored = "Title\nHidden line\nTeh visible line."
        let shown = "Title\nTeh visible line."
        var reads = 0
        let caret = try resolve(stored: stored, shown: shown, count: stored.utf16.count,
                                range: NSRange(location: 20, length: 0), selected: "", reads: &reads)
        #expect(caret.value == stored && reads == 1)
        #expect(caret.hidden == HiddenText(span: NSRange(location: 6, length: 12), inSelection: false))

        // A selection after the section reads the stored text and stays clear of it.
        let after = try resolve(stored: stored, shown: shown, count: stored.utf16.count,
                                range: NSRange(location: 18, length: 3), selected: "Teh", reads: &reads)
        #expect(after.value == stored && after.hidden?.inSelection == false)

        // A selection across it includes it, and the app shows that range without it.
        let across = try resolve(stored: stored, shown: shown, count: stored.utf16.count,
                                 range: NSRange(location: 0, length: 21), selected: String(stored.prefix(21)),
                                 shownRange: { _ in "Title\nTeh" }, reads: &reads)
        #expect(across.hidden?.inSelection == true)
        // An app whose shown range is just the stored text proves nothing, so the selection still
        // counts as including the section.
        let unproven = try resolve(stored: stored, shown: shown, count: stored.utf16.count,
                                   range: NSRange(location: 0, length: 21), selected: String(stored.prefix(21)),
                                   shownRange: { (stored as NSString).substring(with: $0) }, reads: &reads)
        #expect(unproven.hidden?.inSelection == true)
    }

    @MainActor
    @Test func aLargerCountWithoutAStoredTextStillBlocksAWholeFieldFix() throws {
        // Notes counts a collapsed section it doesn't report. If its stored text can't be read,
        // the value is all there is, and a fix of the whole value could paste over the section.
        let shown = "Title\nTeh visible line."
        var reads = 0
        let caret = try resolve(stored: "unavailable", shown: shown, count: 40,
                                range: NSRange(location: 8, length: 0), selected: "", reads: &reads)
        #expect(caret.value == shown && caret.hidden == HiddenText(span: nil, inSelection: false))
        // A selection that still matches its selected text works on the value.
        let selection = try resolve(stored: "unavailable", shown: shown, count: 40,
                                    range: NSRange(location: 6, length: 3), selected: "Teh", reads: &reads)
        #expect(selection.hidden?.inSelection == false)
    }

    @MainActor
    @Test func aSelectionBetweenTwoCollapsedSectionsIsAskedAboutOnItsOwn() throws {
        let stored = "A\nhidden one\nteh middle\nhidden two\nZ"
        let shown = "A\nteh middle\nZ"
        let selection = NSRange(location: 13, length: 10)
        let middle = (stored as NSString).substring(with: selection)
        #expect(middle == "teh middle")
        var reads = 0
        // The changed span runs from the first section to the second, across the selection.
        let result = try resolve(stored: stored, shown: shown, count: stored.utf16.count, range: selection,
                                 selected: middle, shownRange: { _ in middle }, reads: &reads)
        #expect(result.hidden?.inSelection == false)
    }

    @MainActor
    @Test func mathTheAppRewritesIsFoundWhenSelected() throws {
        // Math Notes shows "2×3" for a stored "2*3". The counts match, the selected text doesn't.
        let stored = "Sum 2*3=6 teh"
        let shown = "Sum 2×3=6 teh"
        var reads = 0
        let math = try resolve(stored: stored, shown: shown, count: stored.utf16.count,
                               range: NSRange(location: 4, length: 3), selected: "2*3",
                               shownRange: { _ in "2×3" }, reads: &reads)
        #expect(math.value == stored && math.hidden?.inSelection == true)
        // A caret gives no sign, so the shown text is read as before. Known limit.
        let caret = try resolve(stored: stored, shown: shown, count: stored.utf16.count,
                                range: NSRange(location: 2, length: 0), selected: "", reads: &reads)
        #expect(caret.value == shown && caret.hidden == nil && reads == 0)
    }

    @MainActor
    @Test func aCountTheRangeReadDoesNotBearOutIsIgnored() throws {
        var reads = 0
        // An app that counts fewer units than its value, and reads that many by range, just counts
        // differently. Its value still decides.
        let value = "Hello there"
        let short = try RangeText.resolve(
            value: value, count: 5, range: NSRange(location: 0, length: 5), selected: "Hello",
            complete: { try AccessibilityText($0) { _ in nil } }, stored: { _ in "Hello" }, shown: { _ in nil })
        #expect(short.value == value && short.hidden == nil)
        // That count isn't asked again when the selected text disagrees, so the change is reported.
        var calls = 0
        #expect(throws: EditorError.changed) {
            try RangeText.resolve(
                value: value, count: 5, range: NSRange(location: 0, length: 5), selected: "Jello",
                complete: { try AccessibilityText($0) { _ in nil } },
                stored: { _ in calls += 1; return "Hello" }, shown: { _ in nil })
        }
        #expect(calls == 1)
        // An app that can't read by range keeps its value too.
        let unreadable = try resolve(stored: "other", shown: value, count: 40,
                                     range: NSRange(location: 6, length: 5), selected: "there", reads: &reads)
        #expect(unreadable.value == value && reads == 1)
    }

    @MainActor
    @Test func withoutACountADisagreeingValueFailsAsBefore() {
        var reads = 0
        #expect(throws: EditorError.changed) {
            try resolve(stored: "Teh", shown: "The", count: nil, range: NSRange(location: 0, length: 3),
                        selected: "Teh", reads: &reads)
        }
        #expect(throws: EditorError.unreadable) {
            try resolve(stored: "Teh", shown: "Te", count: nil, range: NSRange(location: 0, length: 3),
                        selected: nil, reads: &reads)
        }
        #expect(reads == 0)
    }

    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
    @MainActor
    @Test func theLogRecordsWhyAFieldWasReadByRangeWithoutItsText() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "Typeee-Range-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let log = ReplacementLog(directory: scratch)
        let stored = "A\nsecret one\nteh middle\nsecret two\nZ"
        let shown = "A\nteh middle\nZ"
        let selection = NSRange(location: 13, length: 10)
        let middle = (stored as NSString).substring(with: selection)
        _ = try await log.capture(.fix) {
            try RangeText.resolve(
                value: shown, count: stored.utf16.count, range: selection, selected: middle,
                complete: { try AccessibilityText($0) { _ in nil } }, stored: { _ in stored },
                shown: { $0 == selection ? middle : "A\nteh middle\nZ" })
        }
        // An app that counts more but can't be read by range.
        _ = try await log.capture(.fix) {
            try RangeText.resolve(
                value: shown, count: 40, range: NSRange(location: 2, length: 3), selected: "teh",
                complete: { try AccessibilityText($0) { _ in nil } }, stored: { _ in nil }, shown: { _ in nil })
        }
        let report = try String(contentsOf: log.file, encoding: .utf8)
        for detail in ["why=countDisagrees", "valueUTF16=14", "countUTF16=36", "shownRange=proven",
                       "selected=false", "why=rangeUnreadable", "countUTF16=40"] {
            #expect(report.contains(detail), "missing \(detail)")
        }
        #expect(!report.contains("secret") && !report.contains("middle"))
    }
    #endif
}
