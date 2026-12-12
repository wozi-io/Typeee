import Foundation

enum ProviderReply {
    private typealias Object = [String: Any]

    static func parse(
        _ data: Data, status: Int, kind: ProviderKind, original: String, learning: Bool
    ) throws -> (text: String, terms: [String]) {
        guard (200..<300).contains(status) else { throw ProviderError.http(status) }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? Object else {
            throw ProviderError.unusableReply
        }
        if let error = body["error"], !(error is NSNull) {
            let code = (error as? Object)?["code"] as? Int
            throw ProviderError.http(code ?? status)
        }

        let content: String
        switch kind {
        case .foundationModels: throw ProviderError.unusableReply
        case .openAI:
            guard let choice = (body["choices"] as? [Object])?.first,
                  choice["error"] == nil || choice["error"] is NSNull,
                  validFinish(choice["finish_reason"]),
                  let message = choice["message"] as? Object,
                  message["refusal"] == nil || message["refusal"] is NSNull,
                  let text = message["content"] as? String else { throw ProviderError.unusableReply }
            content = text
        case .bedrock:
            guard validFinish(body["stopReason"]), let output = body["output"] as? Object,
                  let message = output["message"] as? Object,
                  let blocks = message["content"] as? [Object],
                  !blocks.contains(where: { $0["toolUse"] != nil }) else { throw ProviderError.unusableReply }
            content = blocks.compactMap { $0["text"] as? String }.joined()
        }

        return try validatedContent(content, original: original, learning: learning)
    }

    static func validatedContent(
        _ content: String, original: String, learning: Bool
    ) throws -> (text: String, terms: [String]) {
        // Parse metadata first. It must never appear in a replacement, a copy action or length checks.
        let (raw, terms) = try splitTerms(content, learning: learning)
        return (try checkedText(raw, original: original), terms)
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
            throw ProviderError.unsafeReply(suggestion)
        }
        if preserveLayout && !preservesEmojiAndBreaks(fixed, original: original) {
            throw ProviderError.unsafeReply(suggestion)
        }
        if protectedTokens(in: fixed) != protectedTokens(in: original) {
            throw ProviderError.unsafeReply(suggestion)
        }
        return fixed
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

    private static func validFinish(_ value: Any?) -> Bool {
        guard let reason = value as? String else { return value == nil || value is NSNull }
        return ![
            "length", "max_tokens", "max_output_tokens", "model_context_window_exceeded",
            "content_filtered", "content_filter", "guardrail_intervened", "error", "tool_use",
            "tool_calls", "function_call", "refusal", "safety", "malformed_model_output",
        ].contains(reason.lowercased())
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

    private static func protectedTokens(in text: String) -> [String] {
        let pattern = /(?i)(?:https?:\/\/|www\.)[^\s<>"']+|[\w.+%-]+@[\w.-]+\.\w+|@[\w-]+|[+-]?\d+(?:[.,:\/-]\d+)*/
        return text.matches(of: pattern).map { match in
            var value = String(match.output)
            // Sentence punctuation after a link is independent of the address.
            if value.contains("://") || value.lowercased().hasPrefix("www.") {
                while let last = value.last, ".,;:!?".contains(last) { value.removeLast() }
            }
            return value
        }
    }
}
