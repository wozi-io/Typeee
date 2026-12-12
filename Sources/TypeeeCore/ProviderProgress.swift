import Foundation

/// A stream contains a growing prefix, not a replacement for the whole field.
/// Join it to the untouched suffix only where the two texts agree.
public enum ProviderProgress {
    public static func intermediate(original: String, snapshot: String) -> String? {
        guard !snapshot.isEmpty, snapshot.utf8.count <= 32_768, snapshot.count <= 8_000,
              !snapshot.contains("<"), !snapshot.contains(">"), !snapshot.contains("```"),
              !snapshot.contains("\u{fffd}"), !original.hasPrefix(snapshot) else { return nil }

        // A matching fragment inside the next word is enough to anchor a
        // completed correction. Ambiguous or incomplete edits wait for more text.
        let prefix = original.prefix(while: \.isWhitespace) + snapshot.drop(while: \.isWhitespace)
        let draft = Array(prefix)
        let source = Array(original)
        let end = draft.count
        let slack = min(80, max(6, end / 5))
        let lower = max(1, end - slack)
        let upper = min(source.count, end + slack)
        guard lower <= upper else { return nil }
        var best = 0
        var join: Int?
        for i in lower...upper {
            var length = 0
            while length < min(32, i, end), source[i - 1 - length] == draft[end - 1 - length] {
                length += 1
            }
            guard length >= 2 else { continue }
            let start = end - length
            let sourceStart = i - length
            // A shared piece inside an unrelated word isn't an anchor.
            // For example, “street” must never be joined to “meeting” at “eet”.
            if length < 32, !isUnspaced(draft[start]) {
                let startsWord = (start == 0 || isBoundary(draft[start - 1]))
                    && (sourceStart == 0 || isBoundary(source[sourceStart - 1]))
                let spansBoundary = draft[start..<(end - 1)].contains(where: isBoundary)
                guard startsWord || spansBoundary else { continue }
            }
            if length > best { best = length; join = i }
            else if length == best { join = nil }
        }
        if let join, best >= 2,
           draft.suffix(best).filter({ !$0.isWhitespace && !$0.isPunctuation }).count >= 2 {
            let candidate = String(prefix) + String(source.dropFirst(join))
            return safe(candidate, original: original)
        }
        return nil
    }

    /// Some endpoints provide a single buffered response. Reveal separated
    /// corrections in order without deleting the rest of the paragraph.
    public static func firstChange(original: String, final: String) -> String? {
        guard final.count <= 8_000 else { return nil }
        let old = original.split(whereSeparator: \.isWhitespace)
        let new = final.split(whereSeparator: \.isWhitespace)
        guard old.count == new.count, old.count > 1 else { return nil }
        let different = old.indices.filter { !old[$0].utf8.elementsEqual(new[$0].utf8) }
        guard different.count >= 2 else { return nil }
        let cut = different[different.count / 2]
        let candidate = String(final[..<new[cut].startIndex]) + original[old[cut].startIndex...]
        return safe(String(candidate), original: original)
    }

    private static func isBoundary(_ c: Character) -> Bool { c.isWhitespace || c.isPunctuation }

    private static func isUnspaced(_ c: Character) -> Bool {
        guard let scalar = c.unicodeScalars.first else { return false }
        return switch scalar.value {
        case 0x0E00...0x0EFF, 0x3040...0x30FF, 0x3400...0x9FFF, 0xAC00...0xD7AF, 0x20000...0x323AF: true
        default: false
        }
    }

    private static func fixedCharacter(_ c: Character) -> Bool {
        if c.isNewline { return true }
        guard let scalar = c.unicodeScalars.first else { return false }
        return scalar.properties.isEmoji && (!scalar.isASCII || c.unicodeScalars.count > 1)
    }

    private static func safe(_ candidate: String, original: String) -> String? {
        guard !candidate.utf8.elementsEqual(original.utf8),
              candidate.filter(fixedCharacter) == original.filter(fixedCharacter),
              let checked = try? ProviderReply.checkedText(candidate, original: original),
              checked.utf8.elementsEqual(candidate.utf8) else { return nil }
        return candidate
    }
}

