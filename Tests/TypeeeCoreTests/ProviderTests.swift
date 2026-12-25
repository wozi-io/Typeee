import Foundation
import Testing
@testable import TypeeeCore

private func settings(_ kind: ProviderKind = .openAI) -> ProviderSettings {
    var value = ProviderSettings()
    value.kind = kind
    value.model = kind == .bedrock ? "us.example.test-v1:0" : "vendor/example"
    return value
}

private func response(
    _ kind: ProviderKind, _ text: String, finish: String? = nil
) throws -> Data {
    let object: [String: Any]
    switch kind {
    case .foundationModels, .codex, .claudeCode: throw ProviderError.unusableReply
    case .openAI, .local:
        object = ["choices": [["message": ["content": text], "finish_reason": finish ?? "stop"]]]
    case .bedrock:
        object = [
            "output": ["message": ["content": [["text": text]]]],
            "stopReason": finish ?? "end_turn",
        ]
    }
    return try JSONSerialization.data(withJSONObject: object)
}

private func reply(
    _ text: String, original: String = "helo", kind: ProviderKind = .openAI,
    learning: Bool = false, finish: String? = nil
) throws -> (text: String, terms: [String]) {
    try ProviderReply.parse(
        response(kind, text, finish: finish), status: 200, kind: kind, original: original, tag: "text",
        learning: learning
    )
}

private func json(_ request: URLRequest) throws -> [String: Any] {
    let data = try #require(request.httpBody)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Test func openAIRequestPreservesTextAndSeparatesSystemInstructions() throws {
    var value = settings()
    let originalIdentity = value.identity
    value.baseURL = "https://openrouter.ai/api/v1/chat/completions/"
    value.instructions = "Keep contractions."
    value.extraJSON = #"{"temperature":0,"provider":{"zdr":true},"max_completion_tokens":800}"#
    #expect(value.identity == originalIdentity)
    let request = try value.request("  hi 🦦\n", key: "test")
    #expect(request.httpMethod == "POST")
    #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
    #expect(request.timeoutInterval == 15)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
    let body = try json(request)
    #expect(Set(body.keys) == ["model", "messages", "stream", "temperature", "provider", "max_completion_tokens"])
    #expect(body["stream"] as? Bool == false)
    #expect(body["model"] as? String == value.model)
    #expect((body["provider"] as? [String: Bool])?["zdr"] == true)
    let messages = try #require(body["messages"] as? [[String: String]])
    #expect(messages == [
        ["role": "system", "content": value.prompt],
        ["role": "user", "content": "<text>  hi 🦦\n</text>"],
    ])
    #expect(value.prompt.contains(value.instructions))
    #expect(!value.prompt.contains("<names>"))
}

@Test(arguments: ProviderKind.allCases) func replyFormatFollowsExamplesAndInstructionsWithStablePrefix(_ kind: ProviderKind) throws {
    var value = settings(kind)
    value.instructions = "Use British spelling."
    for learning in [false, true] {
        let input = try value.input("helo", knownWords: ["Typeee"], learning: learning)
        let parts = ["\nExamples:\n", "\nUse British spelling.\n", "nclosing tags"]
        let positions = try parts.map { try #require(input.rules.range(of: $0, options: .backwards)).lowerBound }
        #expect(positions == positions.sorted())
        #expect(!input.rules[positions[2]...].contains("\n\n"))
        // Per-request dictionary hints stay out of the system prompt so KV/session caches reuse it.
        #expect(input.rules == (learning ? value.learningPrompt : value.prompt))
        #expect(!input.rules.contains("Known words:"))
        #expect(input.content == (kind == .foundationModels
            ? "Known words: Typeee\nUse these spellings where the sentence means them. Leave ordinary words used in their everyday sense alone.\n\n<text>helo</text>"
            : "Known words: Typeee\n\n<text>helo</text>"))
    }
}

