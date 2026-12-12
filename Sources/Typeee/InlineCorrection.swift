import Foundation
import TypeeeCore

/// One request owns one evolving range. Only a verified edit advances
/// destination. Never recapture a field as the stream progresses.
@MainActor
final class InlineCorrection {
    let original: Target
    private(set) var destination: Target
    private(set) var displayed: String
    private(set) var interrupted = false
    private(set) var silent = false
    private var writing = false
    private var uncertain = false
    private var rollbackAttempted = false
    private var finishedReceiving = false
    private var didStream = false
    private var failure: Error?
    private var worker: Task<Void, Never>?
    private var continuation: AsyncStream<String>.Continuation?
    var allowPartial: (String) -> Bool = { _ in true }
    var canEdit: () -> Bool = { true }

    init(_ target: Target) {
        original = target
        destination = target
        displayed = target.text
    }

    var needsRecovery: Bool {
        writing || uncertain || !displayed.utf8.elementsEqual(original.text.utf8)
    }

    func interrupt(silent: Bool) {
        interrupted = true
        self.silent = self.silent || silent
        closeInput()
    }

    private func closeInput() {
        finishedReceiving = true
        continuation?.finish()
        // Allow an in-flight paste and its clipboard restoration to settle.
        if !writing { worker?.cancel() }
    }

    func receive(_ request: (@Sendable @escaping (String) -> Void) async throws -> (String, [String])) async throws -> (String, [String]) {
        let (updates, sink) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation = sink
        worker = Task { [weak self] in
            for await snapshot in updates {
                guard let self, !self.finishedReceiving, !Task.isCancelled else { break }
                guard let candidate = ProviderProgress.intermediate(original: self.original.text, snapshot: snapshot),
                      self.allowPartial(candidate), !self.displayed.utf8.elementsEqual(candidate.utf8) else { continue }
                do {
                    try await self.advance(to: candidate, partial: true)
                } catch {
                    self.failure = error
                    sink.finish()
                    break
                }
                guard !self.finishedReceiving else { break }
                // Never queue a backlog of keystrokes or pastes.
                do { try await Task.sleep(for: .milliseconds(115)) } catch { break }
            }
        }
        let result: Result<(String, [String]), Error>
        do { result = .success(try await request { text in sink.yield(text) }) }
        catch { result = .failure(error) }
        closeInput()
        await worker?.value
        worker = nil
        continuation = nil
        try Task.checkCancellation()
        if let failure { throw failure }
        return try result.get()
    }

    private func advance(to text: String, partial: Bool) async throws {
        try Task.checkCancellation()
        guard !interrupted, canEdit() else { throw EditorError.cancelled }
        guard !displayed.utf8.elementsEqual(text.utf8) else { return }
        try destination.verify()
        writing = true
        defer { writing = false }
        do {
            let next: Target
            if let increment = destination.increment {
                next = try await increment(text) { [weak self] in
                    guard let self else { return false }
                    return !self.interrupted && self.canEdit()
                }
            } else {
                next = try await destination.write(text)
            }
            destination = next
            displayed = text
            if partial {
                WriteTrace.note(didStream ? .streamStep : .firstPreview)
                didStream = true
            }
        } catch {
            if error as? EditorError == .unexpectedResult || error is CancellationError { uncertain = true }
            throw error
        }
    }

    func complete(with final: String) async throws -> Target {
        // Very short streams and buffered providers may finish before the
        // first usable prefix. Split only genuine, separate word edits.
        if !didStream, let first = ProviderProgress.firstChange(original: original.text, final: final),
           allowPartial(first) {
            try await advance(to: first, partial: true)
            try await Task.sleep(for: .milliseconds(45))
        }
        try await advance(to: final, partial: false)
        try Task.checkCancellation()
        guard !interrupted, canEdit() else { throw EditorError.cancelled }
        if let finish = destination.finish {
            destination = try await finish()
        } else {
            try destination.verify()
        }
        return destination
    }

    /// On failure, rollback is allowed only when the exact last state is
    /// still focused. A changed editor is left alone for manual recovery.
    func rollback() async -> Bool {
        closeInput()
        await worker?.value
        guard needsRecovery else { return true }
        guard !writing, !uncertain, !rollbackAttempted else { return false }
        rollbackAttempted = true
        do {
            try destination.verify()
            destination = try await destination.write(original.text)
            displayed = original.text
            try await original.restoreSelection?(destination)
            WriteTrace.note(.rolledBack)
            return true
        } catch {
            uncertain = true
            return false
        }
    }
}

