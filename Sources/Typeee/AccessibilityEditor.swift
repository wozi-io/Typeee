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

/// What a fresh read showed, to compare with a whole text the field should show.
struct FieldReading {
    enum Seen {
        /// The field's whole text.
        case whole(String)
        /// Only the text in this range.
        case part(NSRange, String)
        /// No text, because no expected text had the field's length.
        case skipped
    }

    let pid: pid_t
    let bundleIdentifier: String
    let element: AXUIElement
    let selectionMode: AccessibilitySelectionMode
    let selection: NSRange
    /// The field's length in the units its ranges count.
    let count: Int
    let seen: Seen
    /// The whole field, when this was a whole read.
    let field: AccessibilityField?

    init(pid: pid_t, bundleIdentifier: String, element: AXUIElement,
         selectionMode: AccessibilitySelectionMode, selection: NSRange, count: Int, seen: Seen) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.element = element
        self.selectionMode = selectionMode
        self.selection = selection
        self.count = count
        self.seen = seen
        field = nil
    }

    init(_ field: AccessibilityField) {
        pid = field.pid
        bundleIdentifier = field.bundleIdentifier
        element = field.element
        selectionMode = field.selectionMode
        selection = field.selection
        count = field.value.utf16.count
        seen = .whole(field.value)
        self.field = field
    }

    /// Whether the field shows `full`, as far as this read can tell. Without `exactly`, accept
    /// canonically equivalent text, which only tells a log what kind of mismatch it was.
    func shows(_ full: String, exactly: Bool = true) -> Bool {
        switch seen {
        case .whole(let text):
            return exactly ? text.utf8.elementsEqual(full.utf8) : text == full
        case .part(let window, let text):
            let units = full.utf16
            guard count == units.count, window.location >= 0, window.length >= 0,
                  NSMaxRange(window) <= units.count else { return false }
            let start = units.index(units.startIndex, offsetBy: window.location)
            let end = units.index(start, offsetBy: window.length)
            if exactly { return text.utf16.elementsEqual(units[start..<end]) }
            return String(units[start..<end]).map { $0 == text } ?? false
        case .skipped:
            return false
        }
    }

    /// Picks the range to read for a field of a given length: the window around the focus of
    /// the first candidate with that length, or nil if none has it.
    static func picking(_ candidates: [(text: String, focus: NSRange)]) -> (Int) -> NSRange? {
        { count in
            guard let match = candidates.first(where: { $0.text.utf16.count == count }) else { return nil }
            return AccessibilityField.window(around: match.focus, in: match.text)
        }
    }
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
    /// Recheck by the field's length and the text around an edit, never its whole value. Notes
    /// rebuilds its whole AXValue from what it shows on every read, so for a long note or one
    /// with collapsed sections, every whole read is slow and another chance to disagree.
    let checksLocally: Bool
    /// Write with AXSelectedText instead of pasting, decided once for the whole fix.
    let writesDirectly: Bool

    init(pid: pid_t, bundleIdentifier: String, element: AXUIElement, frame: NSRect?,
         value: String, selection: NSRange, readLimit: Int? = nil,
         selectionMode: AccessibilitySelectionMode = .range, hidden: HiddenText? = nil,
         checksLocally: Bool = false, writesDirectly: Bool = false) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.element = element
        self.frame = frame
        self.value = value
        self.selection = selection
        self.readLimit = readLimit
        self.selectionMode = selectionMode
        self.hidden = hidden
        self.checksLocally = checksLocally
        self.writesDirectly = writesDirectly
    }

    /// The same field showing `value` instead, as a verified write leaves it.
    func showing(_ value: String, selection: NSRange) -> AccessibilityField {
        AccessibilityField(pid: pid, bundleIdentifier: bundleIdentifier, element: element, frame: frame,
                           value: value, selection: selection, readLimit: readLimit,
                           selectionMode: selectionMode, hidden: hidden, checksLocally: checksLocally,
                           writesDirectly: writesDirectly)
    }

    /// This read, checked and written the way `captured` was. Those choices stay fixed for a fix.
    func keeping(_ captured: AccessibilityField) -> AccessibilityField {
        AccessibilityField(pid: pid, bundleIdentifier: bundleIdentifier, element: element, frame: frame,
                           value: value, selection: selection, readLimit: readLimit,
                           selectionMode: selectionMode, hidden: hidden,
                           checksLocally: captured.checksLocally, writesDirectly: captured.writesDirectly)
    }

    /// `focus` plus up to `flank` UTF-16 units on each side, in whole characters, so a shift
    /// next to an edit can't go unseen. Nil if `focus` splits a character.
    static func window(around focus: NSRange, in text: String, flank: Int = 32) -> NSRange? {
        guard let bounds = exactRange(focus, in: text) else { return nil }
        var start = bounds.lowerBound
        var used = 0
        while start > text.startIndex {
            let previous = text.index(before: start)
            let width = text.utf16.distance(from: previous, to: start)
            guard used + width <= flank else { break }
            used += width
            start = previous
        }
        var end = bounds.upperBound
        used = 0
        while end < text.endIndex {
            let next = text.index(after: end)
            let width = text.utf16.distance(from: end, to: next)
            guard used + width <= flank else { break }
            used += width
            end = next
        }
        return NSRange(start..<end, in: text)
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

    func check(_ current: Self) throws { try check(FieldReading(current)) }

    func check(_ current: FieldReading) throws {
        guard current.pid == pid, current.bundleIdentifier == bundleIdentifier,
              current.selectionMode == selectionMode,
              CFEqual(current.element, element) else { throw EditorError.cancelled }
        // Swift's String equality accepts canonically equivalent but differently encoded text.
        guard current.selection == selection, current.shows(value) else {
            throw EditorError.changed
        }
    }

    /// Throws unless the field still shows `value` and the same selection. A field that checks
    /// locally is judged around `focus` and the selection.
    @MainActor
    func check(using access: any AccessibilityAccess, around focus: NSRange,
               within duration: Duration = .milliseconds(500)) throws {
        try check(access.reading(of: self, showing: [(value, NSUnionRange(focus, selection))], within: duration))
    }
}

