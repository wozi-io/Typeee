import Foundation

public struct Vocabulary: Sendable, Codable, Equatable {
    public struct Word: Sendable, Equatable {
        public let spelling: String
    }

    public struct Plan: Sendable {
        public let text: String
        public let hints: [String]
        public let marked: [String]
        public let isCorrectionOnly: Bool
        fileprivate let typed: [Token]
        fileprivate let dictionaryEnabled: Bool

        public func accepts(_ result: String) -> Bool { rejection(of: result) == nil }

        /// The check a result fails, or nil if it can replace the text.
        public func rejection(of result: String) -> UnsafeCheck? {
            if isCorrectionOnly { return result.utf8.elementsEqual(text.utf8) ? nil : .dictionary }
            // Footnotes and literal stars must survive, but a teaching marker must not reappear.
            guard Vocabulary.starFragments(in: result) == Vocabulary.starFragments(in: text) else { return .stars }
            if marked.isEmpty { return nil }
            let words = Vocabulary.tokens(result).map(\.spelling)
            let kept = Set(marked).allSatisfy { word in
                words.filter { $0 == word }.count >= typed.filter { $0.spelling == word }.count
            }
            return kept ? nil : .dictionary
        }
    }

    fileprivate struct Token: Sendable {
        let spelling: String
        let deliberate: Bool
    }

    private var spellings = Set<String>()
    public var words: [Word] { spellings.sorted().map(Word.init) }
    public init() {}
    public var count: Int { spellings.count }

    /// Explicitly edited entries must pass the same storage checks as learned spellings.
    public init?(spellings: [String]) {
        let unique = Set(spellings)
        guard unique.count == spellings.count, unique.allSatisfy(Self.allowed) else { return nil }
        self.spellings = unique
    }

