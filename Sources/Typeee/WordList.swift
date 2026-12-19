import Foundation
import TypeeeCore

func wordCount(_ count: Int) -> String {
    count == 1 ? "1 word" : "\(count.formatted()) words"
}

/// Shared validation for direct edits and the non-destructive paste preview.
struct WordList {
    enum Issue: String {
        case length = "2–32 letters"
        case characters = "Use letters only"
        case unsafe = "Check spelling"
        case saved = "Already saved"
        case duplicate = "Duplicate"

        var isDuplicate: Bool { self == .saved || self == .duplicate }
    }

    private(set) var words = [String]()
    private(set) var issues = [Int: Issue]()

    init(_ text: String, existing: Set<String> = []) {
        var seen = Set<String>()
        for (line, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let word = raw.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
            if word.isEmpty { continue }
            if !(2...32).contains(word.count) { issues[line] = .length }
            else if !word.allSatisfy(\.isLetter) { issues[line] = .characters }
            else if !Vocabulary.allowed(word) { issues[line] = .unsafe }
            else if existing.contains(word) { issues[line] = .saved }
            else if !seen.insert(word).inserted { issues[line] = .duplicate }
            else { words.append(word) }
        }
    }

    var firstError: String? {
        guard let line = issues.keys.min(), let issue = issues[line] else { return nil }
        return "Line \(line + 1) · \(issue.rawValue)"
    }

    static func matches(_ query: String, in text: String) -> [NSRange] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var matches = [NSRange]()
        let source = text as NSString
        var start = 0
        while start < source.length {
            var end = 0, contents = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: start, length: 0))
            let line = NSRange(location: start, length: contents - start)
            if source.range(of: needle, options: .caseInsensitive, range: line).location != NSNotFound {
                matches.append(line)
            }
            start = end
        }
        return matches
    }
}