@Test func bedrockRequestKeepsModelIDInsideThePath() throws {
    var value = settings(.bedrock)
    let request = try value.request("teh", key: "test", learning: true)
    let url = try #require(request.url)
    #expect(url.scheme == "https")
    #expect(url.host() == "bedrock-runtime.us-east-1.amazonaws.com")
    #expect(url.path(percentEncoded: false) == "/model/us.example.test-v1:0/converse")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
    let body = try json(request)
    #expect(Set(body.keys) == ["system", "messages"])
    #expect(body["system"] as? [[String: String]] == [["text": value.learningPrompt]])
    #expect(value.learningPrompt.contains("<names>"))
    let messages = try #require(body["messages"] as? [[String: Any]])
    #expect(messages.first?["role"] as? String == "user")
    #expect(messages.first?["content"] as? [[String: String]] == [["text": "<text>teh</text>"]])
    let identity = value.identity
    value.model = "arn:aws:bedrock:us-east-1:000000000000:inference-profile/demo"
    let profile = try value.request("teh", key: "test", knownWords: [])
    #expect(profile.url?.absoluteString.contains("inference-profile%2Fdemo/converse") == true)
    #expect(value.identity == identity)
    value.region = "eu-west-1"
    #expect(value.identity != identity)
    for bad in ["x@elsewhere.invalid/", "us-east-1.elsewhere.invalid#", "us-east-1:8080", "", "../"] {
        value.region = bad
        #expect(value.identity == "")
        #expect(throws: ProviderError.invalidRegion) { try value.validate(key: "test") }
    }
}

@Test func onlyLoopbackAllowsHTTPAndOmittedKey() throws {
    var value = settings()
    for host in ["localhost", "127.0.0.1", "[::1]"] {
        value.baseURL = "http://\(host):8080/v1/"
        let request = try value.request("teh", key: "")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try json(request)
        #expect(body["temperature"] as? Int == 0)
        #expect(body["top_p"] as? Int == 1)
        #expect(body["presence_penalty"] as? Int == 0)
        #expect(body["frequency_penalty"] as? Int == 0)
        #expect(body["max_tokens"] as? Int == 128)
    }
    value.baseURL = "http://127.0.0.1:8080/v1"
    value.extraJSON = #"{"temperature":0.2,"max_completion_tokens":256}"#
    let overridden = try json(try value.request("teh", key: ""))
    #expect(overridden["temperature"] as? Double == 0.2)
    #expect(overridden["max_completion_tokens"] as? Int == 256)
    #expect(overridden["max_tokens"] == nil)
    value.extraJSON = ""
    for bad in [
        "http://localhost.example.com", "http://localhost@other.invalid", "https://a:b@example.com",
        "https://example.com?a=b", "https://example.com/#abc", "http://127.0.0.1.example",
        "file:///tmp", "https://", "https://example.com:65536",
    ] {
        value.baseURL = bad
        #expect(throws: ProviderError.invalidURL) { try value.validate(key: "test") }
        #expect(value.identity == "")
    }
    value.baseURL = "https://example.org/v1"
    #expect(throws: ProviderError.missingKey) { try value.validate(key: "") }
    #expect(throws: ProviderError.invalidKey) { try value.validate(key: "bad\r\nX-Test: bogus") }
}

@Test func configurationRejectsOverridesAndCredentials() throws {
    var value = settings()
    for invalid in [
        "[]", "oops", #"{"model":"elsewhere"}"#, #"{"messages":[]}"#, #"{"stream":true}"#,
        #"{"system":"override"}"#, #"{"api_key":"test"}"#, #"{"Authorization":"test"}"#,
        #"{"provider":{"values":[{"token":"test"}]}}"#, #"{"note":"https://a:b@example.org"}"#,
        #"{"other":"https://example.org?token=test"}"#,
    ] {
        value.extraJSON = invalid
        #expect(throws: ProviderError.invalidExtraJSON) { try value.validate(key: "test") }
    }
    value.extraJSON = ""
    value.instructions = String(repeating: "a", count: 2_001)
    #expect(throws: ProviderError.instructionsTooLong) { try value.validate(key: "test") }
    value.instructions = ""
    #expect(throws: ProviderError.emptyText) { _ = try value.request(" \t\n", key: "test") }
    let long = String(repeating: "🌊", count: 4_001)
    #expect(throws: ProviderError.tooLong(4_001)) { _ = try value.request(long, key: "test") }
}

