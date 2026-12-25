import Testing
import TypeeeCore

@Test func summaryGroupsAdjacentSubstitutions() {
    let summary = ChangeSummary(original: "Teh blue boook is mis sing.", corrected: "The blue book is missing!")
    #expect(summary.changes.map(\.before) == ["Teh", "boook", "mis sing"])
    #expect(summary.changes.map(\.after) == ["The", "book", "missing"])
    #expect(summary.more == 0)
}

@Test func summaryCapsCountAndDistinguishesCaseOnly() {
    #expect(ChangeSummary(original: "hi!", corrected: "Hi.").changes.isEmpty)
    let summary = ChangeSummary(original: "a 1 b 2 c 3 d 4", corrected: "e 1 f 2 g 3 h 4")
    #expect(summary.changes.count == 3)
    #expect(summary.more == 1)
}

