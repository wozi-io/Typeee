import Foundation
import FoundationModels

public enum AppleModelIssue: String, Sendable {
    case unsupported = "This Mac doesn’t support Apple Intelligence."
    case disabled = "Turn on Apple Intelligence in System Settings, then try again."
    case notReady = "Local model not ready. Check Siri’s language or wait for the download."
    case unavailable = "Apple Intelligence is unavailable. Try again later."
    case tooLong = "This exceeds the model’s context. Select less text or shorten your instructions."
    case language = "Apple Intelligence doesn’t support this language."
    case declined = "Apple Intelligence declined this text. Nothing was changed."
    case failed = "Apple Intelligence couldn’t proofread this text. Try again."
}

// Keep the learning schema separate. A normal fix never asks for names.
@Generable
private struct AppleCorrection {
    @Guide(description: "The corrected text without the input delimiters. Keep every emoji and blank line.")
    let correctedText: String
}

@Generable
private struct AppleCorrectionWithTerms {
    @Guide(description: "The corrected text without the input delimiters. Keep every emoji and blank line.")
    let correctedText: String
    @Guide(description: "Names and specialist terms copied exactly from the input.")
    let terms: [String]
}

struct AppleProofreader: Sendable {
    typealias Output = (text: String, terms: [String])
    typealias Preview = @Sendable (String) -> Void
    var timeout: Duration = .seconds(15)
    var availability: @Sendable () -> AppleModelIssue? = { AppleProofreader.issue }
    var generate: @Sendable (ProofreadingInput, Preview?) async throws -> Output = live

    static var issue: AppleModelIssue? { issue(for: SystemLanguageModel.default.availability) }

    static func issue(for availability: SystemLanguageModel.Availability) -> AppleModelIssue? {
        switch availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): .unsupported
        case .unavailable(.appleIntelligenceNotEnabled): .disabled
        case .unavailable(.modelNotReady): .notReady
        case .unavailable: .unavailable
        @unknown default: .unavailable
        }
    }

    private static func live(_ input: ProofreadingInput, preview: Preview?) async throws -> Output {
        // The system model runs on this Mac. Never retain a session's transcript across fixes.
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: input.rules)
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        func response<Value: Generable>(
            _ type: Value.Type, text: (Value.PartiallyGenerated) -> String?
        ) async throws -> Value {
            guard let preview else {
                return try await session.respond(to: input.content, generating: type, options: options).content
            }
            let stream = session.streamResponse(to: input.content, generating: type, options: options)
            for try await snapshot in stream {
                try Task.checkCancellation()
                if let corrected = text(snapshot.content) { preview(corrected) }
            }
            // A partial may be absent or incomplete. Collect the typed result of this same request.
            try Task.checkCancellation()
            return try await stream.collect().content
        }

        if input.learning {
            let result = try await response(AppleCorrectionWithTerms.self) { $0.correctedText }
            return (result.correctedText, result.terms)
        }
        let result = try await response(AppleCorrection.self) { $0.correctedText }
        return (result.correctedText, [])
    }

    private enum Update: Sendable {
        case snapshot(String)
        case complete(Output)
    }

    private func generateBeforeDeadline(_ input: ProofreadingInput, preview: Preview?) async throws -> Output {
        // A task group would wait for generation to exit even after cancellation.
        // Keep room for the latest snapshot and final output, and detach late updates on exit.
        let deadline = ContinuousClock.now + timeout
        let (stream, reply) = AsyncThrowingStream<Update, any Error>.makeStream(bufferingPolicy: .bufferingNewest(2))
        let emit: Preview?
        if preview != nil {
            emit = { reply.yield(.snapshot($0)) }
        } else {
            emit = nil
        }
        let worker = Task {
            do {
                try Task.checkCancellation()
                if let issue = availability() { throw ProviderError.onDevice(issue) }
                let output = try await generate(input, emit)
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw ProviderError.timeout }
                reply.yield(.complete(output))
            } catch {
                reply.finish(throwing: error)
            }
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            reply.finish(throwing: ProviderError.timeout)
        }
        defer {
            reply.finish()
            worker.cancel()
            timer.cancel()
        }
        var previous = ""
        for try await update in stream {
            try Task.checkCancellation()
            switch update {
            case .snapshot(let text):
                // Learning can keep producing terms after correctedText has stopped changing.
                guard !text.isEmpty, text != previous, ContinuousClock.now < deadline else { continue }
                previous = text
                preview?(text)
            case .complete(let output): return output
            }
        }
        throw CancellationError()
    }

    func correct(_ input: ProofreadingInput, preview: Preview? = nil) async throws -> Output {
        let result: Output
        do {
            result = try await generateBeforeDeadline(input, preview: preview)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw CancellationError() }
            if let error = error as? ProviderError { throw error }
            if let issue = availability() { throw ProviderError.onDevice(issue) }
            throw Self.failure(error)
        }
        try Task.checkCancellation()
        // Even guided generation can echo the delimiter. Remove only the pair we supplied.
        let start = "<\(input.tag)>", end = "</\(input.tag)>"
        var raw = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix(start), raw.hasSuffix(end) {
            raw = String(raw.dropFirst(start.count).dropLast(end.count))
        }
        guard !raw.contains(start), !raw.contains(end) else { throw ProviderError.unusableReply }
        let fixed = try ProviderReply.checkedText(raw, original: input.text)
        guard fixed.filter(Self.isEmojiOrLineBreak) == input.text.filter(Self.isEmojiOrLineBreak) else {
            throw ProviderError.unsafeReply(fixed)
        }
        return (fixed, input.learning ? result.terms : [])
    }

    private static func isEmojiOrLineBreak(_ character: Character) -> Bool {
        if character.isNewline { return true }
        let scalars = character.unicodeScalars
        guard let first = scalars.first, first.properties.isEmoji else { return false }
        // Digits, # and * are emoji bases, but only qualify here in a sequence.
        return !first.isASCII || scalars.count > 1
    }

    // Framework diagnostics can contain parts of the prompt. Only expose known messages.
    private static func failure(_ error: any Error) -> ProviderError {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            if case SystemLanguageModel.Error.assetsUnavailable = error { return .onDevice(.notReady) }
            if let error = error as? LanguageModelError {
                switch error {
                case .contextSizeExceeded: return .onDevice(.tooLong)
                case .unsupportedLanguageOrLocale: return .onDevice(.language)
                case .guardrailViolation, .refusal: return .onDevice(.declined)
                case .rateLimited: return .rateLimited
                case .timeout: return .timeout
                default: return .onDevice(.failed)
                }
            }
        }
        #endif
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .assetsUnavailable: return .onDevice(.notReady)
            case .exceededContextWindowSize: return .onDevice(.tooLong)
            case .unsupportedLanguageOrLocale: return .onDevice(.language)
            case .guardrailViolation, .refusal: return .onDevice(.declined)
            case .rateLimited: return .rateLimited
            default: break
            }
        }
        return .onDevice(.failed)
    }
}
