import Foundation

enum ProviderReply {
    private typealias Object = [String: Any]

    static func parse(
        _ data: Data, status: Int, kind: ProviderKind, original: String, tag: String, learning: Bool
    ) throws -> (text: String, terms: [String]) {
        try validatedContent(text(in: data, status: status, kind: kind), original: original, tag: tag,
                             learning: learning)
    }

    /// Read one complete JSON reply. The setup test and live fixes must agree on what is
    /// usable, so a server that answers a streaming request with JSON also comes through here.
    static func text(in data: Data, status: Int, kind: ProviderKind) throws -> String {
        guard (200..<300).contains(status) else { throw ProviderError.http(status) }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? Object else {
            throw ProviderError.unusableReply
        }
        if let error = body["error"], !(error is NSNull) {
            let code = (error as? Object)?["code"] as? Int
            throw ProviderError.http(code ?? status)
        }

        switch kind {
        case .foundationModels, .codex, .claudeCode: throw ProviderError.unusableReply
        case .openAI:
            // A complete JSON document can omit its finish reason. A stream can't.
            guard let choice = (body["choices"] as? [Object])?.first, isTextOnly(choice),
                  isAbsent(choice["finish_reason"]) || finished(choice["finish_reason"]),
                  let message = choice["message"] as? Object, isTextOnly(message), isAssistant(message),
                  let text = message["content"] as? String else { throw ProviderError.unusableReply }
            return text
        case .bedrock:
            guard finished(body["stopReason"]), let output = body["output"] as? Object,
                  let message = output["message"] as? Object, isAssistant(message),
                  let blocks = message["content"] as? [Object],
                  !blocks.contains(where: { $0["toolUse"] != nil }) else { throw ProviderError.unusableReply }
            return blocks.compactMap { $0["text"] as? String }.joined()
        }
    }

    /// Servers name a normal finish differently. Any other reason can mean a partial reply.
    static func finished(_ reason: Any?) -> Bool {
        guard let reason = reason as? String else { return false }
        return ["stop", "eos_token", "end_turn", "stop_sequence"].contains(reason.lowercased())
    }

    static func isAbsent(_ value: Any?) -> Bool { value == nil || value is NSNull }

    static func isAssistant(_ message: [String: Any]) -> Bool {
        message["role"] == nil || message["role"] as? String == "assistant"
    }

    /// Some servers include an empty list of tool calls with ordinary text.
    static func isTextOnly(_ object: [String: Any]) -> Bool {
        (object["tool_calls"] as? [Any])?.isEmpty ?? isAbsent(object["tool_calls"])
            && ["error", "refusal", "function_call"].allSatisfy { isAbsent(object[$0]) }
    }

    static func validatedContent(
        _ content: String, original: String, tag: String, learning: Bool
    ) throws -> (text: String, terms: [String]) {
        // Parse metadata first. It must never appear in a replacement, a copy action or length checks.
        let (raw, terms) = try splitTerms(content, learning: learning)
        return (try checkedText(withoutDelimiters(raw, tag: tag), original: original), terms)
    }

    /// A model can echo the delimiters despite the prompt. Remove only the pair this request supplied.
    /// The original never contains that tag, so any other trace of it makes the reply unusable.
    static func withoutDelimiters(_ reply: String, tag: String) throws -> String {
        let start = "<\(tag)>", end = "</\(tag)>"
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(start), text.hasSuffix(end) {
            text = String(text.dropFirst(start.count).dropLast(end.count))
        }
        guard !text.contains(start), !text.contains(end) else { throw ProviderError.unusableReply }
        return text
    }

    static func checkedText(_ raw: String, original: String, preserveLayout: Bool = false) throws -> String {
        guard raw.range(of: #"(?i)</?names\b"#, options: .regularExpression) == nil else {
            throw ProviderError.unusableReply
        }
        // Keep the provider's suggestion intact for Copy Fix if any check fails.
        let suggestion = try cleaned(raw, original: original)
        let fixed = preserveLayout ? restoringCollapsedBreaks(in: suggestion, from: original) : suggestion
        let count = original.count
        if count >= 20 && (fixed.count * 2 < count || fixed.count > count * 2) {
            throw ProviderError.unsafeReply(suggestion, .length)
        }
        if preserveLayout && !preservesEmojiAndBreaks(fixed, original: original) {
            throw ProviderError.unsafeReply(suggestion, .layout)
        }
        if fixed.unicodeScalars.filter({ $0 == "\u{FFFC}" }).count
            != original.unicodeScalars.filter({ $0 == "\u{FFFC}" }).count {
            throw ProviderError.unsafeReply(suggestion, .attachments)
        }
        if !keepsProtectedTokens(fixed, original: original) {
            throw ProviderError.unsafeReply(suggestion, .tokens)
        }
        return fixed
    }

