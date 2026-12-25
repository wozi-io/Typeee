import Foundation
import Testing
import TypeeeCore
@testable import Typeee

@MainActor
private final class Field {
    var text = "i typed teh words"
    var reads = 0
    var writes = 0
    var onRead: ((Int) throws -> Void)?
    func capture() -> Target {
        let original = text
        return Target(text: original, frame: nil, application: "fixture", isSelection: false, verify: {
            self.reads += 1
            try self.onRead?(self.reads)
            if !original.utf8.elementsEqual(self.text.utf8) { throw EditorError.changed }
        }, write: { replacement in
            if !original.utf8.elementsEqual(self.text.utf8) { throw EditorError.changed }
            self.writes += 1
            self.text = replacement
            return self.capture()
        })
    }
}

@MainActor
struct CorrectionTests {
    @Test func missingFocusCanRecoverBeforeOneRequest() async throws {
        let field = Field()
        field.onRead = { if $0 == 1 { throw EditorError.unfocused } }
        let target = field.capture()
        var requests = 0
        _ = try await Correction.run(on: target, vocabulary: nil, isEnglish: { _ in false }) { text, _ in
            #expect(field.reads == 2)
            #expect(text == target.text)
            requests += 1
            return ("I typed the words", [])
        }
        #expect(field.reads == 3)
        #expect(requests == 1)
    }

    @Test(arguments: [EditorError.changed, .cancelled, .secure, .unreadable])
    func stopsImmediatelyIfRecheckCannotVerifyOriginal(_ reason: EditorError) async throws {
        let field = Field()
        field.onRead = { throw $0 == 1 ? EditorError.unfocused : reason }
        do {
            _ = try await Correction.run(on: field.capture(), vocabulary: nil, isEnglish: { _ in false }) { _, _ in
                Issue.record("An unverified target reached the provider")
                return ("", [])
            }
            Issue.record("Accepted an unverified field")
        } catch { #expect(error as? EditorError == reason) }
        #expect(field.reads == 2)
        #expect(field.writes == 0)
    }

    @Test func persistentMissingFocusNeverSends() async throws {
        let field = Field()
        field.onRead = { _ in throw EditorError.unfocused }
        do {
            _ = try await Correction.run(on: field.capture(), vocabulary: nil, isEnglish: { _ in false }) { _, _ in
                Issue.record("A missing target reached the provider")
                return ("", [])
            }
            Issue.record("Accepted a missing field")
        } catch EditorError.unfocused {}
        #expect((1...6).contains(field.reads))
        #expect(field.writes == 0)
    }

    @Test func cancellationDuringFocusRecoveryNeverSends() async throws {
        let field = Field()
        field.onRead = { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            throw EditorError.unfocused
        }
        let operation = Task {
            try await Correction.run(on: field.capture(), vocabulary: nil, isEnglish: { _ in false }) { _, _ in
                Issue.record("Cancelled verification reached the provider")
                return ("", [])
            }
        }
        do { _ = try await operation.value; Issue.record("Ignored cancellation") }
        catch is CancellationError {}
        #expect(field.reads == 1)
    }

    @Test func verifiesBothSidesOfRequestAndSupportsUndo() async throws {
        let field = Field()
        let target = field.capture()
        let result = try await Correction.run(on: target, vocabulary: nil, isEnglish: { _ in false }) { text, hints in
            #expect(text == target.text)
            #expect(hints.isEmpty)
            return ("I typed the words", [])
        }
        #expect(field.reads == 2)
        let after = try await target.write(result.text)
        #expect(field.text == "I typed the words")
        _ = try await after.write(target.text)
        #expect(field.text == target.text)
        #expect(field.writes == 2)
    }

    @Test func staleBeforeRequest() async throws {
        let field = Field()
        let target = field.capture()
        field.text += "!"
        do {
            _ = try await Correction.run(on: target, vocabulary: nil, isEnglish: { _ in false }) { _, _ in
                Issue.record("A stale field was sent")
                return ("", [])
            }
            Issue.record("Stale field accepted")
        } catch EditorError.changed {}
        #expect(field.writes == 0)
    }

    @Test func staleDuringRequest() async throws {
        let field = Field()
        do {
            _ = try await Correction.run(on: field.capture(), vocabulary: nil, isEnglish: { _ in false }) { _, _ in
                field.text = "User continued typing"
                return ("Stale", [])
            }
            Issue.record("Stale reply accepted")
        } catch ChangedTarget.fixed(let candidate) { #expect(candidate == "Stale") }
        #expect(field.writes == 0)
    }

    @Test func cancellationDiscardsLateReply() async throws {
        let field = Field()
        let task = Task {
            try await Correction.run(on: field.capture(), vocabulary: nil, isEnglish: { _ in false }) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return ("I typed the words", [])
            }
        }
        do { _ = try await task.value; Issue.record("Cancelled reply accepted") }
        catch is CancellationError {}
        #expect(field.writes == 0)
    }

    @Test func invalidFieldsNeverReachProvider() async {
        for input in [" \n ", String(repeating: "é", count: 4001)] {
            let field = Field()
            field.text = input
            do {
                _ = try await Correction.run(on: field.capture(), vocabulary: nil, isEnglish: { _ in false }) { _, _ in
                    Issue.record("Invalid target sent")
                    return ("", [])
                }
                Issue.record("Invalid input accepted")
            } catch { #expect(error is EditorError) }
        }
    }

    @Test func disabledDictionaryStillCorrectsWithoutSavingOrSendingHints() async throws {
        let field = Field()
        field.text = "try Typeee* today"
        let proof = try await Correction.run(on: field.capture(), vocabulary: nil, isEnglish: { _ in false }) { text, hints in
            #expect(hints.isEmpty)
            #expect(text == "try Typeee today")
            return ("Try Typeee today.", ["Typeee"])
        }
        #expect(proof.text == "Try Typeee today.")
        #expect(proof.vocabulary == nil)
        #expect(proof.learned.isEmpty)
    }

    @Test func starIsRemovedAndLearnedWhenNothingElseNeedsFixing() async throws {
        let field = Field()
        field.text = "I have a local app. How can I work with Braintrust* on this?"
        let target = field.capture()
        let proof = try await Correction.run(
            on: target, vocabulary: Vocabulary(), isEnglish: { _ in true }
        ) { text, hints in
            #expect(hints == ["Braintrust"])
            return (text, [])
        }
        #expect(proof.text == "I have a local app. How can I work with Braintrust on this?")
        #expect(proof.learned == ["Braintrust"])
        _ = try await target.write(proof.text)
        #expect(field.text == proof.text)
    }

    @Test func automaticLearningDefaultsOff() async throws {
        let field = Field()
        field.text = "Ask Agrima today."
        let proof = try await Correction.run(on: field.capture(), vocabulary: Vocabulary(), isEnglish: { _ in false }) { text, _ in
            (text, ["Agrima"])
        }
        #expect(proof.vocabulary?.words.isEmpty == true)
        #expect(proof.learned.isEmpty)
    }

    @Test func explicitCorrectionStaysOnMac() async throws {
        let field = Field()
        field.text = "Try type today. *Typeee"
        let proof = try await Correction.run(on: field.capture(), vocabulary: Vocabulary(), isEnglish: { _ in false }) { _, _ in
            Issue.record("Explicit correction made a network request")
            return ("", [])
        }
        #expect(proof.text == "Try Typeee today.")
        #expect(proof.learned == ["Typeee"])
    }
}

