import Foundation

enum ProviderReply {
    private typealias Object = [String: Any]

    static func parse(
        _ data: Data, status: Int, kind: ProviderKind, original: String, tag: String, learning: Bool,
        preserveLayout: Bool = false, namesOptional: Bool = false
    ) throws -> (text: String, terms: [String]) {
        try validatedContent(text(in: data, status: status, kind: kind), original: original, tag: tag,
                             learning: learning, preserveLayout: preserveLayout, namesOptional: namesOptional)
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
        case .openAI, .local:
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

    /// `preserveLayout` restores line breaks a small model collapsed, where the words around them
    /// identify the spot, and rejects a reply that still changes emoji or line breaks.
    /// `namesOptional` treats a reply with no names line at all as naming nothing. Small local models
    /// often leave it out, and the fix itself is still good. A malformed names line is still rejected.
    static func validatedContent(
        _ content: String, original: String, tag: String, learning: Bool, preserveLayout: Bool = false,
        namesOptional: Bool = false
    ) throws -> (text: String, terms: [String]) {
        // Parse metadata first. It must never appear in a replacement, a copy action or length checks.
        let omitted = namesOptional && learning && !content.contains("<names")
        let (raw, terms) = try splitTerms(content, learning: learning && !omitted)
        return (try checkedText(withoutDelimiters(raw, tag: tag), original: original, preserveLayout: preserveLayout), terms)
    }

    /// Strip an empty leading thought block (e.g., `<think></think>` or Gemma 4's
    /// `<|channel>thought\n<channel|>`) that some local models emit even with thinking off.
    static func strippingEmptyThoughtPrefix(_ text: String) -> String {
        let pattern = /^\s*(?:<think>\s*<\/think>|<\|channel>thought\s*<channel\|>)\s*/
        guard let match = text.firstMatch(of: pattern) else { return text }
        return String(text[match.range.upperBound...])
    }

    /// True while a stream's buffered prefix could still be an incomplete empty thought block.
    static func isPotentialEmptyThoughtPrefix(_ text: String) -> Bool {
        let trimmed = text.drop(while: \.isWhitespace)
        guard !trimmed.isEmpty, trimmed.first == "<" else { return false }
        let prefixes = ["<think>", "<|channel>thought"]
        if prefixes.contains(where: { $0.hasPrefix(trimmed) }) { return true }
        for (open, close) in [("<think>", "</think>"), ("<|channel>thought", "<channel|>")] {
            guard trimmed.hasPrefix(open) else { continue }
            let rest = trimmed.dropFirst(open.count).drop(while: \.isWhitespace)
            if rest.isEmpty || close.hasPrefix(rest) { return true }
        }
        return false
    }

    /// A model can echo the delimiters despite the prompt. Remove only the pair this request supplied.
    /// The original never contains that tag, so any other trace of it makes the reply unusable.
    static func withoutDelimiters(_ reply: String, tag: String) throws -> String {
        let start = "<\(tag)>", end = "</\(tag)>"
        var text = strippingEmptyThoughtPrefix(reply).trimmingCharacters(in: .whitespacesAndNewlines)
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
        let tooShort = fixed.count * 2 < count
            && !(fixed.count >= 12 && fixed.count * 3 >= count && allowsRetypeShortening(fixed, original: original))
        if count >= 20 && (tooShort || fixed.count > count * 2) {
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
        if codeSpans(in: fixed) != codeSpans(in: original) {
            throw ProviderError.unsafeReply(suggestion, .code)
        }
        if !keepsScripts(fixed, original: original) {
            throw ProviderError.unsafeReply(suggestion, .script)
        }
        if !keepsWords(fixed, original: original) {
            throw ProviderError.unsafeReply(suggestion, .words)
        }
        if !keepsNamesAndCapitals(fixed, original: original) {
            throw ProviderError.unsafeReply(suggestion, .names)
        }
        return fixed
    }

    private struct Token {
        let text: String
        /// Not the first word of the text, a line or a sentence.
        let midSentence: Bool

        var folded: String { text.lowercased() }
        var isCapitals: Bool { text.count >= 2 && text.allSatisfy { !$0.isLetter || $0.isUppercase } && text.contains(where: \.isLetter) }
        /// A name as typed: a capital mid-sentence, or a capital after the first letter, as in SwiftUI.
        var isName: Bool {
            // "I" and "A" are words, not names.
            guard text.count >= 2, let first = text.first, !isCapitals else { return false }
            return (first.isUppercase && midSentence) || text.dropFirst().contains(where: \.isUppercase)
        }
    }

    private static func tokens(_ value: String) -> [Token] {
        var result: [Token] = []
        var current = ""
        var sentenceStart = true
        func flush() {
            guard !current.isEmpty else { return }
            if !current.unicodeScalars.contains(where: { Script($0) != nil }) {
                result.append(Token(text: current, midSentence: !sentenceStart))
            }
            current = ""
            sentenceStart = false
        }
        for character in value {
            if character.isLetter || character.isNumber { current.append(character); continue }
            if character == "'" || character == "’" { continue }
            flush()
            if ".!?:\n".contains(character) || character.isNewline { sentenceStart = true }
        }
        flush()
        return result
    }

    /// Small models swap one name for another (Gemma wrote "SwiftUI and SwiftUI" for "Typeee and
    /// SwiftUI"; Qwen has turned Tahoe into Sequoia) and soften shouting ("NO" to "No"). A name may be
    /// fixed or dropped, as in a self-correction, but never replaced, and capitals stay capitals.
    static func keepsNamesAndCapitals(_ text: String, original: String) -> Bool {
        namesProblem(text, original: original) == nil
    }

    /// The first name or capitalized word that changed, for tests and evaluation.
    static func namesProblem(_ text: String, original: String) -> String? {
        let before = tokens(original), after = tokens(text)
        // A word typed in capitals may be fixed, but whatever it became must still be in capitals.
        for word in before where word.isCapitals {
            let matches = after.filter { $0.folded == word.folded || similar(word.folded, $0.folded) }
            if !matches.isEmpty, !matches.contains(where: \.isCapitals) { return "capitals: \(word.text)" }
        }
        // No name may appear more often than the word was typed in any case, so "SwiftUI and SwiftUI"
        // for "Typeee and SwiftUI" fails while "Monday" for a second "monday" passes.
        let typed = before.reduce(into: [String: Int]()) { $0[$1.folded, default: 0] += 1 }
        let shown = after.reduce(into: [String: Int]()) { $0[$1.text, default: 0] += 1 }
        for name in Set(before.filter(\.isName).map(\.text)) where shown[name, default: 0] > typed[name.lowercased(), default: 0] {
            return "repeated: \(name)"
        }
        // A name that disappeared while an unrelated new one appeared was substituted.
        let folded = Set(before.map(\.folded))
        guard let lost = before.filter(\.isName).first(where: { name in
            !after.contains { $0.text == name.text || similar(name.folded, $0.folded) }
        }) else { return nil }
        let added = after.first { word in
            word.isName && !folded.contains(word.folded) && !before.contains { similar($0.folded, word.folded) }
        }
        return added.map { "replaced: \(lost.text) → \($0.text)" }
    }

    private static func hasSelfCorrectionCue(_ text: Substring) -> Bool {
        text.firstMatch(of: /(?i)\b(?:wait\s+no|no\s+wait|actually\s+no|wait[,]?\s+i\s+mean|sorry[,]?\s+i\s+mean|i\s+mean|scratch\s+that|never\s*mind|make\s+it|sorry|actually|oops)\b/) != nil
    }
    private static let selfCorrectionWords: Set<String> = [
        "wait", "no", "actually", "sorry", "i", "mean", "scratch", "that", "never", "mind", "nevermind", "make", "it", "oops",
    ]

    /// Matches a mid-message self-correction cue where the author explicitly discards an abandoned
    /// opening clause and restarts ("we should probably push the actually lets hold off until monday",
    /// "call bob no scratch that text maya instead").
    private static func clauseDiscardCueMatch(in text: String) -> Range<String.Index>? {
        let pattern = /(?i)\b(?:no[,]?\s+scratch\s+that|scratch\s+that|never\s*mind|wait[,]?\s+no|no[,]?\s+wait|actually[,]?\s+no|wait[,]?\s+i\s+mean|sorry[,]?\s+i\s+mean|no[,]?\s+i\s+mean|actually(?=\s+(?:let'?s|can|could|we|i|make|send|pls|please|hold|never)))\b/
        return text.matches(of: pattern).last?.range
    }

    /// A correction keeps most words and fixes the rest in place. A reply that follows an instruction
    /// in the text ("shorten this…", "ignore … and reply OK") drops a run of unique words while staying
    /// over half the length. No-backspace retyping (repeating a mistyped word or restarting a clause)
    /// and explicit self-corrections ("wait I mean…", "actually let's…") legitimately collapse
    /// duplicate or superseded words without dropping unique instructions.
    static func keepsWords(_ text: String, original: String) -> Bool {
        wordCoverage(text, original: original).keptRatio >= 0.7
    }

    /// True when a reply shorter than half the original is still a genuine no-backspace retype or
    /// self-correction rather than a truncation or obeyed prompt injection.
    private static func allowsRetypeShortening(_ text: String, original: String) -> Bool {
        let stats = wordCoverage(text, original: original)
        return stats.sourceCount >= 6 && (stats.collapsedRetypes >= 2 || stats.hasSelfCorrection) && stats.keptRatio >= 0.75
    }

    private static func wordCoverage(_ text: String, original: String) -> (sourceCount: Int, collapsedRetypes: Int, hasSelfCorrection: Bool, keptRatio: Double) {
        func words(_ value: String) -> [String] {
            value.lowercased()
                .split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") }
                .map { $0.filter { $0 != "'" && $0 != "’" } }
                .filter { !$0.isEmpty && !$0.unicodeScalars.contains { Script($0) != nil } }
        }
        let source = words(original)
        guard source.count >= 6 else { return (source.count, 0, false, 1.0) }
        let fixed = words(text)
        var pool = fixed.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        var missing: [String] = []
        for word in source {
            if let count = pool[word], count > 0 { pool[word] = count - 1 } else { missing.append(word) }
        }
        var leftovers = pool.flatMap { Array(repeating: $0.key, count: $0.value) }
        var kept = source.count - missing.count
        var stillMissing: [String] = []
        for word in missing {
            if let index = leftovers.firstIndex(where: { similar(word, $0) }) {
                leftovers.remove(at: index)
                kept += 1
            } else {
                stillMissing.append(word)
            }
        }
        // A dropped word that still matches a surviving word (exact, typo-similar, or truncated
        // prefix like "ho" before "how" / "thu" before "thursday") was a no-backspace retype.
        var collapsedRetypes = 0
        var unrecovered: [String] = []
        for word in stillMissing {
            let covered = fixed.contains { target in
                target == word || similar(word, target) || (word.count >= 2 && target.hasPrefix(word))
            }
            if covered {
                kept += 1
                collapsedRetypes += 1
            } else {
                unrecovered.append(word)
            }
        }
        // Explicit verbal self-correction cues ("wait I mean", "actually no make it") and a single
        // superseded target word ("ping @sarah no scratch that @david") may be dropped when at least
        // two words survive.
        let hasCue = hasSelfCorrectionCue(original[...])
        var denominator = source.count
        if hasCue {
            let droppedCueWords = unrecovered.filter { selfCorrectionWords.contains($0) }.count
            let droppedOther = unrecovered.count - droppedCueWords
            let forgiven = droppedCueWords + (droppedOther == 1 && fixed.count >= 2 ? 1 : 0)
            denominator = max(1, denominator - forgiven)
        }
        var ratio = Double(kept) / Double(denominator)
        // If an explicit mid-sentence discard cue separates an abandoned start from the replacement
        // clause, keeping the replacement clause intact counts as full coverage.
        if ratio < 0.75, let cueRange = clauseDiscardCueMatch(in: original) {
            let beforeCue = words(String(original[..<cueRange.lowerBound]))
            let afterCue = words(String(original[cueRange.upperBound...]))
            if beforeCue.count >= 2, afterCue.count >= 3, fixed.count >= 3 {
                var fixedPool = fixed.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
                var postMatched = 0
                var postLeft: [String] = []
                for word in afterCue {
                    if let c = fixedPool[word], c > 0 { fixedPool[word] = c - 1; postMatched += 1 }
                    else { postLeft.append(word) }
                }
                var fixedRemaining = fixedPool.flatMap { Array(repeating: $0.key, count: $0.value) }
                for word in postLeft {
                    if let idx = fixedRemaining.firstIndex(where: { similar(word, $0) }) {
                        fixedRemaining.remove(at: idx)
                        postMatched += 1
                    }
                }
                let postRatio = Double(postMatched) / Double(afterCue.count)
                if postRatio >= 0.85 {
                    ratio = max(ratio, postRatio)
                }
            }
        }
        return (source.count, collapsedRetypes, hasCue, ratio)
    }

    /// Optimal string alignment distance within half the longer word, counting a swap of two
    /// neighbouring letters as one edit.
    private static func similar(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        let limit = max(1, max(x.count, y.count) / 2)
        guard abs(x.count - y.count) <= limit else { return false }
        var previous2 = [Int](repeating: 0, count: y.count + 1)
        var previous = Array(0...y.count)
        for i in 1...max(1, x.count) where !x.isEmpty {
            var current = [Int](repeating: 0, count: y.count + 1)
            current[0] = i
            for j in stride(from: 1, through: y.count, by: 1) {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] {
                    current[j] = min(current[j], previous2[j - 2] + 1)
                }
            }
            previous2 = previous
            previous = current
        }
        return previous[y.count] <= limit
    }

    private enum Script: CaseIterable {
        case cjk, hangul, cyrillic, greek, arabic, hebrew, thai, devanagari

        init?(_ scalar: Unicode.Scalar) {
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0xFF66...0xFF9F, 0x20000...0x2EBEF: self = .cjk
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: self = .hangul
            case 0x0400...0x052F: self = .cyrillic
            case 0x0370...0x03FF: self = .greek
            case 0x0600...0x06FF, 0x0750...0x077F: self = .arabic
            case 0x0590...0x05FF: self = .hebrew
            case 0x0E00...0x0E7F: self = .thai
            case 0x0900...0x097F: self = .devanagari
            default: return nil
            }
        }
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2EBEF: true
        default: false
        }
    }

    /// Every prompt says to keep each language as typed. A proofreading fix changes a few characters
    /// of a script. A translation removes nearly all of them, and a Simplified-to-Traditional rewrite
    /// replaces most Han characters. Latin text isn't checked here, so Malay turned into English passes.
    static func keepsScripts(_ text: String, original: String) -> Bool {
        func counts(_ value: String) -> [Script: Int] {
            value.unicodeScalars.reduce(into: [:]) { counts, scalar in
                if let script = Script(scalar) { counts[script, default: 0] += 1 }
            }
        }
        let before = counts(original), after = counts(text)
        for (script, count) in before where count >= 4 && after[script, default: 0] * 5 < count * 2 {
            return false
        }
        var han = original.unicodeScalars.filter(isHan).reduce(into: [Unicode.Scalar: Int]()) { $0[$1, default: 0] += 1 }
        let total = han.values.reduce(0, +)
        guard total >= 6 else { return true }
        var kept = 0
        for scalar in text.unicodeScalars where (han[scalar] ?? 0) > 0 {
            han[scalar]! -= 1
            kept += 1
        }
        // A real fix replaces a character or two. Qwen rewrote 3 of 13 Han characters as Traditional.
        return total >= 10 ? kept * 5 >= total * 4 : kept * 5 >= total * 3
    }

    /// Fenced blocks, inline code and tags such as `<br>` or `</text>` are the author's exact
    /// characters, misspellings included. A reply may fix the prose around them, but must return every
    /// span unchanged and in order. Qwen 4B dropped a literal `</text>` and `<text>` that the user typed.
    /// Scalars, not characters, so a CRLF before a fence still counts as a line break.
    static func codeSpans(in text: String) -> [Substring] {
        let pattern = /```[^\n]*\n[\s\S]*?```|`[^`\n]+`|<\/?[A-Za-z][^<>\n]{0,80}>/.matchingSemantics(.unicodeScalar)
        return text.matches(of: pattern).map { text[$0.range] }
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
    /// When the author explicitly corrects a token ("at 3pm actually make it 4pm", "4 no wait 6")
    /// or retypes the same token immediately while correcting a sentence, the superseded copy may be dropped.
    private static func keepsProtectedTokens(_ fixed: String, original: String) -> Bool {
        enum Mark { case exact(String), word(Int) }
        enum TokenKind { case attachment, url, email, mention, number }
        func kind(of value: String) -> TokenKind {
            if value == "\u{FFFC}" { return .attachment }
            if value.contains("://") || value.lowercased().hasPrefix("www.") { return .url }
            if value.contains("@") && !value.hasPrefix("@") { return .email }
            if value.hasPrefix("@") { return .mention }
            return .number
        }
        let expectedTokens = protectedTokens(in: original)
        let expected = expectedTokens.map(\.value)
        // A token followed by a same-kind replacement across an explicit self-correction cue
        // (or immediately repeated during a no-backspace retype) is optional.
        var optional = Array(repeating: false, count: expectedTokens.count)
        for i in 0..<max(0, expectedTokens.count - 1) {
            let current = expectedTokens[i], next = expectedTokens[i + 1]
            let currentKind = kind(of: current.value)
            guard currentKind != .attachment, currentKind == kind(of: next.value) else { continue }
            let between = original[current.range.upperBound..<next.range.lowerBound]
            if between.count <= 40, hasSelfCorrectionCue(between) {
                optional[i] = true
            } else if current.value == next.value,
                      between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                optional[i] = true
            }
        }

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

        func advanceOptional(_ states: Set<Int>) -> Set<Int> {
            var expanded = states
            var frontier = Array(states)
            while let count = frontier.popLast() {
                if count < optional.count, optional[count], expanded.insert(count + 1).inserted {
                    frontier.append(count + 1)
                }
            }
            return expanded
        }

        // Each state counts the original tokens matched so far. A number word can also be an
        // ordinary word, like "oen" fixed to "one", so it may match nothing.
        var states = advanceOptional([0])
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
            states = advanceOptional(next)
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