    private static let numberWords = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
        "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty",
    ]

    /// A number word joined to another number part, as in "twenty-two", "two hundred", "two-thirds"
    /// or "two point five", belongs to a larger number and never stands for a digit on its own.
    private static let largerNumber: String = {
        let scale = "(?:hundred|thousand|million|billion|trillion|dozen)s?"
        let part = "(?:" + (numberWords + [
            "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "point", scale, "half", "halves",
            "quarters?", "thirds", "fourths", "fifths", "sixths", "sevenths", "eighths", "ninths", "tenths",
        ]).joined(separator: "|") + #")\b"#
        // "Two hundred and two" and "two and a half" join through "and". "Two and three" doesn't.
        return #"(?i)\b(?:"# + scale + #"\s+and\s+|"# + part + #"[\s-]+(?:and\s+an?\s+)?)+"# + part
    }()

    /// Links, addresses, @mentions, numbers and attachments must come back unchanged and in the same order.
    /// The prompt keeps a number's value, not its form, so a digit from 0 to 20 may come back
    /// spelled out, as in "created 2 ticket" → "Created two tickets."
    private static func keepsProtectedTokens(_ fixed: String, original: String) -> Bool {
        enum Mark { case exact(String), word(Int) }
        let expected = protectedTokens(in: original).map(\.value)
        let tokens = protectedTokens(in: fixed)
        let pattern = /(?i)\b(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty)\b/
        // A word inside a link, an address or a larger number is part of it, never a spelled-out digit.
        let larger = try! Regex(largerNumber)
        let taken = tokens.map(\.range) + fixed.matches(of: larger).map(\.range)
        let words = fixed.matches(of: pattern).compactMap { match -> (Range<String.Index>, Mark)? in
            guard !taken.contains(where: { $0.overlaps(match.range) }),
                  let value = numberWords.firstIndex(of: match.output.lowercased()) else { return nil }
            return (match.range, .word(value))
        }
        let marks = (tokens.map { ($0.range, Mark.exact($0.value)) } + words)
            .sorted { $0.0.lowerBound < $1.0.lowerBound }.map(\.1)

        // Each state counts the original tokens matched so far. A number word can also be an
        // ordinary word, like "oen" fixed to "one", so it may match nothing.
        var states: Set<Int> = [0]
        for mark in marks {
            var next = Set<Int>()
            for count in states {
                let wanted = count < expected.count ? expected[count] : nil
                switch mark {
                case .exact(let value):
                    if wanted == value { next.insert(count + 1) }
                case .word(let value):
                    next.insert(count)
                    if let wanted, spelledValue(wanted) == value { next.insert(count + 1) }
                }
            }
            guard !next.isEmpty else { return false }
            states = next
        }
        return states.contains(expected.count)
    }

    /// The value of a plain digit token that has a number word. "02", "+2" and "2.5" have none.
    private static func spelledValue(_ token: String) -> Int? {
        guard token.allSatisfy({ $0.isASCII && $0.isNumber }), token == "0" || !token.hasPrefix("0"),
              let value = Int(token), value < numberWords.count else { return nil }
        return value
    }

    static func preservesEmojiAndBreaks(_ text: String, original: String) -> Bool {
        func isEmojiOrLineBreak(_ character: Character) -> Bool {
            if character.isNewline { return true }
            let scalars = character.unicodeScalars
            guard let first = scalars.first, first.properties.isEmoji else { return false }
            // Digits, # and * are emoji bases, but only qualify here in a sequence.
            return !first.isASCII || scalars.count > 1
        }
        return text.filter(isEmojiOrLineBreak) == original.filter(isEmojiOrLineBreak)
    }

    // The on-device model can turn a paragraph break into a space or a single newline.
    // Locate each gap by the words around it. If one was corrected, require the other
    // three words in the surrounding four-word window to agree.
    private static func restoringCollapsedBreaks(in reply: String, from original: String) -> String {
        guard reply.count(where: \.isNewline) < original.count(where: \.isNewline) else { return reply }

        enum Anchor: Hashable {
            case adjacent(String, String)
            case editedLeft(String, String, String)
            case editedRight(String, String, String)
        }
        struct Gap {
            let space: Substring
            let anchors: [Anchor]
        }
        func gaps(in text: String) -> [Gap] {
            let words = text.split(whereSeparator: \.isWhitespace)
            let punctuation = CharacterSet(charactersIn: ".,;:!?")
            let keys = words.map { word in
                let key = word.trimmingCharacters(in: punctuation)
                return key.isEmpty ? String(word) : key.lowercased()
            }
            return words.indices.dropFirst().map { i in
                var anchors: [Anchor] = [.adjacent(keys[i - 1], keys[i])]
                if i >= 2 && i + 1 < keys.count {
                    anchors.append(.editedLeft(keys[i - 2], keys[i], keys[i + 1]))
                    anchors.append(.editedRight(keys[i - 2], keys[i - 1], keys[i + 1]))
                }
                return Gap(space: text[words[i - 1].endIndex..<words[i].startIndex], anchors: anchors)
            }
        }
        func index(_ gaps: [Gap]) -> [Anchor: [Substring]] {
            var locations: [Anchor: [Substring]] = [:]
            for gap in gaps {
                for anchor in gap.anchors { locations[anchor, default: []].append(gap.space) }
            }
            return locations
        }

        let source = gaps(in: original)
        let before = index(source)
        let after = index(gaps(in: reply))
        var result = ""
        var cursor = reply.startIndex
        for boundary in source where boundary.space.contains(where: \.isNewline) {
            var match: Substring?
            for anchor in boundary.anchors {
                guard let matches = after[anchor] else { continue }
                guard before[anchor]?.count == 1, matches.count == 1,
                      match == nil || match?.startIndex == matches[0].startIndex else { return reply }
                match = matches[0]
            }
            guard let gap = match, gap.startIndex >= cursor,
                  boundary.space.filter(\.isNewline).hasPrefix(gap.filter(\.isNewline)) else { return reply }
            result += reply[cursor..<gap.startIndex]
            result += boundary.space
            cursor = gap.endIndex
        }
        result += reply[cursor...]
        return result
    }

    private static func splitTerms(_ content: String, learning: Bool) throws -> (String, [String]) {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        var terms: [String] = []
        if learning {
            guard let newline = text.lastIndex(where: \.isNewline) else { throw ProviderError.unusableReply }
            let line = text[text.index(after: newline)...]
            guard line.hasPrefix("<names>"), line.hasSuffix("</names>") else { throw ProviderError.unusableReply }
            text = String(text[..<newline])
            let list = line.dropFirst("<names>".count).dropLast("</names>".count)
            if !list.isEmpty {
                terms = list.split(separator: ",", omittingEmptySubsequences: false).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard terms.allSatisfy({ !$0.isEmpty && !$0.contains("<") && !$0.contains(">") }) else {
                    throw ProviderError.unusableReply
                }
            }
        }
        return (text, terms)
    }

    private static func cleaned(_ reply: String, original: String) throws -> String {
        let source = original.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let fence = String(repeating: "\u{60}", count: 3)
        for (left, right) in [(fence, fence), ("\"", "\""), ("“", "”"), ("'", "'"), ("‘", "’")] {
            guard result.count >= left.count + right.count,
                  result.hasPrefix(left), result.hasSuffix(right),
                  !(source.hasPrefix(left) && source.hasSuffix(right)) else { continue }
            var inner = result.dropFirst(left.count).dropLast(right.count)
            if left == fence, let newline = inner.firstIndex(where: \.isNewline),
               inner[..<newline].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) {
                inner = inner[inner.index(after: newline)...]
            }
            result = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        guard !result.isEmpty else { throw ProviderError.unusableReply }
        let leading = original.prefix(while: \.isWhitespace)
        let trailing = original.reversed().prefix(while: \.isWhitespace).reversed()
        return String(leading) + result + String(trailing)
    }

    private static func protectedTokens(in text: String) -> [(range: Range<String.Index>, value: String)] {
        // U+FFFC stands for an attachment, such as an image or a tag, which a paste can't restore.
        let pattern = /(?i)(?:https?:\/\/|www\.)[^\s<>"'\u{FFFC}]+|[\w.+%-]+@[\w.-]+\.\w+|@[\w-]+|[+-]?\d+(?:[.,:\/-]\d+)*|\u{FFFC}/
        return text.matches(of: pattern).map { match in
            var value = String(match.output)
            // Sentence punctuation after a link is independent of the address.
            if value.contains("://") || value.lowercased().hasPrefix("www.") {
                while let last = value.last, ".,;:!?".contains(last) { value.removeLast() }
            }
            return (match.range, value)
        }
    }
}
