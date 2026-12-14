import Foundation
import Testing
import TypeeeCore

private func english(_ word: String) -> Bool {
    ["the", "their", "there", "type", "types", "free", "will", "grace", "terms", "apple", "braintrust"].contains(word)
}

@discardableResult
private func learn(
    _ input: String, in vocabulary: inout Vocabulary, terms: [String] = [], output: String? = nil,
    automatic: Bool = false
) -> [String] {
    let plan = vocabulary.prepare(input, isEnglish: english)
    return vocabulary.learn(plan, terms: terms, result: output ?? plan.text, isEnglish: english, automaticLearning: automatic)
}

@Test func trailingStarPreservesExactSpellingAndLiteralStars() {
    var words = Vocabulary()
    let plan = words.prepare("try typeee* today. 2* shipping", isEnglish: english)
    #expect(plan.text == "try typeee today. 2* shipping")
    #expect(plan.hints == ["typeee"])
    #expect(!plan.isCorrectionOnly)
    #expect(plan.accepts("Try typeee today. 2* shipping"))
    for (bad, check) in [
        ("Try Typeee today. 2* shipping", UnsafeCheck.dictionary), ("Try typeee* today. 2* shipping", .stars),
        ("Try typeee today. 2 shipping", .stars), ("Try typeee today. 2 shipping*", .stars),
    ] {
        #expect(!plan.accepts(bad))
        #expect(plan.rejection(of: bad) == check)
        #expect(words.learn(plan, terms: ["typeee"], result: bad, isEnglish: english).isEmpty)
        #expect(words.words.isEmpty)
    }
    #expect(words.learn(plan, terms: [], result: "Try typeee today. 2* shipping", isEnglish: english) == ["typeee"])
    let repeated = words.prepare("Typeee* and Typeee*", isEnglish: english)
    #expect(!repeated.accepts("Typeee and Type"))
    #expect(repeated.accepts("Typeee and Typeee"))
}

@Test func starTeachesOrdinaryWordsAndLaterFixesUseThem() {
    var words = Vocabulary()
    let input = "I have a local app. How can I work with Braintrust* on this?"
    let plan = words.prepare(input, isEnglish: english)
    #expect(plan.text == "I have a local app. How can I work with Braintrust on this?")
    #expect(plan.hints == ["Braintrust"])
    #expect(!plan.accepts(input))
    #expect(words.learn(plan, terms: [], result: plan.text, isEnglish: english) == ["Braintrust"])
    #expect(words.prepare("ask Braintrust", isEnglish: english).hints == ["Braintrust"])
    #expect(words.prepare("ask braintrust", isEnglish: english).hints == ["Braintrust"])
}

@Test(arguments: [
    ("Braintrust* is great", "Braintrust"), ("apple*", "apple"), ("* use Typeee*\n* then rest", "Typeee"),
    ("Why Typeee*:\n* fast\n* local", "Typeee"), ("*Note* from Typeee* today", "Typeee"),
    ("*see below\nuse Typeee* today", "Typeee"), ("ຂ້ອຍໃຊ້Typeee*", "Typeee"),
    ("Typeee* is *great*", "Typeee"), ("Wie kann ich mit Braintrust* arbeiten?", "Braintrust"),
    ("Я работаю с Агримой* сегодня", "Агримой"), ("أعمل مع أغريما*، اليوم", "أغريما"),
    ("मैं अग्रिमा* से मिला", "अग्रिमा"), ("यह अग्रिमा*।", "अग्रिमा"),
    ("私はTypeee*を使います。", "Typeee"), ("我在用Typeee*。", "Typeee"), ("저는 Typeee*를 사용해요", "Typeee"),
    ("ฉันใช้Typeee*ทุกวัน", "Typeee"),
])
func starTeachesInAnyLanguage(_ input: String, _ word: String) {
    // English spell checking accepts most other scripts, so it can't decide what a star means.
    var words = Vocabulary()
    let plan = words.prepare(input, isEnglish: { _ in true })
    #expect(plan.text == input.replacingOccurrences(of: word + "*", with: word))
    #expect(plan.marked == [word])
    #expect(!plan.accepts(plan.text.replacingOccurrences(of: word, with: "x")))
    #expect(words.learn(plan, terms: [], result: plan.text, isEnglish: { _ in true }) == [word])
    #expect(words.prepare(plan.text, isEnglish: { _ in true }).hints == [word])
}