private let httpProviders: [ProviderKind] = [.openAI, .bedrock]

@Test(arguments: httpProviders)
func malformedResponsesNeverProduceReplacement(_ kind: ProviderKind) throws {
    for reason in ["length", "content_filter", "error", "guardrail_intervened", "max_tokens", "content_filtered"] {
        #expect(throws: ProviderError.unusableReply) { _ = try reply("Hi", kind: kind, finish: reason) }
    }
    for empty in ["", "  \n ", "\"\""] {
        #expect(throws: ProviderError.unusableReply) { _ = try reply(empty, kind: kind) }
    }
    #expect(throws: ProviderError.server(200)) {
        _ = try ProviderReply.parse(
            Data(#"{"error":{"message":"sensitive"}}"#.utf8),
            status: 200, kind: kind, original: "teh", tag: "text", learning: false
        )
    }
    #expect(throws: ProviderError.unusableReply) {
        _ = try ProviderReply.parse(Data("{}".utf8), status: 200, kind: kind, original: "teh", tag: "text", learning: false)
    }
}

@Test(arguments: httpProviders)
func failureMappingIsSafeAndDoesNotRetry(_ kind: ProviderKind) async throws {
    let cases: [(Int, ProviderError)] = [
        (307, .redirect), (400, .badRequest), (401, .unauthorized), (402, .noCredit), (403, .unauthorized),
        (404, .unknownModel), (408, .timeout), (429, .rateLimited), (503, .server(503)),
    ]
    for (status, expected) in cases {
        let client = ProviderClient { _ in
            (Data(#"{"error":{"message":"sensitive"}}"#.utf8), status)
        }
        await #expect(throws: expected) {
            try await client.correct("sensitive", settings: settings(kind), key: "sensitive")
        }
        #expect(!expected.localizedDescription.contains("sensitive"))
    }
    let offline = ProviderClient { _ in throw URLError(.notConnectedToInternet) }
    let timeout = ProviderClient { _ in throw URLError(.timedOut) }
    let cancelled = ProviderClient { _ in throw URLError(.cancelled) }
    await #expect(throws: ProviderError.offline) {
        try await offline.correct("teh", settings: settings(kind), key: "test")
    }
    await #expect(throws: ProviderError.timeout) {
        try await timeout.correct("teh", settings: settings(kind), key: "test")
    }
    await #expect(throws: CancellationError.self) {
        try await cancelled.correct("teh", settings: settings(kind), key: "test")
    }
}

@Test(arguments: httpProviders)
func whitespaceWrappersAndLengthGuards(_ kind: ProviderKind) throws {
    let fence = String(repeating: "\u{60}", count: 3)
    #expect(try reply("\(fence)text\nHello\n\(fence)", original: "  helo\n", kind: kind).text == "  Hello\n")
    #expect(try reply(" “Hello”  ", kind: kind).text == "Hello")
    #expect(try reply("“Hello”", original: "“Helo”", kind: kind).text == "“Hello”")
    let original = "This is already correct."
    #expect(try reply(original, original: original, kind: kind).text == original)
    for bad in ["Hi", String(repeating: original, count: 3)] {
        #expect(throws: ProviderError.unsafeReply(bad, .length)) { _ = try reply(bad, original: original, kind: kind) }
    }
}

