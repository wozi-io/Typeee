import Foundation
import zlib

/// Bedrock ConverseStream uses the binary Amazon Event Stream format, not SSE.
/// https://smithy.io/2.0/aws/amazon-eventstream.html
struct ProviderBedrockStream {
    private typealias Object = [String: Any]
    private enum Phase { case initial, message, block, stopped, metadata }
    private var phase = Phase.initial
    private var block = 0
    private var frame: [UInt8] = []
    private var size = 0
    private var headerEnd = 0
    var complete: Bool { frame.isEmpty && (phase == .stopped || phase == .metadata) }

    mutating func append(_ byte: UInt8) throws -> String? {
        frame.append(byte)
        if frame.count == 12 {
            // Validate the prelude before trusting its lengths. The message CRC covers
            // everything including the prelude CRC, excluding only the final four bytes.
            guard checksum(8) == word(8) else { throw ProviderError.unusableReply }
            size = Int(word(0))
            headerEnd = 12 + Int(word(4))
            guard size <= ProviderStream.byteLimit, headerEnd <= size - 4 else {
                throw ProviderError.unusableReply
            }
        }
        guard frame.count == size else { return nil }
        defer { frame.removeAll(keepingCapacity: true) }
        guard checksum(size - 4) == word(size - 4) else { throw ProviderError.unusableReply }
        let headers = try Self.headers(frame[12..<headerEnd])
        switch headers[":message-type"] {
        case "exception", "error":
            switch headers[":exception-type"] ?? headers[":error-code"] {
            case "throttlingException": throw ProviderError.rateLimited
            case "validationException": throw ProviderError.badRequest
            case "serviceUnavailableException": throw ProviderError.server(503)
            case "internalServerException", "modelStreamErrorException": throw ProviderError.server(500)
            default: throw ProviderError.unusableReply
            }
        case "event": break
        default: throw ProviderError.unusableReply
        }
        guard let name = headers[":event-type"], headers[":exception-type"] == nil,
              headers[":error-code"] == nil,
              headers[":content-type"] == nil || headers[":content-type"] == "application/json",
              let body = try? JSONSerialization.jsonObject(with: Data(frame[headerEnd..<(size - 4)])) as? Object,
              body["error"] == nil else { throw ProviderError.unusableReply }
        return try receive(name, body)
    }

    private func word(_ offset: Int) -> UInt32 {
        frame.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private func checksum(_ length: Int) -> UInt32 {
        frame.withUnsafeBufferPointer { UInt32(crc32(0, $0.baseAddress, uInt(length))) }
    }

    // ConverseStream's protocol headers are UTF-8 strings. Never infer a type or
    // skip a malformed header, even when its enclosing frame has a valid CRC.
    private static func headers(_ raw: ArraySlice<UInt8>) throws -> [String: String] {
        var bytes = raw
        var result: [String: String] = [:]
        func string(_ count: Int) throws -> String {
            guard count > 0, count <= bytes.count,
                  let value = String(bytes: bytes.prefix(count), encoding: .utf8) else {
                throw ProviderError.unusableReply
            }
            bytes = bytes.dropFirst(count)
            return value
        }
        while let length = bytes.popFirst() {
            let key = try string(Int(length))
            guard result[key] == nil, bytes.popFirst() == 7,
                  let high = bytes.popFirst(), let low = bytes.popFirst() else { throw ProviderError.unusableReply }
            result[key] = try string(Int(high) << 8 | Int(low))
        }
        return result
    }

    private mutating func receive(_ name: String, _ body: Object) throws -> String? {
        switch (phase, name) {
        case (.initial, "messageStart"):
            guard body["role"] as? String == "assistant" else { throw ProviderError.unusableReply }
            phase = .message
        case (.message, "contentBlockDelta"), (.block, "contentBlockDelta"):
            // A text block begins with its first delta. A contentBlockStart for a
            // tool or other non-text operation is never an acceptable correction.
            guard body["contentBlockIndex"] as? Int == block, let delta = body["delta"] as? Object else {
                throw ProviderError.unusableReply
            }
            phase = .block
            return try Self.text(in: delta)
        case (.block, "contentBlockStop"):
            guard body["contentBlockIndex"] as? Int == block else { throw ProviderError.unusableReply }
            block += 1
            phase = .message
        case (.message, "messageStop"):
            guard block > 0, Self.finished(body) else { throw ProviderError.unusableReply }
            phase = .stopped
            return "" // Flush the last text update while the stream finishes.
        case (.stopped, "metadata"):
            phase = .metadata
        default: throw ProviderError.unusableReply
        }
        return nil
    }

    private static func finished(_ body: Object) -> Bool {
        switch body["stopReason"] as? String {
        case "end_turn", "stop_sequence": true
        default: false
        }
    }

    private static func text(in block: Object) throws -> String? {
        guard block.count == 1 else { throw ProviderError.unusableReply }
        if let text = block["text"] as? String { return text }
        if block["reasoningContent"] is Object || block["citation"] is Object { return nil }
        throw ProviderError.unusableReply
    }

    static func buffered(_ body: [String: Any]) throws -> String {
        guard finished(body), body["error"] == nil,
              let output = body["output"] as? Object, let message = output["message"] as? Object,
              message["role"] == nil || message["role"] as? String == "assistant",
              let blocks = message["content"] as? [Object] else { throw ProviderError.unusableReply }
        return try blocks.compactMap { try text(in: $0) }.joined()
    }
}
