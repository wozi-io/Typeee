import Foundation
import Synchronization
import Testing
@testable import TypeeeCore

private func bedrock() -> ProviderSettings {
    var settings = ProviderSettings()
    settings.kind = .bedrock
    settings.model = "us.synthetic.model-v1:0"
    return settings
}

// Independently construct the wire format, including both big-endian checksums.
private func frame(_ name: String, _ json: String, type: String = "event", headerType: UInt8 = 7) -> Data {
    func word(_ number: UInt32) -> Data {
        withUnsafeBytes(of: number.bigEndian) { Data($0) }
    }
    func checksum(_ bytes: Data) -> Data {
        var crc = UInt32.max
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = crc & 1 == 0 ? crc >> 1 : (crc >> 1) ^ 0xedb88320
            }
        }
        return word(~crc)
    }
    var headers = Data()
    let label = type == "event" ? ":event-type" : ":exception-type"
    for (key, value) in [(":message-type", type), (label, name), (":content-type", "application/json")] {
        headers.append(UInt8(key.utf8.count))
        headers.append(contentsOf: key.utf8)
        headers.append(contentsOf: [headerType, 0, UInt8(value.utf8.count)])
        headers.append(contentsOf: value.utf8)
    }
    let size = 16 + headers.count + json.utf8.count
    let prelude = word(UInt32(size)) + word(UInt32(headers.count))
    let message = prelude + checksum(prelude) + headers + Data(json.utf8)
    return message + checksum(message)
}

private let begin = frame("messageStart", #"{"role":"assistant"}"#)
private let hello = frame("contentBlockDelta", #"{"contentBlockIndex":0,"delta":{"text":"Hello "}}"#)
private let blockStop = frame("contentBlockStop", #"{"contentBlockIndex":0}"#)
private let end = frame("messageStop", #"{"stopReason":"end_turn"}"#)
private let metadata = frame("metadata", #"{"usage":{"inputTokens":10},"trace":{"text":"private"}}"#)

private func bedrockFixture(_ data: Data) -> ProviderClient {
    ProviderClient { _ in (data, 200) }
}

@Test func bedrockStreamUsesConverseStreamAndKeepsOnlyText() async throws {
    let reasoning = frame("contentBlockDelta", #"{"contentBlockIndex":0,"delta":{"reasoningContent":{"text":"private"}}}"#)
    let body = begin + reasoning + blockStop
        + frame("contentBlockDelta", #"{"contentBlockIndex":1,"delta":{"text":"Hello "}}"#)
        + frame("contentBlockDelta", #"{"contentBlockIndex":1,"delta":{"text":"🦦\n<names>Example</names>"}}"#)
        + frame("contentBlockStop", #"{"contentBlockIndex":1}"#)
        + end + metadata
    let calls = Mutex(0)
    let previews = Mutex<[String]>([])
    let client = ProviderClient { request in
        calls.withLock { $0 += 1 }
        #expect(request.url?.path == "/model/us.synthetic.model-v1:0/converse-stream")
        #expect(request.url?.host == "bedrock-runtime.us-east-1.amazonaws.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        #expect(request.timeoutInterval == 15)
        let data = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(payload.keys) == ["messages", "system"])
        return (body, 200)
    }
    let result = try await client.proofread("helo 🦦", settings: bedrock(), key: "fixture", knownWords: []) { text in
        previews.withLock { $0.append(text) }
    }
    #expect(calls.withLock { $0 } == 1)
    #expect(previews.withLock { $0 } == ["Hello ", "Hello 🦦\n"])
    #expect(result.text == "Hello 🦦")
    #expect(result.terms == ["Example"])
}

@Test func bedrockStreamValidatesPreludeAndFrameBeforePublishing() async {
    for index in [0, 8, 14, hello.count - 1] {
        var damaged = hello
        damaged[index] ^= 1
        let wire = begin + damaged + blockStop + end
        await #expect(throws: ProviderError.unusableReply) {
            try await bedrockFixture(wire).correct("helo", settings: bedrock(), key: "fixture") { _ in
                Issue.record("Corrupted event published a draft")
            }
        }
    }
}

@Test func bedrockStreamRejectsToolsErrorsAndInvalidBoundaries() async {
    let toolStart = frame("contentBlockStart", #"{"contentBlockIndex":0,"start":{"toolUse":{}}}"#)
    let toolDelta = frame("contentBlockDelta", #"{"contentBlockIndex":0,"delta":{"toolUse":{}}}"#)
    let invalidHeader = frame("contentBlockDelta", #"{"contentBlockIndex":0,"delta":{"text":"Hi"}}"#, headerType: 6)
    let wrongIndex = frame("contentBlockStop", #"{"contentBlockIndex":1}"#)
    let cases: [[Data]] = [
        [hello, blockStop, end], [begin, hello, blockStop], [begin, hello, end],
        [begin, hello, wrongIndex, end], [begin, hello, blockStop, end, hello],
        [begin, toolStart, hello, blockStop, end], [begin, toolDelta, hello, blockStop, end],
        [begin, invalidHeader, hello, blockStop, end], [begin, hello, blockStop, end, Data(metadata.dropLast())],
    ]
    for frames in cases {
        let wire = frames.reduce(into: Data()) { $0.append($1) }
        await #expect(throws: ProviderError.unusableReply) {
            try await bedrockFixture(wire).correct("helo", settings: bedrock(), key: "fixture") { _ in }
        }
    }
    let limited = frame("throttlingException", #"{"message":"private"}"#, type: "exception")
    await #expect(throws: ProviderError.rateLimited) {
        try await bedrockFixture(begin + hello + limited).correct("helo", settings: bedrock(), key: "fixture") { _ in }
    }
}

@Test(arguments: ["max_tokens", "content_filtered", "tool_use", "guardrail_intervened", "unknown"])
func bedrockStreamRequiresNormalStop(_ reason: String) async {
    let wire = begin + hello + blockStop + frame("messageStop", #"{"stopReason":"\#(reason)"}"#)
    await #expect(throws: ProviderError.unusableReply) {
        try await bedrockFixture(wire).correct("helo", settings: bedrock(), key: "fixture") { _ in }
    }
}

@Test func bedrockStreamAcceptsBufferedJSONAndChecksProtectedTokens() async throws {
    let json = #"{"stopReason":"end_turn","output":{"message":{"content":[{"text":"At 5."}]}}}"#
    let client = bedrockFixture(Data(json.utf8))
    let result = try await client.correct("at 5", settings: bedrock(), key: "fixture") { _ in
        Issue.record("Buffered response invented a draft")
    }
    #expect(result == "At 5.")
    await #expect(throws: ProviderError.unsafeReply("At 5.", .tokens)) {
        try await client.correct("at 6", settings: bedrock(), key: "fixture") { _ in }
    }
}