@Test func guardsRejectChangesToProtectedTokens() throws {
    for (input, output) in [
        ("https://abc.io", "https://example.org"), ("Hi @Sam", "Hi @Sarah"),
        ("a@example.org", "b@example.org"), ("5.25", "525"), ("12", "13"),
    ] {
        #expect(throws: ProviderError.unsafeReply(output, .tokens)) { _ = try reply(output, original: input) }
    }
    #expect(try reply("See https://abc.io.", original: "see https://abc.io").text == "See https://abc.io.")
}

@Test func guardsRejectDroppedOrMovedAttachments() throws {
    let image = "\u{FFFC}"
    let input = "see teh photo\(image) at https://abc.io\(image)"
    // The log names the attachment check when one goes missing or appears.
    for output in ["See the photo at https://abc.io\(image)", "See the photo\(image)\(image) at https://abc.io\(image)"] {
        #expect(throws: ProviderError.unsafeReply(output, .attachments)) { _ = try reply(output, original: input) }
    }
    // One moved across a link fails the token order.
    let moved = "See the photo at https://abc.io\(image)\(image)"
    #expect(throws: ProviderError.unsafeReply(moved, .tokens)) { _ = try reply(moved, original: input) }
    let kept = "See the photo\(image) at https://abc.io\(image)"
    #expect(try reply(kept, original: input).text == kept)
}

/// The prompt keeps number values, not their form. These are fixes the guard used to reject.
@Test func guardsAcceptSmallNumbersSpelledOut() throws {
    for (input, output) in [
        ("created 2 ticket", "Created two tickets."),
        ("te2 tstyoe", "The two styles"),
        ("2 of the 3 files", "Two of the three files"),
        ("oen of the 2 files", "One of the 2 files."),
        ("0 errors, 12 warnings", "Zero errors, 12 warnings."),
        ("see https://one.io for 1 tip", "See https://one.io for one tip."),
        ("2 and 3 points", "Two and three points."),
    ] {
        #expect(try reply(output, original: input).text == output)
    }
}

@Test func guardsStillRejectChangedNumberValues() throws {
    for (input, output) in [
        ("at 5", "At six."), ("2 apples and 3 pears", "Three apples and two pears."),
        ("room 02", "Room two."), ("+2 points", "Plus two points."), ("2.5 days", "Two and a half days."),
        ("21 days", "Twenty-one days."), ("1 note for @one", "A note for @one."), ("1 2", "One."),
        ("wait 2 days", "Wait twenty-two days."), ("wait 2 days", "Wait twenty two days."),
        ("wait 20 days", "Wait twenty-one days."), ("wait 2 days", "Wait two hundred days."),
        ("wait 2 days", "Wait one hundred and two days."), ("wait 2 days", "Wait two and a half days."),
        ("wait 2 days", "Wait two point five days."), ("add 2 cups", "Add two-thirds of a cup."),
    ] {
        #expect(throws: ProviderError.unsafeReply(output, .tokens)) { _ = try reply(output, original: input) }
    }
}

@Test(arguments: httpProviders)
func hintsDoNotEnableAutomaticLearning(_ kind: ProviderKind) async throws {
    let client = ProviderClient { request in
        let body = try json(request)
        let system: String?
        let user: String?
        switch kind {
        case .foundationModels, .codex, .claudeCode: throw ProviderError.unusableReply
        case .openAI, .local:
            let messages = body["messages"] as? [[String: String]]
            system = messages?.first?["content"]
            user = messages?.last?["content"]
        case .bedrock:
            system = (body["system"] as? [[String: String]])?.first?["text"]
            let messages = body["messages"] as? [[String: Any]]
            user = (messages?.first?["content"] as? [[String: String]])?.first?["text"]
        }
        let prompt = try #require(system)
        let content = try #require(user)
        #expect(!prompt.contains("Known words:"))
        #expect(!prompt.contains("<names>"))
        #expect(!prompt.contains("Secret123"))
        #expect(content == "Known words: Typeee\n\n<text>ask typee</text>")
        return (try response(kind, "Ask Typeee."), 200)
    }
    let text = try await client.correct("ask typee", settings: settings(kind), key: "test",
                                        knownWords: ["Typeee", "Secret123"])
    #expect(text == "Ask Typeee.")
    #expect(throws: ProviderError.unusableReply) {
        _ = try reply("Ask Typeee.\n<names>Typeee</names>", kind: kind, learning: false)
    }
}