@MainActor
protocol AccessibilityAccess {
    func readForCapture() throws -> AccessibilityField
    func readForCapture(within duration: Duration) throws -> AccessibilityField
    func read() throws -> AccessibilityField
    func read(within duration: Duration) throws -> AccessibilityField
    /// The field's selection and length, and the text in the range `window` picks for that
    /// length, without reading its whole value. When `window` returns nil, no text is read.
    func readAround(_ window: (Int) -> NSRange?, within duration: Duration) throws -> FieldReading
    func attributedText(for range: NSRange, in field: AccessibilityField) throws -> NSAttributedString?
    func select(_ range: NSRange, in field: AccessibilityField) throws
    /// Dispatch exactly once. Keep the clipboard reserved through read-back.
    /// Only isolated test fixtures can replace text without a lease.
    func replaceSelection(with text: String, in field: AccessibilityField) throws -> PasteboardLease?
}

extension AccessibilityAccess {
    func attributedText(for range: NSRange, in field: AccessibilityField) throws -> NSAttributedString? { nil }
    func readForCapture() throws -> AccessibilityField { try read() }
    func readForCapture(within duration: Duration) throws -> AccessibilityField { try readForCapture() }
    func read(within duration: Duration) throws -> AccessibilityField { try read() }

    func readAround(_ window: (Int) -> NSRange?, within duration: Duration) throws -> FieldReading {
        let field = try read(within: duration)
        let units = field.value.utf16
        var seen = FieldReading.Seen.skipped
        if let span = window(units.count), span.location >= 0, span.length >= 0, NSMaxRange(span) <= units.count {
            let start = units.index(units.startIndex, offsetBy: span.location)
            guard let text = String(units[start..<units.index(start, offsetBy: span.length)]) else {
                throw EditorError.unreadable
            }
            seen = .part(span, text)
        }
        return FieldReading(pid: field.pid, bundleIdentifier: field.bundleIdentifier, element: field.element,
                            selectionMode: field.selectionMode, selection: field.selection,
                            count: units.count, seen: seen)
    }

    /// A fresh read to compare with `candidates`: whole texts `field` may show, each with the
    /// range its edit covers. A field that checks locally reads only its length and the text
    /// around the focus of the candidate with that length.
    func reading(of field: AccessibilityField, showing candidates: [(text: String, focus: NSRange)],
                 within duration: Duration) throws -> FieldReading {
        guard field.checksLocally else { return FieldReading(try read(within: duration)) }
        return try readAround(FieldReading.picking(candidates), within: duration)
    }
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
        if field.checksLocally { WriteTrace.note(.localCheck) }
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
        try snapshot.field.check(using: access, around: snapshot.target)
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

    private typealias Edit = (offset: Int, old: Substring, new: Substring)

