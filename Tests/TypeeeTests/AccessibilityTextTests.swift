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
}