@Test func prefixCorrectionTouchesOnlyOneWordAndDoesNotNeedAModel() {
    var words = Vocabulary()
    let plan = words.prepare("Try type today. *Typeee", isEnglish: english)
    #expect(plan.isCorrectionOnly)
    #expect(plan.text == "Try Typeee today.")
    #expect(!plan.accepts("Try Typeee tomorrow."))
    #expect(words.learn(plan, terms: [], result: plan.text, isEnglish: english) == ["Typeee"])
    let ordinary = words.prepare("i like thier hats\n*their  ", isEnglish: english)
    #expect(ordinary.isCorrectionOnly)
    #expect(ordinary.text == "i like their hats  ")
    #expect(words.learn(ordinary, terms: [], result: ordinary.text, isEnglish: english).isEmpty)
    #expect(words.words.map(\.spelling) == ["Typeee"])
}

@Test func ambiguousMarkersCodeAndFootnotesStayLiteral() {
    let words = Vocabulary()
    for input in [
        "*Terms apply", "*ptr", "Free* shipping\n*Terms apply", "Free* shipping. *Terms apply",
        "Jetzt kostenlos* testen\n*Es gelten die AGB", "我叫王小明*，你好", "hello *Typeee world",
        "Free* shipping\n*18+ only", "Price* today\n*(excl. VAT)", "Free* shipping\n* Terms apply",
        "This is *very important* today", "(see *the Typeee* page)", "ຂ້ອຍໃຊ້*",
        "type and type *Typeee", "call mom *Typeee", "abc *Typeee*", "kubectl get pod*",
        "git add Typeee*", "let ptr = *Typeee", "foo::bar Typeee*", "\u{60}foo Typeee* bar\u{60}",
        "foo/Typeee*", "someone@Typeee*", "Typ3ee*", "Try **Typeee** today",
    ] {
        let plan = words.prepare(input, isEnglish: english)
        #expect(plan.text == input)
        #expect(plan.marked.isEmpty)
        #expect(plan.accepts(input))
    }
}

@Test func inferredWordsRequireOptInAndDeliberateCapitalizationInThisFix() throws {
    var words = Vocabulary()
    let lower = "i have lunch together with agrima today"
    let upper = "I have lunch together with Agrima today."
    for _ in 0..<3 {
        #expect(learn(upper, in: &words, terms: ["Agrima"]).isEmpty)
        #expect(learn("ask the Typeee team", in: &words, terms: ["Typeee"]).isEmpty)
        #expect(learn(lower, in: &words, terms: ["Agrima"], output: upper, automatic: true).isEmpty)
        #expect(learn(lower, in: &words, terms: ["agrima"], automatic: true).isEmpty)
        let stored = try JSONEncoder().encode(words)
        #expect(String(decoding: stored, as: UTF8.self) == "[]")
        words = try JSONDecoder().decode(Vocabulary.self, from: stored)
        #expect(words.prepare(lower, isEnglish: english).hints.isEmpty)
    }
    #expect(learn(upper, in: &words, terms: ["Agrima", "Agrima"], automatic: true) == ["Agrima"])
    #expect(words.prepare(lower, isEnglish: english).hints == ["Agrima"])
    #expect(learn("ask the Typeee team", in: &words, terms: ["Typeee"], automatic: true) == ["Typeee"])
    #expect(learn("My iPhone", in: &words, terms: ["Iphone"], automatic: true).isEmpty)
    #expect(learn("My iPhone", in: &words, terms: ["iPhone"], automatic: true) == ["iPhone"])
    #expect(learn("Hi. Sakari arrived", in: &words, terms: ["Sakari"], automatic: true).isEmpty)
    #expect(learn("Hi\nSakari arrived", in: &words, terms: ["Sakari"], automatic: true).isEmpty)
    #expect(learn("「はい。」Sakari arrived", in: &words, terms: ["Sakari"], automatic: true).isEmpty)
    #expect(learn("Will and Grace", in: &words, terms: ["Will", "Grace"], automatic: true).isEmpty)
}