    /// A plain paste inherits one style. Plan all edits before dispatch, including
    /// those for Undo, so no paste covers text with multiple styles.
    private func pieces(of snapshot: EditorSnapshot, to text: String) throws
        -> (edits: [Edit], reason: WriteTrace.Step)? {
        let plan = try Self.structuralPieces(of: snapshot, to: text)
        guard !snapshot.text.utf8.elementsEqual(text.utf8) else { return plan }
        let field = snapshot.field
        let browser = field.bundleIdentifier == "com.apple.Safari" || field.bundleIdentifier == "com.google.Chrome"
        // Include the adjacent characters to see style changes at selection edges.
        guard let window = AccessibilityField.window(around: snapshot.target, in: field.value, flank: browser ? 1 : 0),
              let styled = try access.attributedText(for: window, in: field) else { return plan }
        guard let bounds = AccessibilityField.exactRange(window, in: field.value),
              styled.string.utf8.elementsEqual(field.value[bounds].utf8) else { throw EditorError.changed }
        let styles = InlineStyles(styled)
        guard !styles.boundaries.isEmpty || !styles.links.isEmpty else { return plan }

        let start = snapshot.target.location - window.location
        func range(_ edit: Edit) -> Range<Int> {
            let lower = start + edit.offset
            return lower..<(lower + edit.old.utf16.count)
        }
        func needsSplit(_ edit: Edit) -> Bool {
            let span = range(edit)
            return styles.boundaries.intersects(integersIn: span.dropFirst()) || styles.links.intersects(integersIn: span)
        }
        let words = Self.pastesWholeWords(field)
        var result: [Edit] = []
        for edit in plan?.edits ?? [(0, snapshot.text[...], text[...])] {
            guard needsSplit(edit) else { result.append(edit); continue }
            guard let span = Self.changedSpan(edit.old, edit.new, wholeWords: words) else {
                throw EditorError.rejected
            }
            let offset = edit.offset + edit.old[..<span.old.startIndex].utf16.count
            let narrow: Edit = (offset, span.old, span.new)
            if !needsSplit(narrow) {
                result.append(narrow)
                continue
            }
            // Unchanged whitespace anchors independent corrections around styled
            // words. Reject a changed separator sequence or a mixed-style word.
            let parts = try Self.edits(from: String(edit.old), to: String(edit.new),
                                       trace: false, wholeWords: words, keeping: { $0.isWhitespace })
            for part in parts {
                let piece: Edit = (edit.offset + part.offset, part.old, part.new)
                guard !needsSplit(piece) else { throw EditorError.rejected }
                result.append(piece)
            }
        }
        if browser {
            // Chrome and Safari can turn the adjacent space into U+00A0 when
            // pasting up to a style change. Safari can also drop the style.
            let source = styled.string as NSString
            for edit in result {
                let end = range(edit).upperBound
                if styles.boundaries.contains(end), source.character(at: end) == 0x20 {
                    throw EditorError.rejected
                }
            }
        }
        return (result, .inlineStyles)
    }

    /// Ignore transient attributes such as spelling and grammar annotations.
    private struct InlineStyles {
        var boundaries = IndexSet()
        var links = IndexSet()

        init(_ text: NSAttributedString) {
            let keys: Set<NSAttributedString.Key> = [
                .font, .foregroundColor, .backgroundColor, .underlineStyle, .strikethroughStyle, .link, .baselineOffset,
                .init("AXFont"), .init("AXForegroundColor"), .init("AXBackgroundColor"), .init("AXUnderline"),
                .init("AXUnderlineColor"), .init("AXStrikethrough"), .init("AXStrikethroughColor"),
                .init("AXLink"), .init("AXSuperscript")
            ]
            var previous: NSDictionary?
            var cursor = 0
            while cursor < text.length {
                var run = NSRange()
                let attributes = text.attributes(at: cursor, effectiveRange: &run)
                let style = attributes.filter { keys.contains($0.key) } as NSDictionary
                if let previous, !previous.isEqual(style) { boundaries.insert(cursor) }
                if attributes[.link] != nil || attributes[.init("AXLink")] != nil {
                    links.insert(integersIn: cursor..<NSMaxRange(run))
                }
                previous = style
                cursor = NSMaxRange(run)
            }
        }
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
    private static func structuralPieces(of snapshot: EditorSnapshot, to text: String) throws
        -> (edits: [Edit], reason: WriteTrace.Step)? {
        guard !text.utf8.elementsEqual(snapshot.text.utf8) else { return nil }
        let hasNewline = snapshot.text.contains(where: \.isNewline) || text.contains(where: \.isNewline)
        let hasAttachment = snapshot.text.contains(where: isAttachment) || text.contains(where: isAttachment)
        guard hasNewline || hasAttachment else { return nil }
        let words = pastesWholeWords(snapshot.field)
        if hasNewline {
            let strict = snapshot.field.selectionMode == .textMarkers
            do {
                return (try edits(from: snapshot.text, to: text, trace: strict, wholeWords: words) {
                    $0.isNewline || isAttachment($0)
                }, .lineByLine)
            } catch {
                if strict { throw error }
                // Non-WebKit fields can fall back when a line break changes, as long as attachments stay untouched.
                guard hasAttachment else { return nil }
            }
        }
        return (try edits(from: snapshot.text, to: text, wholeWords: words, keeping: isAttachment), .aroundAttachments)
    }