@Test func emptyThoughtPrefixIsStrippedFromLocalReplies() throws {
    #expect(try reply("<|channel>thought\n<channel|>Hello", original: "helo").text == "Hello")
    #expect(try reply("<think>\n</think>\nHello", original: "helo").text == "Hello")
    // Non-empty thought content is never silently hidden, and never reaches the field either.
    #expect(throws: ProviderError.unsafeReply("<think>wait</think>Hello", .code)) {
        _ = try reply("<think>wait</think>Hello", original: "helo")
    }
}

/// Reply with `{TAG}` replaced by the tag this request used.
private func echo(_ kind: ProviderKind, _ template: String) -> ProviderClient {
    ProviderClient { request in
        let data = try #require(request.httpBody)
        let body = String(decoding: data, as: UTF8.self)
        let match = try #require(body.firstMatch(of: /between <(text[A-Za-z0-9\-]*)>/))
        let text = template.replacingOccurrences(of: "{TAG}", with: String(match.output.1))
        return (try response(kind, text), 200)
    }
}

@Test(arguments: httpProviders)
func echoedDelimitersNeverReachTheReplacement(_ kind: ProviderKind) async throws {
    let value = settings(kind)
    // The tag is unique when the passage already contains <text>, which must survive.
    for (original, fixed) in [("  fix teh note\n", "fix the note"), ("  fix teh <text> tag\n", "fix the <text> tag")] {
        let expected = "  " + fixed + "\n"
        let wrapped = "<{TAG}>" + fixed + "</{TAG}>"
        let plain = try await echo(kind, wrapped).correct(original, settings: value, key: "test")
        #expect(plain == expected)
        let learned = try await echo(kind, wrapped + "\n<names>Joe</names>")
            .proofread(original, settings: value, key: "test", knownWords: [])
        #expect(learned.text == expected)
        #expect(learned.terms == ["Joe"])
        for broken in ["<{TAG}>" + fixed, fixed + "</{TAG}>", "Here: " + wrapped] {
            await #expect(throws: ProviderError.unusableReply) {
                try await echo(kind, broken).correct(original, settings: value, key: "test")
            }
        }
    }
}

@Test(arguments: httpProviders)
func namesAreParsedBeforeCleanupAndNeverCopied(_ kind: ProviderKind) async throws {
    let client = ProviderClient { _ in
        (try response(kind, "Ask Agrima about Typeee.\n<names>Agrima, Typeee</names>"), 200)
    }
    let result = try await client.proofread(
        "ask agrima about typeee.", settings: settings(kind), key: "test", knownWords: ["Typeee"]
    )
    #expect(result.terms == ["Agrima", "Typeee"])
    #expect(result.text == "Ask Agrima about Typeee.")
    #expect(try reply("Hi\n<names></names>", kind: kind, learning: true).terms.isEmpty)
    for bad in [
        "Hi", "Hi<names></names>", "Hi\n<names>Joe", "Hi\n<names>A,</names>",
        "Hi\n<names>A</names>\n<names>B</names>", "Hi\n<names>A</names>\nextra",
    ] {
        #expect(throws: ProviderError.unusableReply) { _ = try reply(bad, kind: kind, learning: true) }
    }
    #expect(throws: ProviderError.unsafeReply("Ask Sam at 3", .tokens)) {
        _ = try reply("Ask Sam at 3\n<names>Sam</names>", original: "Ask Sam at 2", kind: kind, learning: true)
    }
}
