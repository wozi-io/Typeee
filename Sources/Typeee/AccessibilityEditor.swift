import AppKit
import ApplicationServices
import Foundation

enum EditorError: LocalizedError, Equatable {
    case cancelled, changed, rejected, unexpectedResult, unchangedAfterWrite, pasteAccessDenied
    case secure, terminal, unfocused, unsupported, empty, tooLong(Int), unreadable
    /// macOS 27.3 lets the user limit Typeee to chosen apps. This app refuses every request.
    case appNotAllowed
    /// The app hides or rewrites part of the target in what it shows, such as a collapsed
    /// section in Notes. A paste there would overwrite text the user can't see.
    case partlyHidden

    var errorDescription: String? {
        switch self {
        case .cancelled: "Cancelled."
        case .changed: "The text changed. Not applied."
        case .rejected: "Couldn’t replace the text here."
        case .pasteAccessDenied: "Allow Paste from Other Apps for Typeee."
        case .unexpectedResult: "Couldn’t verify the edit. Check the text."
        case .unchangedAfterWrite: "The app didn’t apply the fix."
        case .secure: "Typeee skips sensitive fields."
        case .terminal: "Typeee doesn’t work in terminals yet."
        case .unfocused: "Click in the text, then double-tap again."
        case .unsupported: "Select the text first, then double-tap again."
        case .empty: "Nothing to fix."
        case .tooLong(let count): "Too long (\(count.formatted()) characters, limit 4,000). Select a smaller part."
        case .unreadable: "Typeee couldn’t read this text field."
        case .appNotAllowed: "Typeee isn’t allowed to control this app. Allow it under System & App Protection Override."
        case .partlyHidden: "Part of this text is collapsed or shown differently. Select only text you can see, then double-tap again."
        }
    }

    /// Never includes sensitive fields, terminals or a switch to another app.
    var mayBeHiddenText: Bool {
        switch self {
        case .unfocused, .unsupported, .unreadable, .rejected: true
        default: false
        }
    }
}

/// The range to undo differs from the collapsed caret after a successful fix.
struct EditorSnapshot {
    let text: String
    let isSelection: Bool
    var frame: NSRect? { field.frame }
    var bundleIdentifier: String { field.bundleIdentifier }
    fileprivate let field: AccessibilityField
    fileprivate let target: NSRange
}

enum AccessibilitySelectionMode: Equatable {
    case range
    case textMarkers
}

/// Text an app leaves out of, or rewrites in, what it shows assistive apps, while its ranges
/// still count it. Notes does this for collapsed sections and Math Notes results.
struct HiddenText: Equatable {
    /// The changed part of the field's text, from the first difference to the last. Nil when
    /// the app's stored text couldn't be read.
    let span: NSRange?
    /// Whether the selection includes any of it.
    let inSelection: Bool
}

struct AccessibilityField {
    let pid: pid_t
    let bundleIdentifier: String
    let element: AXUIElement
    let frame: NSRect?
    let value: String
    var selection: NSRange
    var readLimit: Int? = nil
    let selectionMode: AccessibilitySelectionMode
    /// Nil when the app shows `value` as it is.
    let hidden: HiddenText?

    init(pid: pid_t, bundleIdentifier: String, element: AXUIElement, frame: NSRect?,
         value: String, selection: NSRange, readLimit: Int? = nil,
         selectionMode: AccessibilitySelectionMode = .range, hidden: HiddenText? = nil) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.element = element
        self.frame = frame
        self.value = value
        self.selection = selection
        self.readLimit = readLimit
        self.selectionMode = selectionMode
        self.hidden = hidden
    }

    /// AX offsets count UTF-16 units. A host may report a range that splits
    /// an emoji or accent. Range(_:in:) alone can round an invalid offset.
    static func exactRange(_ span: NSRange, in text: String) -> Range<String.Index>? {
        let units = text.utf16
        guard span.location >= 0, span.length >= 0,
              let start = units.index(units.startIndex, offsetBy: span.location, limitedBy: units.endIndex),
              let end = units.index(start, offsetBy: span.length, limitedBy: units.endIndex),
              let lower = start.samePosition(in: text), let upper = end.samePosition(in: text) else { return nil }
        return lower..<upper
    }

    func check(_ current: Self) throws {
        guard current.pid == pid, current.bundleIdentifier == bundleIdentifier,
              current.selectionMode == selectionMode,
              CFEqual(current.element, element) else { throw EditorError.cancelled }
        // Swift's String equality accepts canonically equivalent but differently encoded text.
        guard current.selection == selection, current.value.utf8.elementsEqual(value.utf8) else {
            throw EditorError.changed
        }
    }
}