    // Persist the spellings alone. Sorting prevents insertion order leaking through the file.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(spellings.sorted())
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let decoded = try container.decode(Set<String>.self)
        guard decoded.allSatisfy(Self.allowed) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid dictionary")
        }
        spellings = decoded
    }

    public static func allowed(_ word: String) -> Bool {
        guard (2...32).contains(word.count), word.allSatisfy(\.isLetter) else { return false }
        let capitals = word.filter(\.isUppercase).count
        let lower = word.lowercased()
        guard capitals <= 6, !["password", "passcode", "apikey", "secretkey", "accesstoken"].contains(lower) else {
            return false
        }
        // Err on the side of dropping opaque, mixed-case strings and long random identifiers.
        if word.count >= 12 && (capitals > 3 || Set(lower).count >= 13) { return false }
        return true
    }

    private static func starFragments(in text: String) -> [String] {
        guard text.contains("*") else { return [] }
        return text.matches(of: /[\p{L}\p{N}_]*\*+[\p{L}\p{N}_]*/).map { String($0.output) }
    }

    private static func sensitiveContext(_ prefix: Substring) -> Bool {
        prefix.suffix(50).range(
            of: #"(?i)(?:\b(?:password|passcode|secret|token|key|api[_ -]?key|credential|bearer)"#
                + #"|密码|密碼|密钥|密鑰|パスワード|비밀번호|รหัสผ่าน)\s*(?:[:=：＝是は는]|is)?\s*$"#,
            options: .regularExpression
        ) != nil
    }

    // Text in these scripts can touch a name without a space, as in Typeee*を.
    private static let unspaced = #"\p{Han}\p{Hangul}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}\u3000-\u30FF\uFF00-\uFFEF"#
    private static let runs = try? NSRegularExpression(pattern: "[\(unspaced)]+|[^\\s\(unspaced)]+")
    private static let trailingStar = try? NSRegularExpression(
        pattern: #"(?<![^\s"# + unspaced + #"])([\p{L}\p{M}&&[^"# + unspaced + #"]]{2,32})\*(?=[\s.,!?;:،؛؟।"#
            + unspaced + #"]|$)"#
    )

    /// A star after a word teaches it in any language, unless the star closes *some emphasis*
    /// or refers to a footnote below, such as *Terms apply.
    private static func teaches(_ word: Range<String.Index>, in text: String) -> Bool {
        func has(_ pattern: String, in part: Substring) -> Bool {
            part.range(of: pattern, options: .regularExpression) != nil
        }
        let rest = text[word.upperBound...].dropFirst()
        if has(#"(?:^|[^\p{L}\p{M}\p{N}*])\*[^\s*][^*\n]*\z"#, in: text[..<word.lowerBound]) { return false }
        if has(#"(?m)(?<!\S)\*[^\s*][^*\n]*$"#, in: rest) { return false }
        // Several lines starting with "* " are a list. A single one after the word is a footnote.
        let bullet = #"(?m)^[ \t]*\*[ \t]"#
        guard let first = rest.range(of: bullet, options: .regularExpression) else { return true }
        return has(bullet, in: rest[first.upperBound...]) || has(bullet, in: text[..<word.lowerBound])
    }

    // Reject whole email addresses, paths, identifiers, and anything containing digits.
    private static func tokens(_ text: String) -> [Token] {
        let edges = CharacterSet(charactersIn: ".,!?;:()[]{}'’“”\"،؛؟।")
        var sentenceStart = true
        let matches = runs?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        return matches.compactMap { Range($0.range, in: text).map { text[$0] } }.compactMap { chunk in
            let word = String(chunk).trimmingCharacters(in: edges)
            let newLine = chunk.startIndex != text.startIndex && text[text.index(before: chunk.startIndex)].isNewline
            defer {
                let tail = String(chunk.reversed().drop(while: { "\"’”')]}」』）】》".contains($0) }).prefix(1))
                sentenceStart = tail.isEmpty || ".!?。！？؟।".contains(tail)
            }
            guard allowed(word), !sensitiveContext(text[..<chunk.startIndex]) else { return nil }
            let deliberate = !sentenceStart && !newLine && word.contains(where: \.isUppercase)
            return Token(spelling: word, deliberate: deliberate)
        }
    }

    /// A prefix correction only touches the best matching word. A tie or a missing match is a no-op.
    private func correction(_ input: String, dictionaryEnabled: Bool) -> Plan? {
        guard let suffix = input.range(of: #"(?:^|\s+)\*\p{L}{2,32}\s*\z"#, options: .regularExpression) else {
            return nil
        }
        let unchanged = Plan(text: input, hints: [], marked: [], isCorrectionOnly: true,
                             typed: [], dictionaryEnabled: dictionaryEnabled)
        let marker = input[suffix].drop(while: { $0 != "*" }).dropFirst()
        let corrected = String(marker.prefix(while: \.isLetter))
        let prefix = String(input[..<suffix.lowerBound])
        guard Self.allowed(corrected), !prefix.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"(?<!\S)\p{L}{2,32}(?=[\s.,!?;:]|$)"#) else {
            return unchanged
        }
        let threshold = max(1, (corrected.count + 1) / 3)
        let possibilities: [(Range<String.Index>, Int)] = regex.matches(
            in: prefix, range: NSRange(prefix.startIndex..., in: prefix)
        ).compactMap { match in
            guard let range = Range(match.range, in: prefix),
                  !Self.sensitiveContext(prefix[..<range.lowerBound]) else { return nil }
            let old = String(prefix[range])
            guard abs(old.count - corrected.count) <= threshold else { return nil }
            let distance = Self.distance(old, corrected)
            return distance <= threshold ? (range, distance) : nil
        }.sorted { $0.1 < $1.1 }
        guard let best = possibilities.first, possibilities.dropFirst().first?.1 != best.1 else { return unchanged }
        let text = prefix.replacingCharacters(in: best.0, with: corrected) + marker.dropFirst(corrected.count)
        return Plan(text: text, hints: [], marked: [corrected], isCorrectionOnly: true,
                    typed: Self.tokens(text), dictionaryEnabled: dictionaryEnabled)
    }

    public func prepare(_ input: String, isEnglish: (String) -> Bool, dictionaryEnabled: Bool = true) -> Plan {
        var text = input
        var marked: [String] = []
        // Avoid treating globs, pointer syntax and Markdown code spans as spelling markers.
        let code = input.contains("\u{60}") || input.range(
            of: #"(?m)^\s*(?:[$>]\s|kubectl\s|git\s|sudo\s)|[{}=]|::|->"#, options: .regularExpression
        ) != nil
        if !code, input.contains("*"), let correction = correction(input, dictionaryEnabled: dictionaryEnabled) {
            return correction
        }
        if !code, input.contains("*"), let regex = Self.trailingStar {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let word = String(text[range])
                if Self.allowed(word), !Self.sensitiveContext(text[..<range.lowerBound]), Self.teaches(range, in: text) {
                    marked.append(word)
                    text.remove(at: range.upperBound)
                }
            }
            marked.reverse()
        }
        let typed = Self.tokens(text)
        var hints: [String] = []
        if dictionaryEnabled {
            for word in marked where hints.count < 20 && !hints.contains(word) { hints.append(word) }
            let bySpelling = Dictionary(grouping: spellings, by: { $0.lowercased() })
            var nearMatches: NearMatchIndex?
            for token in Set(typed.map(\.spelling)).sorted() {
                if hints.count >= 20 || spellings.isEmpty { break }
                let lower = token.lowercased()
                guard !marked.contains(where: { $0.lowercased() == lower }) else { continue }
                let candidate: String?
                if spellings.contains(token) {
                    candidate = token
                } else if let same = bySpelling[lower] {
                    candidate = same.count == 1 ? same[0] : nil
                } else if token.count >= 4, !isEnglish(lower) {
                    if nearMatches == nil { nearMatches = NearMatchIndex(bySpelling.keys) }
                    guard let key = nearMatches?.uniqueMatch(for: lower), let matches = bySpelling[key] else { continue }
                    candidate = matches.count == 1 ? matches[0] : nil
                } else { continue }
                if let candidate, !hints.contains(candidate) { hints.append(candidate) }
            }
        }
        return Plan(text: text, hints: hints, marked: marked, isCorrectionOnly: false,
                    typed: typed, dictionaryEnabled: dictionaryEnabled)
    }

    @discardableResult
    public mutating func learn(
        _ plan: Plan, terms: [String], result: String, isEnglish: (String) -> Bool, automaticLearning: Bool = false
    ) -> [String] {
        guard plan.dictionaryEnabled, plan.accepts(result) else { return [] }
        var learned: [String] = []
        let final = Set(Self.tokens(result).map(\.spelling))
        let recognized = automaticLearning ? Set(terms) : []
        let inferred = plan.typed.filter { $0.deliberate && recognized.contains($0.spelling) }.map(\.spelling)
        // A trailing star teaches any word. *their only corrects an ordinary one.
        let starred = plan.isCorrectionOnly ? [] : Set(plan.marked)
        for spelling in plan.marked + inferred {
            guard !spellings.contains(spelling), Self.allowed(spelling), final.contains(spelling),
                  starred.contains(spelling) || !isEnglish(spelling.lowercased()) else { continue }
            spellings.insert(spelling)
            learned.append(spelling)
        }
        return learned
    }

    public mutating func edit(_ word: String, to replacement: String?) {
        guard spellings.contains(word) else { return }
        if let replacement {
            guard Self.allowed(replacement), !spellings.contains(replacement) else { return }
            spellings.insert(replacement)
        }
        spellings.remove(word)
    }

    public mutating func clear() { spellings.removeAll() }

    public mutating func add(_ other: Vocabulary) { spellings.formUnion(other.spellings) }

    // A single edit to a token of at least four letters leaves either its
    // first two or its last two letters intact. Only compare those buckets.
    private struct NearMatchIndex {
        let starts: [Substring: [String]]
        let ends: [Substring: [String]]

        init(_ keys: some Collection<String>) {
            starts = Dictionary(grouping: keys, by: { $0.prefix(2) })
            ends = Dictionary(grouping: keys, by: { $0.suffix(2) })
        }

        func uniqueMatch(for word: String) -> String? {
            var match: String?
            for bucket in [starts[word.prefix(2)], ends[word.suffix(2)]] {
                for key in bucket ?? [] where key != match && oneEditApart(key, word) {
                    guard match == nil else { return nil }
                    match = key
                }
            }
            return match
        }
    }

    private static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let difference = a.count - b.count
        guard abs(difference) <= 1 else { return false }
        var left = a[...], right = b[...]
        while let first = left.first, first == right.first {
            left = left.dropFirst()
            right = right.dropFirst()
        }
        if difference >= 0 { left = left.dropFirst() }
        if difference <= 0 { right = right.dropFirst() }
        return left == right
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let left = Array(a.lowercased()), right = Array(b.lowercased())
        var row = Array(0...right.count)
        for (i, first) in left.enumerated() {
            var next = [i + 1]
            for (j, second) in right.enumerated() {
                next.append(min(row[j] + (first == second ? 0 : 1), row[j + 1] + 1, next[j] + 1))
            }
            row = next
        }
        return row.last ?? 0
    }
}