@Test func modelCannotTeachUnseenTermsCorrectedTyposOrUnrelatedNames() {
    var words = Vocabulary()
    for _ in 0..<3 {
        learn("I htink so", in: &words, terms: ["htink", "think"], output: "I think so", automatic: true)
        learn("ask about it", in: &words, terms: ["Typeee"], output: "ask Typeee about it", automatic: true)
        learn("ask agrima", in: &words, terms: ["AGRIMA"], output: "ask Agrima", automatic: true)
        learn("ask Typeee", in: &words, terms: ["Typeee"], output: "ask Type", automatic: true)
        learn("use @Agrima", in: &words, terms: ["Agrima"], automatic: true)
    }
    #expect(words.words.isEmpty)
}

@Test func exactSpellingWinsAndAmbiguousHintsAreOmitted() {
    var words = Vocabulary()
    learn("ask the Typeee team", in: &words, terms: ["Typeee"], automatic: true)
    #expect(words.prepare("typeee", isEnglish: english).hints == ["Typeee"])
    #expect(words.prepare("typee", isEnglish: english).hints == ["Typeee"])
    #expect(words.prepare("type", isEnglish: english).hints.isEmpty)
    #expect(words.prepare("types", isEnglish: english).hints.isEmpty)
    #expect(words.prepare("unrelated", isEnglish: english).hints.isEmpty)
    for _ in 0..<3 { learn("Typeeee*", in: &words) }
    #expect(words.prepare("typeee", isEnglish: english).hints == ["Typeee"])
    #expect(words.prepare("typeeex", isEnglish: english).hints.isEmpty)
    learn("typeee*", in: &words)
    #expect(words.prepare("typeee", isEnglish: english).hints == ["typeee"])
    #expect(words.prepare("Typeee", isEnglish: english).hints == ["Typeee"])
    #expect(words.prepare("TYPEEE", isEnglish: english).hints.isEmpty)
    #expect(words.prepare("Typeee*", isEnglish: english).hints == ["Typeee"])
    let separateProvider = Vocabulary()
    #expect(separateProvider.prepare("typeee", isEnglish: english).hints.isEmpty)
}

@Test func sensitiveTokensAndTheirPartsCannotBeLearned() {
    var words = Vocabulary()
    for token in ["Sam123", "@Sam", "a@b.c", "a/b", "foo-bar", "my_secret", "ABCDefGHIJKL", "abcdefghijklmno"] {
        #expect(!Vocabulary.allowed(token))
        learn("ask \(token)*", in: &words, terms: [token], automatic: true)
    }
    for label in ["key:", "token", "password is", "api_key:", "Bearer", "secret =", "my password：", "我的密码：", "パスワードは"] {
        let input = "\(label) PrivaTe*"
        #expect(words.prepare(input, isEnglish: english).text == input)
        learn("\(label) PrivaTe", in: &words, terms: ["PrivaTe"], automatic: true)
    }
    // These scripts need no space between the label and the secret.
    for label in ["my password：", "我的密码：", "パスワードは", "비밀번호："] {
        learn("\(label)PrivaTe", in: &words, terms: ["PrivaTe"], automatic: true)
        learn("\(label)PrivaTe*", in: &words)
    }
    #expect(words.words.isEmpty)
}