@MainActor
protocol AccessibilityAccess {
    func readForCapture() throws -> AccessibilityField
    func readForCapture(within duration: Duration) throws -> AccessibilityField
    func read() throws -> AccessibilityField
    func read(within duration: Duration) throws -> AccessibilityField
    func select(_ range: NSRange, in field: AccessibilityField) throws
    /// Dispatch exactly once. Keep the clipboard reserved through read-back.
    /// Only isolated test fixtures can replace text without a lease.
    func replaceSelection(with text: String, in field: AccessibilityField) throws -> PasteboardLease?
}

extension AccessibilityAccess {
    func readForCapture() throws -> AccessibilityField { try read() }
    func readForCapture(within duration: Duration) throws -> AccessibilityField { try readForCapture() }
    func read(within duration: Duration) throws -> AccessibilityField { try read() }
}

@MainActor
final class AccessibilityEditor {
    private let access: any AccessibilityAccess

    init(access: any AccessibilityAccess = SystemAccessibilityAccess()) {
        self.access = access
    }

    /// An app that hides its text can look unfocused or unsupported. If it agrees to
    /// expose the text, keep reading until the deadline from requestText.
    func capture(in pid: pid_t, until deadline: ContinuousClock.Instant,
                 frontmost: () -> pid_t? = { ForegroundApplication.currentPID },
                 requestText: () -> ContinuousClock.Instant? = { nil }) async throws -> EditorSnapshot {
        do {
            return try await captureFocused(in: pid, until: deadline, frontmost: frontmost)
        } catch let issue as EditorError where issue.mayBeHiddenText {
            try Task.checkCancellation()
            guard frontmost() == pid, let ready = requestText() else { throw issue }
            while true {
                try await Task.sleep(for: .milliseconds(100))
                do {
                    return try await captureFocused(in: pid, until: .now + .milliseconds(500), frontmost: frontmost)
                } catch let issue as EditorError where issue.mayBeHiddenText && ContinuousClock.now < ready {}
            }
        }
    }

