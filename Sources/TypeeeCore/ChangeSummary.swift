import Foundation

public struct ChangeSummary: Sendable, Equatable {
    public struct Change: Sendable, Equatable {
        public let before: String
        public let after: String
    }

    public let changes: [Change]
    public let more: Int

    public init(original: String, corrected: String) {
        let old = Self.words(original)
        let new = Self.words(corrected)
        let delta = new.difference(from: old) { $0.lowercased() == $1.lowercased() }
        let removed = Set(delta.removals.map(\.offset))
        let added = Set(delta.insertions.map(\.offset))
        var left = 0, right = 0, count = 0
        var list: [Change] = []
        while left < old.count || right < new.count {
            if removed.contains(left) || added.contains(right) {
                let a = left, b = right
                while removed.contains(left) { left += 1 }
                while added.contains(right) { right += 1 }
                count += 1
                if list.count < 3 {
                    list.append(Change(
                        before: Self.label(old[a..<left]),
                        after: Self.label(new[b..<right])
                    ))
                }
            } else {
                left += 1
                right += 1
            }
        }
        changes = list
        more = count - list.count
    }

    private static func words(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber && !$0.isSymbol }.map(String.init)
    }

    private static func label(_ words: ArraySlice<String>) -> String {
        let phrase = words.joined(separator: " ")
        if phrase.isEmpty { return "∅" }
        return phrase.count > 24 ? String(phrase.prefix(23)) + "…" : phrase
    }
}

private extension CollectionDifference.Change {
    var offset: Int {
        switch self {
        case .insert(let offset, _, _), .remove(let offset, _, _): offset
        }
    }
}

