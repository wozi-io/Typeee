import Foundation

/// Parse a single response. A preview can never substitute for a complete response.
struct ProviderStream {
    typealias Preview = @Sendable (String) -> Void
    private typealias Object = [String: Any]
    private enum Format { case undecided, json, events, bedrock }
    static let byteLimit = 2 * 1024 * 1024

    private let preview: Preview
    private var format = Format.undecided
    private var bedrock: ProviderBedrockStream?
    private var remaining = byteLimit
    private var line = Data()
    private var event = Data()
    private var afterCR = false
    private var stopped = false
    private var done = false
    private var content = ""
    private var lastPreview = ""
    private var nextPreview = ContinuousClock.now
    private var sawMarkup = false

    init(status: Int, kind: ProviderKind = .openAI, preview: @escaping Preview) throws {
        guard (200..<300).contains(status) else { throw ProviderError.http(status) }
        self.preview = preview
        if kind == .bedrock { bedrock = ProviderBedrockStream() }
    }

    mutating func append(_ byte: UInt8) throws {
        try Task.checkCancellation()
        guard remaining > 0 else { throw ProviderError.unusableReply }
        remaining -= 1
        if format == .undecided {
            if byte == 32 || byte == 9 || byte == 10 || byte == 13 { return }
            // Some providers honor the request but return an ordinary JSON response.
            format = byte == 123 ? .json : (bedrock == nil ? .events : .bedrock)
        }
        if format == .bedrock {
            if let fragment = try bedrock?.append(byte) {
                try appendText(fragment, stop: bedrock?.complete == true)
            }
        } else if format == .json {
            line.append(byte)
        } else if byte == 10 && afterCR {
            afterCR = false
        } else if byte == 10 || byte == 13 {
            afterCR = byte == 13
            try endLine()
        } else {
            afterCR = false
            line.append(byte)
        }
    }

    private mutating func endLine() throws {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            guard !event.isEmpty else { return }
            defer { event.removeAll(keepingCapacity: true) }
            if event == Data("[DONE]".utf8) {
                guard stopped else { throw ProviderError.unusableReply }
                done = true
            } else {
                try receive(event)
            }
            return
        }
        if line.first == 58 { return } // OpenRouter sends colon-prefixed keepalives.
        guard !done, line.starts(with: "data:".utf8) else { throw ProviderError.unusableReply }
        if !event.isEmpty { event.append(10) }
        let payload = line.dropFirst(5)
        event.append(contentsOf: payload.dropFirst(payload.first == 32 ? 1 : 0))
    }

    mutating func finish() throws -> String {
        try Task.checkCancellation()
        if format == .bedrock {
            guard bedrock?.complete == true else { throw ProviderError.unusableReply }
        } else if format == .json {
            try receive(line)
        } else {
            if !line.isEmpty { try endLine() }
            if !event.isEmpty { try endLine() }
            guard done else { throw ProviderError.unusableReply }
        }
        guard stopped, !content.isEmpty else { throw ProviderError.unusableReply }
        return content
    }

    private mutating func receive(_ data: Data) throws {
        guard let body = try? JSONSerialization.jsonObject(with: data) as? Object else {
            throw ProviderError.unusableReply
        }
        if let error = body["error"] as? Object, let code = error["code"] as? Int, code >= 400 {
            throw ProviderError.http(code)
        }
        if bedrock != nil {
            try appendText(ProviderBedrockStream.buffered(body), stop: true)
            return
        }
        guard Self.isTextOnly(body), let choices = body["choices"] as? [Object] else {
            throw ProviderError.unusableReply
        }
        // OpenAI sends an empty choices array for usage. OpenRouter repeats a content-free stop.
        let usage = format == .events && stopped && body["usage"] is Object
        if usage && choices.isEmpty { return }
        guard choices.count == 1, let choice = choices.first, Self.isTextOnly(choice),
              choice["index"] == nil || choice["index"] as? Int == 0,
              let message = choice[format == .events ? "delta" : "message"] as? Object,
              Self.isTextOnly(message), message["role"] == nil || message["role"] as? String == "assistant"
        else { throw ProviderError.unusableReply }

        let reason = choice["finish_reason"]
        let stop = reason as? String == "stop"
        let raw = message["content"]
        let fragment = raw as? String ?? ""
        guard stop || (format == .events && (reason == nil || reason is NSNull)),
              raw == nil || raw is NSNull || raw is String,
              !stopped || (usage && stop && fragment.isEmpty) else { throw ProviderError.unusableReply }

        try appendText(fragment, stop: stop)
    }

    private mutating func appendText(_ fragment: String, stop: Bool) throws {
        stopped = stop
        content += fragment
        guard content.utf8.count <= 64 * 1024 else { throw ProviderError.unusableReply }
        if format != .json { publish(force: stop) }
    }

    private static func isTextOnly(_ object: Object) -> Bool {
        ["error", "refusal", "tool_calls", "function_call"].allSatisfy {
            object[$0] == nil || object[$0] is NSNull
        }
    }

    private mutating func publish(force: Bool) {
        let now = ContinuousClock.now
        guard !sawMarkup, force || now >= nextPreview else { return }
        // Stop before the first markup byte, even if a <names> tag spans multiple events.
        let prefix = content.utf8.prefix { $0 != 60 && $0 != 62 && $0 != 96 }
        sawMarkup = prefix.endIndex != content.utf8.endIndex
        // Trailing whitespace tells the preview that the last word is complete.
        let visible = String(decoding: prefix, as: UTF8.self)
        guard visible != lastPreview, visible.contains(where: { !$0.isWhitespace }) else { return }
        lastPreview = visible
        nextPreview = now + .milliseconds(32)
        preview(visible)
    }
}