    /// Resolve transiently missing focus only in the app that received the trigger.
    /// Never retarget a correction after a switch or while the user is typing.
    private func captureFocused(in pid: pid_t, until deadline: ContinuousClock.Instant,
                                frontmost: () -> pid_t?) async throws -> EditorSnapshot {
        for attempt in 1...2 {
            try Task.checkCancellation()
            guard pid > 0, frontmost() == pid else {
                WriteTrace.note(.focusMismatch)
                throw EditorError.cancelled
            }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw EditorError.unreadable }
            do {
                let snapshot = try capture(within: remaining)
                guard frontmost() == pid, snapshot.field.pid == pid else { throw EditorError.cancelled }
                guard ContinuousClock.now <= deadline else { throw EditorError.unreadable }
                return snapshot
            } catch EditorError.unfocused where attempt == 1 && ContinuousClock.now + .milliseconds(60) < deadline {
                WriteTrace.note(.focusRetry)
                try await Task.sleep(for: .milliseconds(45))
            }
        }
        throw EditorError.unfocused
    }

    func capture(within budget: Duration = .milliseconds(500)) throws -> EditorSnapshot {
        WriteTrace.note(.capture)
        let field = try access.readForCapture(within: budget)
        WriteTrace.detail(.captured, .field(field.value.utf16.count), .range(field.selection),
                          .host(EditorHost(field.bundleIdentifier)))
        let hasSelection = field.selection.length > 0
        guard let range = AccessibilityField.exactRange(field.selection, in: field.value) else { throw EditorError.unreadable }
        // A fix of the whole field would paste over the hidden part too.
        if let hidden = field.hidden, !hasSelection || hidden.inSelection { throw EditorError.partlyHidden }
        let text = hasSelection ? String(field.value[range]) : field.value
        guard text.contains(where: { !$0.isWhitespace }) else { throw EditorError.empty }
        let count = text.count
        guard count <= 4_000 else { throw EditorError.tooLong(count) }
        let target = hasSelection ? field.selection : NSRange(location: 0, length: text.utf16.count)
        return EditorSnapshot(text: text, isSelection: hasSelection, field: field, target: target)
    }

    func verify(_ snapshot: EditorSnapshot) throws {
        WriteTrace.note(.recheck)
        try snapshot.field.check(access.read())
    }

    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
    var debugLog = ReplacementLog.shared
    #endif

    func replace(_ snapshot: EditorSnapshot, with text: String,
                 allowWrite: @escaping @MainActor () -> Bool = { true }) async throws -> EditorSnapshot {
        try await logged { try await self.replacePieces(snapshot, with: text, allowWrite: allowWrite) }
    }

    private func logged(_ operation: @MainActor () async throws -> EditorSnapshot) async throws -> EditorSnapshot {
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        return try await debugLog.capture { try await operation() }
        #else
        return try await operation()
        #endif
    }

    /// Some characters must never be under a paste, so a write that changes text around them
    /// becomes one paste per piece between them.
    ///
    /// Each line of a rich text document keeps its own paragraph style and list level, in WebKit
    /// and in AppKit apps like TextEdit. A plain-text paste takes the style where it starts, so
    /// one that spans a line break merges two list items or moves an item to another level. The
    /// text an app reports shows neither, so read-back can't catch it. Any line break counts,
    /// such as the "\r" Word ends its paragraphs with.
    ///
    /// An image, table, tag or link in rich text is one placeholder character, U+FFFC, in the
    /// text any app reports. A plain-text paste over it replaces the attachment with that bare
    /// character, and read-back can't tell.
    ///
    /// The whole target is split before the first paste, so a reply that adds or removes an
    /// attachment — or changes a line break in a WebKit field — is turned away with the field
    /// untouched. Other fields allow a changed line break, falling back to splitting only around
    /// attachments (or one paste when there are none). Nil when one paste will do.
    static func pieces(of snapshot: EditorSnapshot,
                       to text: String) throws -> (edits: [(offset: Int, old: Substring, new: Substring)], reason: WriteTrace.Step)? {
        guard !text.utf8.elementsEqual(snapshot.text.utf8) else { return nil }
        let hasNewline = snapshot.text.contains(where: \.isNewline) || text.contains(where: \.isNewline)
        let hasAttachment = snapshot.text.contains(where: isAttachment) || text.contains(where: isAttachment)
        guard hasNewline || hasAttachment else { return nil }
        if hasNewline {
            let strict = snapshot.field.selectionMode == .textMarkers
            do {
                return (try edits(from: snapshot.text, to: text, trace: strict) { $0.isNewline || isAttachment($0) }, .lineByLine)
            } catch {
                if strict { throw error }
                // Non-WebKit fields can fall back when a line break changes, as long as attachments stay untouched.
                guard hasAttachment else { return nil }
            }
        }
        return (try edits(from: snapshot.text, to: text, keeping: isAttachment), .aroundAttachments)
    }

    /// With `settle`, the caret ends after the target, as after a single paste.
    private func replacePieces(_ snapshot: EditorSnapshot, with text: String,
                               allowWrite: @escaping @MainActor () -> Bool,
                               settle: Bool = true) async throws -> EditorSnapshot {
        let planned: (edits: [(offset: Int, old: Substring, new: Substring)], reason: WriteTrace.Step)?
        do { planned = try Self.pieces(of: snapshot, to: text) } catch {
            // Report a changed field or lost focus first, like any other write.
            try verify(snapshot)
            throw error
        }
        guard let planned else { return try await replaceOnce(snapshot, with: text, allowWrite: allowWrite) }
        WriteTrace.detail(planned.reason, .attempt(planned.edits.count))
        return try await replaceEach(planned.edits, in: snapshot, with: text, allowWrite: allowWrite, settle: settle)
    }

    /// Pastes each edit on its own, in order, then checks the whole target. With `settle`, the
    /// caret ends after the target, as after a single paste.
    private func replaceEach(_ edits: [(offset: Int, old: Substring, new: Substring)], in snapshot: EditorSnapshot,
                             with text: String, allowWrite: @escaping @MainActor () -> Bool,
                             settle: Bool) async throws -> EditorSnapshot {
        guard let bounds = AccessibilityField.exactRange(snapshot.target, in: snapshot.field.value) else {
            throw EditorError.rejected
        }
        let expected = snapshot.field.value.replacingCharacters(in: bounds, with: text)
        var field = snapshot.field
        var shift = 0
        for (number, edit) in edits.enumerated() {
            let span = NSRange(location: snapshot.target.location + edit.offset + shift, length: edit.old.utf16.count)
            let fragment = EditorSnapshot(text: String(edit.old), isSelection: snapshot.isSelection,
                                          field: field, target: span)
            // Like a single paste, a started batch finishes even if the stream is interrupted.
            do {
                field = try await replaceOnce(fragment, with: String(edit.new),
                                              allowWrite: number == 0 ? allowWrite : { true }).field
            } catch {
                // Earlier parts already changed, so the caller must not treat the field as untouched.
                if number > 0, !(error is CancellationError) { throw EditorError.unexpectedResult }
                throw error
            }
            shift += edit.new.utf16.count - edit.old.utf16.count
        }
        guard field.value.utf8.elementsEqual(expected.utf8) else { throw EditorError.unexpectedResult }
        let target = NSRange(location: snapshot.target.location, length: text.utf16.count)
        // A single paste leaves the caret after the whole target.
        let caret = NSRange(location: NSMaxRange(target), length: 0)
        if settle, field.selection != caret {
            do {
                field.selection = try await placeCaret(caret, in: field)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                WriteTrace.failure(error)
                throw EditorError.unexpectedResult
            }
        }
        return EditorSnapshot(text: text, isSelection: snapshot.isSelection, field: field, target: target)
    }

    /// U+FFFC stands for an attachment. A combining mark can join it into one character.
    static func isAttachment(_ character: Character) -> Bool {
        character.unicodeScalars.contains("\u{FFFC}")
    }

    /// The changed part of each piece between `kept` characters, in order. Each kept character
    /// must stay as it was, since no paste covers it. `offset` counts UTF-16 units into `original`.
    static func edits(from original: String, to text: String, trace: Bool = true,
                      keeping kept: (Character) -> Bool) throws -> [(offset: Int, old: Substring, new: Substring)] {
        // Keep each separator as its own Character instead of concatenating into a String, so
        // separate "\r" and "\n" breaks can never look identical to one "\r\n" break.
        let beforeKept = Array(original.lazy.filter(kept))
        let afterKept = Array(text.lazy.filter(kept))
        guard beforeKept.count == afterKept.count,
              zip(beforeKept, afterKept).allSatisfy({ $0.utf8.elementsEqual($1.utf8) }) else {
            if trace { WriteTrace.note(.keptChanged) }
            throw EditorError.rejected
        }
        let before = original.split(omittingEmptySubsequences: false, whereSeparator: kept)
        let after = text.split(omittingEmptySubsequences: false, whereSeparator: kept)
        guard before.count == after.count else {
            if trace { WriteTrace.note(.keptChanged) }
            throw EditorError.rejected
        }
        var edits: [(offset: Int, old: Substring, new: Substring)] = []
        for (old, new) in zip(before, after) where !old.utf8.elementsEqual(new.utf8) {
            // A piece that is all new or all gone has no neighbor in it to paste over.
            guard let span = changedSpan(old, new) else {
                if trace { WriteTrace.note(.noNeighbor) }
                throw EditorError.rejected
            }
            // A piece shares its indices with `original`, and "\r\n" counts two units.
            edits.append((original[..<span.old.startIndex].utf16.count, span.old, span.new))
        }
        return edits
    }

    /// The smallest differing span. A paste requires a nonempty selection and replace never
    /// sends an empty payload, so an empty side borrows one unchanged neighbor inside the text.
    /// The neighbor is never an attachment, which no paste may cover.
    static func changedSpan(_ original: Substring, _ text: Substring) -> (old: Substring, new: Substring)? {
        var old = original
        var new = text
        while !old.isEmpty, !new.isEmpty, old.prefix(1).utf8.elementsEqual(new.prefix(1).utf8) {
            old = old.dropFirst()
            new = new.dropFirst()
        }
        while !old.isEmpty, !new.isEmpty, old.suffix(1).utf8.elementsEqual(new.suffix(1).utf8) {
            old = old.dropLast()
            new = new.dropLast()
        }
        if new.isEmpty || old.isEmpty {
            if old.startIndex > original.startIndex, !isAttachment(original[original.index(before: old.startIndex)]) {
                old = original[original.index(before: old.startIndex)..<old.endIndex]
                new = text[text.index(before: new.startIndex)..<new.endIndex]
            } else if old.endIndex < original.endIndex, !isAttachment(original[old.endIndex]) {
                old = original[old.startIndex..<original.index(after: old.endIndex)]
                new = text[new.startIndex..<text.index(after: new.endIndex)]
            } else {
                return nil
            }
        }
        return (old, new)
    }

    /// A stream supplies a complete target on each update. Only dispatch the changed
    /// graphemes, keeping the entire verified target available for the next step or Undo.
    func replaceIncrement(_ snapshot: EditorSnapshot, with text: String,
                          allowWrite: @escaping @MainActor () -> Bool = { true }) async throws -> EditorSnapshot {
        try Task.checkCancellation()
        let original = snapshot.text
        guard !original.isEmpty, !text.isEmpty,
              let bounds = AccessibilityField.exactRange(snapshot.target, in: snapshot.field.value) else {
            throw EditorError.rejected
        }
        if original.utf8.elementsEqual(text.utf8) {
            try verify(snapshot)
            return snapshot
        }
        let expected = snapshot.field.value.replacingCharacters(in: bounds, with: text)
        let expanded = NSRange(location: snapshot.target.location, length: text.utf16.count)
        // A combining mark, a ZWJ or a regional indicator can merge with surrounding
        // text. Reject that before dispatch if the full span could no longer be undone.
        guard AccessibilityField.exactRange(expanded, in: expected) != nil else { throw EditorError.rejected }

        let result: EditorSnapshot
        let planned: (edits: [(offset: Int, old: Substring, new: Substring)], reason: WriteTrace.Step)?
        do { planned = try Self.pieces(of: snapshot, to: text) } catch {
            try verify(snapshot)
            throw error
        }
        if let planned {
            // Split the whole target, not just the changed span, so each piece keeps the neighbors
            // a paste can borrow. The caret moves only when the stream finishes.
            result = try await logged {
                WriteTrace.detail(planned.reason, .attempt(planned.edits.count))
                return try await self.replaceEach(planned.edits, in: snapshot, with: text,
                                                  allowWrite: allowWrite, settle: false)
            }
        } else {
            guard let (old, new) = Self.changedSpan(original[...], text[...]) else { throw EditorError.rejected }
            let offset = original[..<old.startIndex].utf16.count
            let span = NSRange(location: snapshot.target.location + offset, length: old.utf16.count)
            let fragment = EditorSnapshot(text: String(old), isSelection: snapshot.isSelection,
                                          field: snapshot.field, target: span)
            result = try await replace(fragment, with: String(new), allowWrite: allowWrite)
        }
        guard result.field.value.utf8.elementsEqual(expected.utf8) else { throw EditorError.unexpectedResult }
        return EditorSnapshot(text: text, isSelection: snapshot.isSelection, field: result.field, target: expanded)
    }

    /// The last changed span may end before the target does. Do not move the caret
    /// until the stream has finished and the last confirmed snapshot still matches.
    func finishIncrement(_ snapshot: EditorSnapshot) async throws -> EditorSnapshot {
        try Task.checkCancellation()
        try verify(snapshot)
        var field = snapshot.field
        let caret = NSRange(location: NSMaxRange(snapshot.target), length: 0)
        guard field.selection != caret else { return snapshot }
        try Task.checkCancellation()
        field.selection = try await placeCaret(caret, in: field)
        return EditorSnapshot(text: snapshot.text, isSelection: snapshot.isSelection,
                              field: field, target: snapshot.target)
    }

    /// Recheck the exact state a verified rollback left before restoring the user's original selection.
    func restoreSelection(of original: EditorSnapshot, after restored: EditorSnapshot) async throws {
        try Task.checkCancellation()
        try sameField(original.field, restored.field)
        guard restored.target == original.target, restored.field.value.utf8.elementsEqual(original.field.value.utf8) else {
            throw EditorError.changed
        }
        try verify(restored)
        let selection = original.field.selection
        guard selection != restored.field.selection else { return }
        try Task.checkCancellation()
        WriteTrace.note(.positionCaret)
        try access.select(selection, in: restored.field)
        try await confirmRange(selection, in: restored.field, stage: .confirmCaret)
    }

    private func replaceOnce(_ snapshot: EditorSnapshot, with text: String,
                             allowWrite: @MainActor () -> Bool) async throws -> EditorSnapshot {
        try Task.checkCancellation()
        WriteTrace.detail(.prepareWrite, .input(snapshot.text.utf16.count), .output(text.utf16.count), .range(snapshot.target))
        WriteTrace.note(snapshot.isSelection ? .selection : .wholeField)
        var field = snapshot.field
        guard !text.isEmpty, snapshot.target.length > 0,
              let range = AccessibilityField.exactRange(snapshot.target, in: field.value) else {
            throw EditorError.rejected
        }
        let expected = field.value.replacingCharacters(in: range, with: text)
        // Do not dispatch a paste we already know would exceed the host read budget.
        if let limit = field.readLimit, expected.utf16.count > limit { throw EditorError.rejected }
        let inserted = NSRange(location: snapshot.target.location, length: text.utf16.count)
        guard AccessibilityField.exactRange(inserted, in: expected) != nil else { throw EditorError.rejected }
        WriteTrace.note(.preflight)
        try verify(snapshot)
        if text.utf8.elementsEqual(snapshot.text.utf8) {
            WriteTrace.note(.identical)
            return snapshot
        }

        // Wait for programmatic selection changes too. A host may update the
        // range before the selected-text attribute or vice versa.
        if field.selection != snapshot.target {
            WriteTrace.note(.select)
            try access.select(snapshot.target, in: field)
            try await confirmRange(snapshot.target, in: field, stage: .confirmSelection)
            field.selection = snapshot.target
        }

        try Task.checkCancellation()
        // A stream can be interrupted while the editor confirms a new range.
        // Once dispatched, keep observing that edit until it settles.
        guard allowWrite() else {
            if field.selection != snapshot.field.selection, (try? field.check(access.read())) != nil {
                try? access.select(snapshot.field.selection, in: field)
            }
            throw EditorError.cancelled
        }
        WriteTrace.note(.write)
        let lease: PasteboardLease?
        do {
            lease = try access.replaceSelection(with: text, in: field)
        } catch {
            // Paste preparation can fail after we selected the whole field.
            // Never move the caret after a dispatch, cancellation or user edit.
            if let reason = error as? EditorError, reason == .pasteAccessDenied || reason == .rejected,
               field.selection != snapshot.field.selection, !Task.isCancelled,
               (try? field.check(access.read())) != nil, !Task.isCancelled {
                try? access.select(snapshot.field.selection, in: field)
            }
            throw error
        }
        let deadline = ContinuousClock.now + .seconds(1)
        let caret = NSRange(location: NSMaxRange(inserted), length: 0)
        var result: AccessibilityField
        do {
            result = try await readReplacement(field, expected: expected, deadline: deadline)
        } catch {
            if let lease {
                // An in-flight paste can still consume the board after focus
                // loss or cancellation. Observe the paste deadline before cleanup.
                await Task { @MainActor in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    WriteTrace.restore(lease)
                }.value
            }
            if error is CancellationError { throw error }
            if (error as? EditorError) == .unchangedAfterWrite { throw error }
            if (error as? EditorError) != .unexpectedResult { WriteTrace.failure(error) }
            throw EditorError.unexpectedResult
        }
        if let lease { WriteTrace.restore(lease) }
        try Task.checkCancellation()
        if result.selection != caret {
            do {
                result.selection = try await placeCaret(caret, in: result)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                WriteTrace.failure(error)
                throw EditorError.unexpectedResult
            }
        }
        WriteTrace.note(.verified)
        return EditorSnapshot(text: text, isSelection: snapshot.isSelection, field: result, target: inserted)
    }

    /// Call only after the text is verified. An editor may leave the caret elsewhere, which
    /// doesn't make the edit wrong. Return where it really is, so the next check can still
    /// tell whether the user moved it.
    private func placeCaret(_ caret: NSRange, in field: AccessibilityField) async throws -> NSRange {
        WriteTrace.note(.positionCaret)
        try access.select(caret, in: field)
        do {
            try await confirmRange(caret, in: field, stage: .confirmCaret)
            return caret
        } catch EditorError.changed {
            guard let current = try transientRead(until: .now + .milliseconds(100)) else { throw EditorError.changed }
            try sameField(field, current)
            guard current.selection.length == 0, current.value.utf8.elementsEqual(field.value.utf8) else {
                throw EditorError.changed
            }
            return current.selection
        }
    }

    private func confirmRange(_ range: NSRange, in field: AccessibilityField,
                              stage: WriteTrace.Step) async throws {
        let deadline = ContinuousClock.now + .milliseconds(250)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            attempt += 1
            WriteTrace.detail(stage, .attempt(attempt), .range(range))
            if let current = try transientRead(until: deadline) {
                try sameField(field, current)
                guard current.value.utf8.elementsEqual(field.value.utf8) else {
                    WriteTrace.note(.changedAgain)
                    throw EditorError.changed
                }
                if current.selection == range {
                    WriteTrace.detail(.confirmedSelection, .range(range))
                    return
                }
                if current.selection != field.selection || ContinuousClock.now + .milliseconds(28) >= deadline {
                    WriteTrace.note(.caretMismatch)
                    throw EditorError.changed
                }
            }
            guard ContinuousClock.now < deadline else {
                WriteTrace.note(.caretMismatch)
                throw EditorError.changed
            }
            try await waitForUpdate(attempt, until: deadline)
        }
    }

    private func readReplacement(_ field: AccessibilityField, expected: String,
                                 deadline: ContinuousClock.Instant) async throws -> AccessibilityField {
        var attempt = 0
        var lastObservedOriginal = false
        while true {
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline {
                throw lastObservedOriginal ? EditorError.unchangedAfterWrite : EditorError.unexpectedResult
            }
            attempt += 1
            WriteTrace.note(.readBack)
            if let current = try transientRead(until: deadline) {
                try sameField(field, current)
                WriteTrace.detail(.postWrite, .attempt(attempt), .field(current.value.utf16.count), .range(current.selection))
                if current.value.utf8.elementsEqual(expected.utf8) {
                    WriteTrace.note(.matched)
                    return current
                }
                guard current.value.utf8.elementsEqual(field.value.utf8) else {
                    WriteTrace.note(current.value == expected ? .normalization : .different)
                    throw EditorError.unexpectedResult
                }
                WriteTrace.note(.unchanged)
                lastObservedOriginal = true
            } else if ContinuousClock.now < deadline {
                lastObservedOriginal = false
            }
            if ContinuousClock.now + .milliseconds(28) >= deadline {
                throw lastObservedOriginal ? EditorError.unchangedAfterWrite : EditorError.unexpectedResult
            }
            try await waitForUpdate(attempt, until: deadline)
        }
    }

    private func sameField(_ field: AccessibilityField, _ result: AccessibilityField) throws {
        guard result.pid == field.pid, result.bundleIdentifier == field.bundleIdentifier,
              CFEqual(field.element, result.element) else {
            WriteTrace.note(.changedFocus)
            throw EditorError.cancelled
        }
    }

    private func transientRead(until deadline: ContinuousClock.Instant) throws -> AccessibilityField? {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return nil }
        do { return try access.read(within: remaining) }
        catch let issue as EditorError where issue == .unreadable || issue == .changed {
            WriteTrace.failure(issue)
            guard ContinuousClock.now < deadline else { throw issue }
            return nil
        }
    }

    private func waitForUpdate(_ attempt: Int, until deadline: ContinuousClock.Instant) async throws {
        let interval = Duration.milliseconds(min(80, 10 * attempt))
        WriteTrace.note(.waiting)
        let now = ContinuousClock.now
        // Leave time for a final observation, even with a slow host.
        let next = min(now + interval, deadline - .milliseconds(25))
        try await Task.sleep(until: max(now + .milliseconds(2), next), clock: .continuous)
    }
}
