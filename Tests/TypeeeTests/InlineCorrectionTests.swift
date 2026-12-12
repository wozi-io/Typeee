import AppKit
import Testing
import TypeeeCore
@testable import Typeee

@MainActor
struct InlineCorrectionTests {
    @Test func partialKeepsTheUntouchedEndOfTheField() {
        #expect(ProviderProgress.intermediate(original: "teh example", snapshot: "the exam") == "the example")
        #expect(ProviderProgress.intermediate(original: "I recieved the file.", snapshot: "I received the f") == "I received the file.")
        #expect(ProviderProgress.intermediate(original: "teh sample 🪴\nNext", snapshot: "the sam") == "the sample 🪴\nNext")
        #expect(ProviderProgress.intermediate(original: "普通的句子。", snapshot: "自然的句") == "自然的句子。")
        #expect(ProviderProgress.intermediate(original: "teh example", snapshot: "the") == nil)
        #expect(ProviderProgress.intermediate(original: "teh meeting moved", snapshot: "the street") == nil)
        #expect(ProviderProgress.intermediate(original: "teh 👋🏾 example", snapshot: "the exam") == nil)
        #expect(ProviderProgress.intermediate(original: "  teh example\t", snapshot: "the exam") == "  the example\t")
        #expect(ProviderProgress.intermediate(original: "unchanged", snapshot: "uncha") == nil)
        #expect(ProviderProgress.intermediate(original: "two lines", snapshot: "<names>first") == nil)
        #expect(ProviderProgress.intermediate(original: "teh example", snapshot: "the 33 exam") == nil)
        #expect(ProviderProgress.intermediate(original: "teh example", snapshot: "the\nexam") == nil)
        #expect(ProviderProgress.intermediate(original: "teh example", snapshot: "the exam<na") == nil)
        #expect(ProviderProgress.intermediate(original: "a example", snapshot: String(repeating: "a", count: 33_000)) == nil)
    }

    @Test func bufferedReplyCanRevealSeparateCorrectionsInOrder() {
        #expect(ProviderProgress.firstChange(original: "teh sample has erors", final: "the sample has errors") == "the sample has erors")
        #expect(ProviderProgress.firstChange(original: "teh sample", final: "the sample") == nil)
    }

    @Test func multipleUpdatesRebaseOnTheLastVerifiedRange() async throws {
        let original = "teh first eror in tis message"
        let field = InlineField(original)
        let flow = InlineCorrection(field.target())
        let response = try await flow.receive { publish in
            publish("the fir")
            let until = ContinuousClock.now + .seconds(3)
            while field.history.count < 1 && .now < until { await Task.yield() }
            #expect(field.value == "the first eror in tis message")
            publish("the first error in ti")
            while field.history.count < 2 && .now < until { await Task.yield() }
            #expect(field.value == "the first error in tis message")
            return ("the first error in this message", [])
        }
        let after = try await flow.complete(with: response.0)
        #expect(field.value == response.0)
        #expect(field.history.count == 3)
        _ = try await after.write(original)
        #expect(field.value == original)
    }

    @Test func bufferedCorrectionChangesActualTextAndUndoRestoresIt() async throws {
        let original = "teh sample has erors"
        let field = InlineField(original)
        let flow = InlineCorrection(field.target())
        let response = try await flow.receive { _ in ("the sample has errors", []) }
        let after = try await flow.complete(with: response.0)
        #expect(field.history == ["the sample has erors", "the sample has errors"])
        _ = try await after.write(original)
        #expect(field.value == original)
    }

    @Test func failedRollbackIsNeverSentTwice() async throws {
        let field = InlineField("teh example")
        let flow = InlineCorrection(field.target())
        _ = try await flow.receive { publish in
            publish("the exam")
            let until = ContinuousClock.now + .seconds(2)
            while field.history.isEmpty && .now < until { await Task.yield() }
            return ("teh example", [])
        }
        field.rejectWrite = true
        #expect(await flow.rollback() == false)
        #expect(await flow.rollback() == false)
        #expect(field.attempts == 2)
    }

    @Test func neverRollsBackOverAnExternalEdit() async throws {
        let field = InlineField("teh example")
        let flow = InlineCorrection(field.target())
        _ = try await flow.receive { publish in
            publish("the exam")
            let until = ContinuousClock.now + .seconds(2)
            while field.history.isEmpty && .now < until { await Task.yield() }
            return ("the example", [])
        }
        field.value += "!"
        #expect(await flow.rollback() == false)
        #expect(field.value == "the example!")
    }
}

@MainActor
private final class InlineField {
    var value: String
    var history = [String]()
    var attempts = 0
    var rejectWrite = false
    init(_ value: String) { self.value = value }

    func target() -> Target {
        let snapshot = value
        return Target(text: snapshot, frame: nil, application: "test", isSelection: true,
                      verify: { [self] in
            guard value == snapshot else { throw EditorError.changed }
        }, write: { [self] text in
            guard value == snapshot else { throw EditorError.changed }
            attempts += 1
            if rejectWrite { throw EditorError.unexpectedResult }
            value = text
            history.append(text)
            return target()
        })
    }
}

