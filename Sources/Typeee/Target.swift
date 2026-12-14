import AppKit
import TypeeeCore

/// The endpoint for one transaction. After a write its return value becomes the only
/// valid destination for Undo. No subsequent operation consults a new focused field.
@MainActor
struct Target {
    let text: String
    let frame: NSRect?
    let application: String
    let isSelection: Bool
    let verify: () throws -> Void
    let write: (String) async throws -> Target
    // Incremental edits preserve the entire transaction range for Typeee Undo.
    var increment: ((String, @escaping @MainActor () -> Bool) async throws -> Target)? = nil
    var finish: (() async throws -> Target)? = nil
    var snapshot: EditorSnapshot? = nil
    var restoreSelection: ((Target) async throws -> Void)? = nil

    static func external(_ snapshot: EditorSnapshot, editor: AccessibilityEditor) -> Target {
        Target(
            text: snapshot.text, frame: snapshot.frame, application: snapshot.bundleIdentifier,
            isSelection: snapshot.isSelection, verify: { try editor.verify(snapshot) },
            write: { replacement in
                let after = try await editor.replace(snapshot, with: replacement)
                return external(after, editor: editor)
            },
            increment: { replacement, allowWrite in
                let after = try await editor.replaceIncrement(snapshot, with: replacement, allowWrite: allowWrite)
                return external(after, editor: editor)
            },
            finish: {
                let after = try await editor.finishIncrement(snapshot)
                return external(after, editor: editor)
            },
            snapshot: snapshot,
            restoreSelection: { restored in
                guard let current = restored.snapshot else { throw EditorError.changed }
                try await editor.restoreSelection(of: snapshot, after: current)
            }
        )
    }

    static func practice(_ view: NSTextView) throws -> Target {
        guard let window = view.window, window.isKeyWindow, window.firstResponder === view else {
            throw EditorError.unfocused
        }
        let original = view.string
        let selection = view.selectedRange()
        let range = selection.length > 0 ? selection : NSRange(location: 0, length: original.utf16.count)
        guard let bounds = AccessibilityField.exactRange(range, in: original) else { throw EditorError.unreadable }
        let check: () throws -> Void = { [weak view, weak window] in
            guard let view, let window, window.isKeyWindow, window.firstResponder === view else { throw EditorError.cancelled }
            guard view.string.utf8.elementsEqual(original.utf8), view.selectedRange() == selection else { throw EditorError.changed }
        }
        return Target(
            text: String(original[bounds]), frame: window.frame, application: "practice", isSelection: selection.length > 0,
            verify: check,
            write: { [weak view] replacement in
                try check()
                guard let view, view.shouldChangeText(in: range, replacementString: replacement) else { throw EditorError.rejected }
                view.replaceCharacters(in: range, with: replacement)
                view.didChangeText()
                let expected = original.replacingCharacters(in: bounds, with: replacement)
                guard view.string.utf8.elementsEqual(expected.utf8) else { throw EditorError.unexpectedResult }
                let end = range.location + replacement.utf16.count
                view.setSelectedRange(NSRange(location: end, length: 0))
                return try practiceUndo(view, range: NSRange(location: range.location, length: replacement.utf16.count))
            },
            restoreSelection: { [weak view] restored in
                try restored.verify()
                guard let view, view.string.utf8.elementsEqual(original.utf8) else { throw EditorError.changed }
                view.setSelectedRange(selection)
            }
        )
    }

    private static func practiceUndo(_ view: NSTextView, range: NSRange) throws -> Target {
        let current = try practice(view)
        guard let bounds = AccessibilityField.exactRange(range, in: view.string) else { throw EditorError.unreadable }
        return Target(text: String(view.string[bounds]), frame: current.frame, application: current.application,
                      isSelection: false, verify: current.verify, write: { [weak view] original in
            try current.verify()
            guard let view else { throw EditorError.cancelled }
            view.setSelectedRange(range)
            return try await practice(view).write(original)
        })
    }
}

enum ChangedTarget: Error { case fixed(String) }

struct Proof {
    let text: String
    let vocabulary: Vocabulary?
    let learned: [String]
}

@MainActor
enum Correction {
    /// Keychain access can briefly leave the host with no focused element.
    /// Recheck only the original snapshot. Never recapture or repeat a request.
    private static func verifyBeforeSend(_ target: Target) async throws {
        let deadline = ContinuousClock.now + .milliseconds(600)
        var attempt = 1
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw EditorError.unfocused }
            do {
                try target.verify()
            } catch EditorError.unfocused {
                try Task.checkCancellation()
                let delay = Duration.milliseconds(min(120, 40 * attempt))
                guard ContinuousClock.now + delay < deadline else { throw EditorError.unfocused }
                attempt += 1
                WriteTrace.detail(.focusRetry, .attempt(attempt))
                try await Task.sleep(for: delay)
                continue
            }
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw EditorError.unfocused }
            return
        }
    }

    static func run(
        on target: Target, vocabulary: Vocabulary?, isEnglish: (String) -> Bool,
        automaticLearning: Bool = false,
        stream: InlineCorrection? = nil,
        send: (String, [String]) async throws -> (text: String, terms: [String])
    ) async throws -> Proof {
        guard target.text.contains(where: { !$0.isWhitespace }) else { throw EditorError.empty }
        guard target.text.count <= 4000 else { throw EditorError.tooLong(target.text.count) }
        let plan = (vocabulary ?? Vocabulary()).prepare(
            target.text, isEnglish: isEnglish, dictionaryEnabled: vocabulary != nil
        )
        try Task.checkCancellation()
        let reply: (text: String, terms: [String])
        if plan.isCorrectionOnly {
            try target.verify()
            reply = (plan.text, [])
        } else {
            try await verifyBeforeSend(target)
            try Task.checkCancellation()
            WriteTrace.note(.verifiedBeforeSend)
            WriteTrace.detail(.requesting, .input(plan.text.utf16.count), .hints(plan.hints.count))
            stream?.allowPartial = { plan.accepts($0) }
            reply = try await send(plan.text, plan.hints)
            WriteTrace.detail(.received, .output(reply.text.utf16.count))
        }
        try Task.checkCancellation()
        var updated = vocabulary
        if let check = plan.rejection(of: reply.text) { throw ProviderError.unsafeReply(reply.text, check) }
        let learned = updated?.learn(
            plan, terms: reply.terms, result: reply.text, isEnglish: isEnglish, automaticLearning: automaticLearning
        ) ?? []
        do { try (stream?.destination ?? target).verify() }
        catch EditorError.changed { throw ChangedTarget.fixed(reply.text) }
        WriteTrace.note(.valid)
        return Proof(text: reply.text, vocabulary: updated, learned: learned)
    }
}