@Test func dictionaryKeepsLearningPastFiveHundredWithoutEvictingEntries() throws {
    func name(_ number: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        return "Woz" + String(alphabet[number / 26]) + String(alphabet[number % 26])
    }
    var words = Vocabulary()
    let names = (0...500).map(name)
    for batch in stride(from: 0, to: 500, by: 20) {
        let marked = names[batch..<(batch + 20)].map { $0 + "*" }.joined(separator: " ")
        learn(marked, in: &words)
    }
    words.edit(names[0], to: "Edited")
    #expect(words.words.count == 500)
    #expect(learn(names[500] + "*", in: &words) == [names[500]])
    #expect(learn("ask Agrima", in: &words, terms: ["Agrima"], automatic: true) == ["Agrima"])
    #expect(words.words.count == 502)
    #expect(words.words.contains { $0.spelling == "Edited" })
    #expect(words.words.contains { $0.spelling == names[1] })
    #expect(words.prepare(names[500], isEnglish: english).hints == [names[500]])
    let known = names.suffix(40).joined(separator: " ")
    #expect(words.prepare(known, isEnglish: english).hints == Array(names.suffix(40).prefix(20)))
    let target = names.suffix(40).map { $0 + "*" }.joined(separator: " ")
    #expect(words.prepare(target, isEnglish: english).hints.count == 20)
    words.edit("Edited", to: "invalid2")
    #expect(words.words.contains { $0.spelling == "Edited" })
    words.edit("Edited", to: nil)
    #expect(words.words.count == 501)
    let data = try JSONEncoder().encode(words)
    #expect(try JSONDecoder().decode(Vocabulary.self, from: data) == words)
    #expect(!String(decoding: data, as: UTF8.self).contains("Edited"))
}

@Test func nearMatchesCoverBothEndsAndRejectAmbiguityAcrossBuckets() {
    var words = Vocabulary()
    learn("Miyuki* Yūki*", in: &words)
    for typo in ["Tiyuki", "Miyuka", "Miyoki", "Miyki", "Miyuuki"] {
        #expect(words.prepare(typo, isEnglish: english).hints == ["Miyuki"])
    }
    #expect(words.prepare("Yūko", isEnglish: english).hints == ["Yūki"])
    words.edit("Miyuki", to: "Tiyuki")
    learn("Miyuka*", in: &words)
    #expect(words.prepare("Miyuki", isEnglish: english).hints.isEmpty)
}

@Test func dictionaryDisabledSuppressesHintsAndAdditionsButKeepsStarCommands() {
    var words = Vocabulary()
    learn("Typeee*", in: &words)
    let original = words
    for (input, expected) in [
        ("ask Agrima and typeee about Wozi*", "ask Agrima and typeee about Wozi"),
        ("tell Wozy *Wozi", "tell Wozi"),
    ] {
        let plan = words.prepare(input, isEnglish: english, dictionaryEnabled: false)
        #expect(plan.text == expected)
        #expect(plan.hints.isEmpty)
        #expect(words.learn(plan, terms: ["Agrima"], result: expected, isEnglish: english, automaticLearning: true).isEmpty)
        #expect(words == original)
    }
}

@Test func onlyUniqueSpellingsSurviveSerializationAndClear() throws {
    var words = Vocabulary()
    learn("use Wozi* with Agrima", in: &words, terms: ["Agrima"], automatic: true)
    let saved = try JSONEncoder().encode(words)
    #expect(try JSONDecoder().decode([String].self, from: saved) == ["Agrima", "Wozi"])
    #expect(learn("ask Agrima about Wozi*", in: &words, terms: ["Agrima"], automatic: true).isEmpty)
    #expect(try JSONEncoder().encode(words) == saved)
    let plan = words.prepare("ask Sakari about Typeee*", isEnglish: english)
    var proposal = words
    #expect(proposal.learn(plan, terms: ["Sakari"], result: plan.text, isEnglish: english) == ["Typeee"])
    #expect(try JSONEncoder().encode(words) == saved)
    words.clear()
    let cleared = try JSONEncoder().encode(words)
    #expect(try JSONDecoder().decode(Vocabulary.self, from: cleared).words.isEmpty)
    let duplicate = Data(#"["Agrima","Agrima"]"#.utf8)
    #expect(try JSONDecoder().decode(Vocabulary.self, from: duplicate).words.count == 1)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(Vocabulary.self, from: Data(#"["bad/entry"]"#.utf8)) }
}