    /// Notes' Smart Copy/Paste can add a space beside pasted text that touches a letter, so a
    /// paste of "he" over the "eh" in "teh" can leave "t he". Paste whole words there instead.
    static func pastesWholeWords(_ field: AccessibilityField) -> Bool {
        field.bundleIdentifier == "com.apple.Notes"
    }

    /// With `settle`, the caret ends after the target, as after a single paste.
    private func replacePieces(_ snapshot: EditorSnapshot, with text: String,
                               allowWrite: @escaping @MainActor () -> Bool,
                               settle: Bool = true) async throws -> EditorSnapshot {
        let planned: (edits: [Edit], reason: WriteTrace.Step)?
        do { planned = try pieces(of: snapshot, to: text) } catch {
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

    /// How far a Notes paste grows on each side to reach a whole word, in UTF-16 units.
    static let wordLimit = 32

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// U+FFFC stands for an attachment. A combining mark can join it into one character.
    static func isAttachment(_ character: Character) -> Bool {
        character.unicodeScalars.contains("\u{FFFC}")
    }

    /// The changed part of each piece between `kept` characters, in order. Each kept character
    /// must stay as it was, since no paste covers it. `offset` counts UTF-16 units into `original`.
    static func edits(from original: String, to text: String, trace: Bool = true, wholeWords: Bool = false,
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
            guard let span = changedSpan(old, new, wholeWords: wholeWords) else {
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
    /// The neighbor is never an attachment, which no paste may cover. With `wholeWords`, an edge
    /// where a letter or digit meets another grows to the end of that word, within the piece.
    static func changedSpan(_ original: Substring, _ text: Substring,
                            wholeWords: Bool = false) -> (old: Substring, new: Substring)? {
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
        // The text outside the span is the same on both sides, so both grow by the same characters.
        // Grow only where a letter or digit meets another, by at most `wordLimit` units a side.
        var grown = 0
        while wholeWords, old.startIndex > original.startIndex, new.startIndex > text.startIndex,
              let first = new.first, isWordCharacter(first) {
            let before = original[original.index(before: old.startIndex)]
            guard isWordCharacter(before), grown + before.utf16.count <= wordLimit else { break }
            grown += before.utf16.count
            old = original[original.index(before: old.startIndex)..<old.endIndex]
            new = text[text.index(before: new.startIndex)..<new.endIndex]
        }
        grown = 0
        while wholeWords, old.endIndex < original.endIndex, new.endIndex < text.endIndex,
              let last = new.last, isWordCharacter(last) {
            let after = original[old.endIndex]
            guard isWordCharacter(after), grown + after.utf16.count <= wordLimit else { break }
            grown += after.utf16.count
            old = original[old.startIndex..<original.index(after: old.endIndex)]
            new = text[new.startIndex..<text.index(after: new.endIndex)]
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
        let planned: (edits: [Edit], reason: WriteTrace.Step)?
        do { planned = try pieces(of: snapshot, to: text) } catch {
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
            guard let (old, new) = Self.changedSpan(original[...], text[...],
                                                    wholeWords: Self.pastesWholeWords(snapshot.field)) else {
                throw EditorError.rejected
            }
            let offset = original[..<old.startIndex].utf16.count
            let span = NSRange(location: snapshot.target.location + offset, length: old.utf16.count)
            let fragment = EditorSnapshot(text: String(old), isSelection: snapshot.isSelection,
                                          field: snapshot.field, target: span)
            // The full target was already checked for boundaries above.
            result = try await logged {
                try await self.replaceOnce(fragment, with: String(new), allowWrite: allowWrite)
            }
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
            if field.selection != snapshot.field.selection,
               (try? field.check(using: access, around: snapshot.target)) != nil {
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
               (try? field.check(using: access, around: snapshot.target)) != nil, !Task.isCancelled {
                try? access.select(snapshot.field.selection, in: field)
            }
            throw error
        }
        // A local check has to see the fix twice, so give it a little longer.
        let deadline = ContinuousClock.now + (field.checksLocally ? .milliseconds(1_500) : .seconds(1))
        let caret = NSRange(location: NSMaxRange(inserted), length: 0)
        var result: AccessibilityField
        do {
            result = try await readReplacement(field, expected: expected, inserted: inserted,
                                               target: snapshot.target, deadline: deadline)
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
            let around = [(text: field.value, focus: NSUnionRange(caret, field.selection))]
            guard let current = try transientReading(of: field, showing: around, until: .now + .milliseconds(100)) else {
                throw EditorError.changed
            }
            try sameField(field, current)
            guard current.selection.length == 0, current.shows(field.value) else {
                throw EditorError.changed
            }
            return current.selection
        }
    }

    private func confirmRange(_ range: NSRange, in field: AccessibilityField,
                              stage: WriteTrace.Step) async throws {
        let deadline = ContinuousClock.now + .milliseconds(250)
        let around = [(text: field.value, focus: NSUnionRange(range, field.selection))]
        var attempt = 0
        while true {
            try Task.checkCancellation()
            attempt += 1
            WriteTrace.detail(stage, .attempt(attempt), .range(range))
            if let current = try transientReading(of: field, showing: around, until: deadline) {
                try sameField(field, current)
                guard current.shows(field.value) else {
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

    /// Only observes, and stops at text that is neither the original nor the fix. A local read
    /// sees only part of the field, so there the fix has to show on two reads at least 80 ms
    /// apart, with only the fix between them, and the original counts as unchanged only while
    /// the selection is still where the write left it.
    private func readReplacement(_ field: AccessibilityField, expected: String, inserted: NSRange,
                                 target: NSRange, deadline: ContinuousClock.Instant) async throws -> AccessibilityField {
        let candidates = [(text: expected, focus: inserted), (text: field.value, focus: target)]
        var attempt = 0
        var lastObservedOriginal = false
        var firstMatch: ContinuousClock.Instant?
        while true {
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline {
                throw lastObservedOriginal ? EditorError.unchangedAfterWrite : EditorError.unexpectedResult
            }
            attempt += 1
            WriteTrace.note(.readBack)
            if let current = try transientReading(of: field, showing: candidates, until: deadline) {
                try sameField(field, current)
                WriteTrace.detail(.postWrite, .attempt(attempt), .field(current.count), .range(current.selection))
                lastObservedOriginal = false
                if current.shows(expected) {
                    let now = ContinuousClock.now
                    if !field.checksLocally || firstMatch.map({ $0.duration(to: now) >= .milliseconds(80) }) == true {
                        WriteTrace.note(.matched)
                        return current.field?.keeping(field) ?? field.showing(expected, selection: current.selection)
                    }
                    if firstMatch == nil {
                        firstMatch = now
                        WriteTrace.note(.matchedOnce)
                    }
                } else {
                    firstMatch = nil
                    guard current.shows(field.value) else {
                        WriteTrace.note(current.shows(expected, exactly: false) ? .normalization : .different)
                        throw EditorError.unexpectedResult
                    }
                    // A local read sees only the text around the edit. Once the caret has moved,
                    // the paste may have landed somewhere else, so this no longer proves nothing changed.
                    if field.checksLocally, current.selection != field.selection {
                        WriteTrace.note(.originalHere)
                        lastObservedOriginal = false
                    } else {
                        WriteTrace.note(.unchanged)
                        lastObservedOriginal = true
                    }
                }
            } else if ContinuousClock.now < deadline {
                lastObservedOriginal = false
                firstMatch = nil
            }
            if ContinuousClock.now + .milliseconds(28) >= deadline {
                throw lastObservedOriginal ? EditorError.unchangedAfterWrite : EditorError.unexpectedResult
            }
            try await waitForUpdate(attempt, until: deadline)
        }
    }

    private func sameField(_ field: AccessibilityField, _ result: FieldReading) throws {
        guard result.pid == field.pid, result.bundleIdentifier == field.bundleIdentifier,
              CFEqual(field.element, result.element) else {
            WriteTrace.note(.changedFocus)
            throw EditorError.cancelled
        }
    }

    private func sameField(_ field: AccessibilityField, _ result: AccessibilityField) throws {
        try sameField(field, FieldReading(result))
    }

    private func transientReading(of field: AccessibilityField, showing candidates: [(text: String, focus: NSRange)],
                                  until deadline: ContinuousClock.Instant) throws -> FieldReading? {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return nil }
        do { return try access.reading(of: field, showing: candidates, within: remaining) }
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
