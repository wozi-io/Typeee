import Foundation
import FoundationModels
import Synchronization

public enum AppleModelIssue: String, Sendable {
    case unsupported = "This Mac doesn’t support Apple Intelligence."
    case disabled = "Turn on Apple Intelligence in System Settings, then try again."
    case notReady = "Local model not ready. Check Siri’s language or wait for the download."
    case unavailable = "Apple Intelligence is unavailable. Try again later."
    case tooLong = "Too long for this model. Select less text or shorten your instructions."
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

/// Keeps the session the first tap prewarmed so the fix can use it. A new session would process the
/// instructions again, which measured about 90 ms slower. A session leaves this slot once and never
/// comes back, so every fix starts with an empty transcript and none is kept after it.
final class PrewarmedSession<Session: Sendable>: Sendable {
    private struct Held: Sendable {
        let rules: String
        let session: Session
        let since: ContinuousClock.Instant
    }
    private let held = Mutex<Held?>(nil)
    private let lifetime: Duration

    init(lifetime: Duration = .seconds(30)) {
        self.lifetime = lifetime
    }

    private func fresh(_ held: Held?, for rules: String) -> Session? {
        guard let held, held.rules == rules, ContinuousClock.now - held.since < lifetime else { return nil }
        return held.session
    }

    /// Prewarms the unused session already held for these rules, or a new one. Warming under the lock
    /// means a session the fix has taken is never touched again.
    func prewarm(rules: String, make: (String) -> Session, warm: (Session) -> Void) {
        held.withLock { held in
            let session = fresh(held, for: rules) ?? make(rules)
            warm(session)
            held = Held(rules: rules, session: session, since: .now)
        }
    }

    /// Hands over the held session only if it was prewarmed recently for exactly these rules.
    /// Known words or a changed tag change the rules. The slot empties either way.
    func take(rules: String) -> Session? {
        held.withLock { held in
            defer { held = nil }
            return fresh(held, for: rules)
        }
    }
}

struct AppleProofreader: Sendable {
    typealias Output = (text: String, terms: [String])
    typealias Preview = @Sendable (String) -> Void
    var timeout: Duration = .seconds(15)
    var availability: @Sendable () -> AppleModelIssue? = { AppleProofreader.issue }
    var generate: @Sendable (ProofreadingInput, Preview?) async throws -> Output = live
    var warm: @Sendable (String) -> Void = { rules in
        AppleProofreader.prewarmed.prewarm(rules: rules, make: AppleProofreader.makeSession) { $0.prewarm() }
    }

    static let prewarmed = PrewarmedSession<LanguageModelSession>()

    private static func makeSession(_ rules: String) -> LanguageModelSession {
        LanguageModelSession(model: SystemLanguageModel.default, instructions: rules)
    }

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

    /// Load the model and process the instructions ahead of a likely fix, which takes this session if
    /// its instructions still match. Runs off the caller's thread, which may be handling a key event.
    @discardableResult
    func prewarm(rules: String) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            guard availability() == nil else { return }
            warm(rules)
        }
    }

    private static func live(_ input: ProofreadingInput, preview: Preview?) async throws -> Output {
        // The system model runs on this Mac. Each fix gets a session with no transcript and never
        // reuses it: the one the first tap prewarmed for these exact rules, or a new one.
        let session = prewarmed.take(rules: input.rules) ?? makeSession(input.rules)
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
        // Even guided generation can echo the delimiters.
        let raw = try ProviderReply.withoutDelimiters(result.text, tag: input.tag)
        let fixed = try ProviderReply.checkedText(raw, original: input.text, preserveLayout: true)
        return (fixed, input.learning ? result.terms : [])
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
