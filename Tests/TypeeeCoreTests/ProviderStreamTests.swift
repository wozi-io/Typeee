import Foundation
import Synchronization
import Testing
@testable import TypeeeCore

private func remote(_ base: String = "https://api.openai.com/v1") -> ProviderSettings {
    var settings = ProviderSettings()
    settings.baseURL = base
    settings.model = "example"
    return settings
}

private func isStreaming(_ request: URLRequest) throws -> Bool? {
    let data = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    return body["stream"] as? Bool
}

private func event(_ json: String) -> String { "data: \(json)\n\n" }
private let first = event(#"{"choices":[{"index":0,"delta":{"role":"assistant","content":"Hello"},"finish_reason":null}]}"#)
private let stop = event(#"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
private let done = event("[DONE]")
private let plain = #"{"choices":[{"message":{"content":"Hello"},"finish_reason":"stop"}]}"#

private func fixture(_ text: String, status: Int = 200) -> ProviderClient {
    ProviderClient { _ in (Data(text.utf8), status) }
}

@Test(arguments: ["https://api.openai.com/v1", "https://openrouter.ai/api/v1/chat/completions/"])
func streamIsOptInAndKeepsLearningOutOfPreviews(_ base: String) async throws {
    let calls = Mutex(0)
    let previews = Mutex<[String]>([])
    let client = ProviderClient { request in
        calls.withLock { $0 += 1 }
        let streaming = try isStreaming(request)
        #expect(streaming == true)
        #expect(request.timeoutInterval == 15)
        let body = ": OPENROUTER PROCESSING\n\n" + first
            + event(#"{"choices":[{"delta":{"content":" 👋\n<na"}}]}"#)
            + event(#"{"choices":[{"delta":{"content":"mes>Example</names>"}}]}"#)
            + stop
            + (base.contains("openrouter")
                ? event(#"{"usage":{},"choices":[{"delta":{"content":""},"finish_reason":"stop"}]}"#)
                : event(#"{"choices":[],"usage":{}}"#))
            + done
        return (Data(body.replacing("\n", with: "\r\n").utf8), 200)
    }
    let settings = remote(base)
    #expect(try isStreaming(settings.request("helo", key: "test")) == false)
    let result = try await client.proofread("helo 👋", settings: settings, key: "test", knownWords: []) { text in
        previews.withLock { $0.append(text) }
    }
    #expect(calls.withLock { $0 } == 1)
    #expect(previews.withLock { $0 } == ["Hello", "Hello 👋\n"])
    #expect(result.text == "Hello 👋")
    #expect(result.terms == ["Example"])
}

@Test func multipleChoicesUseOneBufferedRequestAndReturnTheFirstResult() async throws {
    var settings = remote()
    settings.extraJSON = #"{"n":2}"#
    let calls = Mutex(0)
    let client = ProviderClient { request in
        calls.withLock { $0 += 1 }
        let streaming = try isStreaming(request)
        #expect(streaming == false)
        let choices = #"{"choices":[{"message":{"content":"Hello"}},{"message":{"content":"Hi"}}]}"#
        return (Data(choices.utf8), 200)
    }
    let result = try await client.correct("helo", settings: settings, key: "test") { _ in
        Issue.record("Multiple choices should never be combined in a preview")
    }
    #expect(calls.withLock { $0 } == 1)
    #expect(result == "Hello")
}

@Test func singleChoiceStreamPreservesWordBoundaries() async throws {
    var settings = remote()
    settings.extraJSON = #"{"n":1}"#
    let previews = Mutex<[String]>([])
    let body = event(#"{"choices":[{"delta":{"content":"Hello "}}]}"#)
        + event(#"{"choices":[{"delta":{"content":"world!"}}]}"#) + stop + done
    let result = try await fixture(body).correct("helo world", settings: settings, key: "test") { text in
        previews.withLock { $0.append(text) }
    }
    #expect(previews.withLock { $0 } == ["Hello ", "Hello world!"])
    #expect(result == "Hello world!")
}

@Test(arguments: ["https://example.org/api/v1", "http://localhost:8000/v1"])
func customOpenAIEndpointsUseTheSameStream(_ base: String) async throws {
    let previews = Mutex<[String]>([])
    let client = ProviderClient { request in
        let streaming = try isStreaming(request)
        #expect(streaming == true)
        #expect(request.url?.absoluteString == base + "/chat/completions")
        return (Data((first + stop + done).utf8), 200)
    }
    let result = try await client.correct("helo", settings: remote(base), key: "test") { text in
        previews.withLock { $0.append(text) }
    }
    #expect(result == "Hello")
    #expect(previews.withLock { $0 } == ["Hello"])
}

@Test(arguments: [#"{"modalities":["text","audio"]}"#, #"{"best_of":2}"#, #"{"response_format":{"type":"json_schema"}}"#])
func incompatibleOptionsKeepBufferedTransport(_ options: String) async throws {
    var settings = remote()
    settings.extraJSON = options
    let client = ProviderClient { request in
        let streaming = try isStreaming(request)
        #expect(streaming == false)
        return (Data(plain.utf8), 200)
    }
    let result = try await client.correct("helo", settings: settings, key: "test") { _ in
        Issue.record("Incompatible options unexpectedly streamed")
    }
    #expect(result == "Hello")
}

@Test func streamAcceptsPlainJSONInTheSameRequest() async throws {
    let calls = Mutex(0)
    let client = ProviderClient { request in
        calls.withLock { $0 += 1 }
        let streaming = try isStreaming(request)
        #expect(streaming == true)
        return (Data((" \r\n" + plain).utf8), 200)
    }
    let result = try await client.correct(" helo ", settings: remote(), key: "test") { _ in
        Issue.record("A complete JSON response should not invent previews")
    }
    #expect(result == " Hello ")
    #expect(calls.withLock { $0 } == 1)
}

// The setup test reads a buffered reply. A live fix may get the same JSON for a streaming request.
@Test(arguments: [
    (#"{"message":{"content":"Hello"},"finish_reason":"stop"}"#, true),
    (#"{"message":{"content":"Hello"}}"#, true),
    (#"{"message":{"content":"Hello"},"finish_reason":"eos_token"}"#, true),
    (#"{"message":{"role":"assistant","content":"Hello","tool_calls":[]},"finish_reason":"stop"}"#, true),
    (#"{"message":{"content":"Hello","tool_calls":[{}]},"finish_reason":"stop"}"#, false),
    (#"{"message":{"content":"Hello"},"finish_reason":"length"}"#, false),
    (#"{"message":{"content":"Hello"},"finish_reason":"model_length"}"#, false),
    (#"{"message":{"role":"user","content":"Hello"},"finish_reason":"stop"}"#, false),
])
func setupTestAndLiveFixAgreeOnAJSONReply(_ choice: String, usable: Bool) async throws {
    let client = fixture(#"{"choices":[\#(choice)]}"#)
    let setup = try? await client.correct("helo", settings: remote(), key: "test")
    let live = try? await client.correct("helo", settings: remote(), key: "test") { _ in }
    #expect(setup == (usable ? "Hello" : nil))
    #expect(live == setup)
}

@Test func streamAcceptsOtherNormalFinishesAndEmptyToolCalls() async throws {
    let body = event(#"{"choices":[{"delta":{"content":"Hello","tool_calls":[]},"finish_reason":null}]}"#)
        + event(#"{"choices":[{"delta":{},"finish_reason":"eos_token"}]}"#) + done
    #expect(try await fixture(body).correct("helo", settings: remote(), key: "test") { _ in } == "Hello")
}

@Test func streamHandlesMultilineEventsAndValidatesTheCompleteOutput() async throws {
    let body = "data: {\"choices\":\ndata: [{\"delta\":{\"content\":\"At 6.\"}}]}\n\n" + stop + done
    await #expect(throws: ProviderError.unsafeReply("At 6.", .tokens)) {
        try await fixture(body).correct("at 5", settings: remote(), key: "test") { _ in }
    }
    await #expect(throws: ProviderError.unusableReply) {
        try await fixture(first + stop + done).proofread("helo", settings: remote(), key: "test", knownWords: []) { _ in }
    }
}

@Test func streamRejectsIncompleteAndUnsafeEnvelopes() async {
    for body in [
        first, first + stop, first + done, stop + done, first + stop + first + done,
        first + event("not-json") + stop + done,
        first + event(#"{"choices":[{"delta":{},"finish_reason":"length"}]}"#) + done,
        first + event(#"{"choices":[{"delta":{},"finish_reason":"model_length"}]}"#) + done,
        first + event(#"{"choices":[{"delta":{"refusal":"no"}}]}"#) + stop + done,
        first + event(#"{"choices":[{"delta":{"tool_calls":[{}]}}]}"#) + stop + done,
        first + event(#"{"choices":[{"delta":{"function_call":{}}}]}"#) + stop + done,
        first + event(#"{"choices":[{"error":{"message":"bad"},"delta":{}}]}"#) + stop + done,
        first + event(#"{"choices":[{"index":1,"delta":{"content":"other"}}]}"#) + stop + done,
    ] {
        await #expect(throws: ProviderError.unusableReply) {
            try await fixture(body).correct("helo", settings: remote(), key: "test") { _ in }
        }
    }
}

@Test func streamLimitsSizeAndMapsHTTPAndMidstreamErrors() async throws {
    for (status, error) in [(307, ProviderError.redirect), (401, .unauthorized), (429, .rateLimited), (503, .server(503))] {
        await #expect(throws: error) {
            try await fixture(first + stop + done, status: status).correct("helo", settings: remote(), key: "test") { _ in
                Issue.record("HTTP error body reached the preview")
            }
        }
    }
    let limited = first + event(#"{"error":{"code":429}}"#) + done
    await #expect(throws: ProviderError.rateLimited) {
        try await fixture(limited).correct("helo", settings: remote(), key: "test") { _ in }
    }
    var parser = try ProviderStream(status: 200) { _ in }
    #expect(throws: ProviderError.unusableReply) {
        for _ in 0...(2 * 1024 * 1024) { try parser.append(32) }
    }
}

@Test func streamHandlesEmptyThoughtPrefixWithoutStallingPreviews() async throws {
    let previews = Mutex<[String]>([])
    let body = event(#"{"choices":[{"delta":{"content":"<|channel>th"}}]}"#)
        + event(#"{"choices":[{"delta":{"content":"ought\n<channel|>"}}]}"#)
        + event(#"{"choices":[{"delta":{"content":"Hello "}}]}"#)
        + event(#"{"choices":[{"delta":{"content":"world!"}}]}"#)
        + stop + done
    let result = try await fixture(body).correct("helo world", settings: remote("http://127.0.0.1:8080/v1"), key: "") { text in
        previews.withLock { $0.append(text) }
    }
    #expect(result == "Hello world!")
    #expect(previews.withLock { $0 } == ["Hello ", "Hello world!"])
}

@Test func streamCancellationDuringPreviewPreventsReplacement() async {
    let task = Task {
        try await fixture(first + stop + done).correct("helo", settings: remote(), key: "test") { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}
