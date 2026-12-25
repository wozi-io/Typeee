import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// AppKit can report -1 for a running editor. Resolve only the focused
/// application's metadata, then match its identity before reading any field.
@MainActor
enum ForegroundApplication {
    static var currentPID: pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return pid(of: app)
    }

    static func pid(of app: NSRunningApplication, trace: Bool = false) -> pid_t? {
        guard !app.isTerminated, let bundle = app.bundleIdentifier,
              NSWorkspace.shared.frontmostApplication == app else { return nil }
        let reported = app.processIdentifier
        if trace && reported <= 0 { WriteTrace.note(.focusResolve) }
        let result = resolve(reported: reported, focused: focusedApplicationPID) { pid in
            guard let owner = NSRunningApplication(processIdentifier: pid) else { return false }
            return owner == app && owner.bundleIdentifier == bundle && !owner.isTerminated
                && NSWorkspace.shared.frontmostApplication == app
        }
        if trace && reported <= 0 && result != nil { WriteTrace.note(.focusResolved) }
        return result
    }

    /// The frame of the app's frontmost window, in AppKit coordinates. The window server
    /// answers without waiting for the app, whether or not its text is readable.
    static func windowFrame(of pid: pid_t) -> NSRect? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[CFString: Any]] ?? []
        let window = windows.first {
            $0[kCGWindowOwnerPID] as? pid_t == pid && $0[kCGWindowLayer] as? Int == 0
                && $0[kCGWindowAlpha] as? Double != 0
        }
        guard let bounds = window?[kCGWindowBounds] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return appKitFrame(frame)
    }

    /// Accessibility and the window server measure down from the primary display's upper left.
    /// AppKit measures up.
    static func appKitFrame(_ frame: CGRect) -> NSRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return NSRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    static func resolve(reported: pid_t, focused: () -> pid_t?,
                        matches: (pid_t) -> Bool) -> pid_t? {
        if reported > 0 { return reported }
        guard let pid = focused(), pid > 0, matches(pid) else { return nil }
        return pid
    }

    private static func focusedApplicationPID() -> pid_t? {
        guard !IsSecureEventInputEnabled() else { return nil }
        let root = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(root, 0.08)
        defer { AXUIElementSetMessagingTimeout(root, 0) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, kAXFocusedApplicationAttribute as CFString, &value)
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            WriteTrace.note(.focusMissingApp, status: status)
            return nil
        }
        var pid: pid_t = 0
        let result = AXUIElementGetPid(value as! AXUIElement, &pid)
        guard result == .success, pid > 0 else {
            WriteTrace.note(.focusMismatch, status: result)
            return nil
        }
        return pid
    }
}

/// Electron hides its text from Accessibility until a client asks for it, then takes
/// about two seconds to expose it. Ask only an app that received a trigger, once per launch.
@MainActor
enum ElectronText {
    private static var asked: [NSRunningApplication: ContinuousClock.Instant] = [:]

    /// Returns when to stop waiting for the text, or nil if waiting can't help.
    /// Other apps reject the attribute, so no list of apps is needed.
    static func request(from app: NSRunningApplication, pid: pid_t) -> ContinuousClock.Instant? {
        if let deadline = asked[app] { return deadline > .now ? deadline : nil }
        guard !IsSecureEventInputEnabled() else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.5)
        let status = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        WriteTrace.note(.electronText, status: status)
        guard status == .success else { return nil }
        asked = asked.filter { !$0.key.isTerminated }
        let deadline = ContinuousClock.now + .seconds(5)
        asked[app] = deadline
        return deadline
    }
}

/// A batch read can succeed while returning an error for the individual key.
enum AttributeReadback {
    static func decode(_ slots: [AnyObject]?) -> (AXError, CFTypeRef?) {
        guard let slots, slots.count == 1 else { return (.failure, nil) }
        let slot = slots[0]
        if CFGetTypeID(slot) == CFNullGetTypeID() { return (.failure, nil) }
        if CFGetTypeID(slot) == AXValueGetTypeID() {
            let box = slot as! AXValue
            if AXValueGetType(box) == .axError {
                var error = AXError.failure
                guard AXValueGetValue(box, .axError, &error), error != .success else { return (.failure, nil) }
                return (error, nil)
            }
        }
        return (.success, slot)
    }

    // Notes 4.13 advertises AXDescription for the document but can return .failure
    // for both reads. Only the focused note body has this exception, never its parents.
    static func isNotesBody(host: EditorHost, level: Int, role: String?, identifier: String?) -> Bool {
        host == .notes && level == 0 && role == kAXTextAreaRole && identifier?.hasPrefix("Note[id=") == true
    }

    static let optionalKeys: Set<String> = [
        kAXSubroleAttribute, kAXSelectedTextRangesAttribute, kAXIsEditableAttribute,
        kAXEnabledAttribute, kAXPlaceholderValueAttribute, kAXDOMIdentifierAttribute,
        TextMarkerAttribute.editableAncestor,
    ]

    static func unlistedOptional(_ key: String, supported: [String]) -> Bool {
        optionalKeys.contains(key) && supported.contains(kAXRoleAttribute) && !supported.contains(key)
    }
}

private enum TextMarkerAttribute {
    static let webAreaRole = "AXWebArea"
    static let editableAncestor = "AXEditableAncestor"
    static let selectedRange = "AXSelectedTextMarkerRange"
    static let startMarker = "AXStartTextMarker"
    static let endMarker = "AXEndTextMarker"
    static let rangeForElement = "AXTextMarkerRangeForUIElement"
    static let elementForMarker = "AXUIElementForTextMarker"
    static let stringForRange = "AXStringForTextMarkerRange"
    static let lengthForRange = "AXLengthForTextMarkerRange"
    static let indexForMarker = "AXIndexForTextMarker"
    static let markerForIndex = "AXTextMarkerForIndex"
}

/// Validates WebKit text-marker reads against the document's UTF-16 boundaries.
enum TextMarkerSnapshot {
    enum ValidationError: Error, Equatable {
        case invalidSelection
        case invalidValue
        case invalidBoundary
        case inconsistentSelection
    }

    /// `text` must already be canonical. `leading` is the marker `canonical` removed from its start,
    /// which newer WebKit also counts in the prefix length.
    static func resolve(text: String, selected: String, startIndex: Int, endIndex: Int,
                        prefixLength: Int?, leading: Int = 0) throws(ValidationError) -> NSRange {
        guard startIndex >= 0, endIndex >= startIndex else { throw .invalidSelection }
        let length = endIndex - startIndex
        guard startIndex <= text.utf16.count, length <= text.utf16.count - startIndex else {
            throw .invalidValue
        }
        let range = NSRange(location: startIndex, length: length)
        guard let indices = AccessibilityField.exactRange(range, in: text) else {
            throw .invalidBoundary
        }
        if let prefixLength, prefixLength != startIndex, prefixLength != startIndex + leading {
            throw .inconsistentSelection
        }
        guard matches(selected, text[indices]) else {
            throw .inconsistentSelection
        }
        return range
    }

    // MARK: List markers

    // WebKit reports each list item's marker ("• ", "◦ ", "1. ", "a. " or a CSS string such as "–")
    // as text, but AXIndexForTextMarker and AXTextMarkerForIndex never count it. Older WebKit adds
    // it at the start of every list item's first line. Newer WebKit adds it only where the reported
    // range starts, so a selection that starts a list line reads "◦ Item" while its indices cover
    // "Item". Typeee works in the index space, which is also the text a paste replaces.

    /// Every marker form WebKit's list styles produce, and a few that typed text shares.
    private static var marker: Regex<Substring> { /[^\p{L}\p{N}\p{Z}\p{C}]{1,3} ?|(?:\p{Nd}{1,4}|[a-zA-Z]{1,3}|[ivxlcdmIVXLCDM]{1,8}|[α-ω]{1,2})[.)] |[〇一二三四五六七八九十百千]{1,4}、/ }

    /// A marker only ever comes before text on its line.
    static func listMarker(in line: Substring) -> Substring? {
        guard let match = line.prefixMatch(of: marker), match.range.upperBound < line.endIndex else { return nil }
        return line[match.range]
    }

    static func isListMarker(_ text: Substring) -> Bool { text.wholeMatch(of: marker) != nil }

    /// Removes the markers WebKit added to `reported`, a full read whose index-space length is
    /// `length`. When the marker-like line starts don't add up to the difference, `hasMarker`
    /// asks the editor about each one. It receives the line's index-space start, the line and
    /// the candidate marker. Returns the text and the length of a marker removed from its start.
    static func canonical(_ reported: String, length: Int,
                          hasMarker: (Int, Substring, Substring) throws -> Bool) throws -> (text: String, leading: Int) {
        let extra = reported.utf16.count - length
        guard extra >= 0 else { throw ValidationError.invalidValue }
        guard extra > 0 else { return (reported, 0) }
        let lines = reported.split(separator: "\n", omittingEmptySubsequences: false)
        let candidates = lines.map(listMarker)
        // A typed "- " or "1. " line also looks like a marker. Ask the editor only then.
        let balanced = candidates.reduce(0) { $0 + ($1?.utf16.count ?? 0) } == extra
        var text = ""
        var index = 0
        var leading = 0
        var checks = 0
        for (number, line) in lines.enumerated() {
            if number > 0 {
                text += "\n"
                index += 1
            }
            var kept = line
            if let candidate = candidates[number] {
                checks += balanced ? 0 : 1
                guard checks <= 64 else { throw ValidationError.invalidValue }
                if try balanced || hasMarker(index, line, candidate) {
                    kept = line[candidate.endIndex...]
                    if number == 0 { leading = candidate.utf16.count }
                }
            }
            text += kept
            index += kept.utf16.count
        }
        guard text.utf16.count == length else { throw ValidationError.invalidValue }
        return (text, leading)
    }

    /// Decides a line of a full read from `reported`, WebKit's text for the index range that starts
    /// the line and is as long as the line without `marker`. That range gets WebKit's marker on
    /// any version. Nil when the reply fits neither reading.
    static func lineHasMarker(_ line: Substring, marker: Substring, reported: String) -> Bool? {
        if reported.utf8.elementsEqual(line.utf8) { return true }
        // Without a marker, the line is all text and the range covers its first units.
        let units = line.utf16
        let rest = units.count - marker.utf16.count
        guard let cut = String.Index(units.index(units.startIndex, offsetBy: rest), within: line),
              matches(reported, line[..<cut]) else { return nil }
        return false
    }

    /// Whether `reported`, the text WebKit gives for a range, is `canonical` plus the markers it
    /// adds: at the start of the range, and on older WebKit at each later list line. Everything
    /// else must match byte for byte.
    static func matches(_ reported: String, _ canonical: Substring) -> Bool {
        if reported.utf8.elementsEqual(canonical.utf8) { return true }
        let left = reported.split(separator: "\n", omittingEmptySubsequences: false)
        let right = canonical.split(separator: "\n", omittingEmptySubsequences: false)
        guard left.count == right.count else { return false }
        return zip(left, right).allSatisfy { line, plain in
            if line.utf8.elementsEqual(plain.utf8) { return true }
            guard !plain.isEmpty, line.utf8.count > plain.utf8.count else { return false }
            let start = line.utf8.index(line.utf8.endIndex, offsetBy: -plain.utf8.count)
            guard let split = String.Index(start, within: line) else { return false }
            return line[split...].utf8.elementsEqual(plain.utf8) && isListMarker(line[..<split])
        }
    }
}

/// Chromium can truncate AXValue at 10,000 UTF-8 bytes, backing up to a scalar
/// boundary. AXNumberOfCharacters reports the same prefix. AXStringForRange
/// uses the underlying text and accepts UTF-16 offsets past that prefix.
struct AccessibilityText {
    // Bound both the number of AX calls and the size of the final response.
    static let rangeLimit = 1_048_576
    let value: String
    let readLimit: Int?

    /// Probe with empty ranges so we never assemble a document from
    /// different revisions. A nil probe means the offset is out of bounds.
    init(_ reported: String, read: (NSRange) throws -> String?) throws {
        guard (9_997...10_000).contains(reported.utf8.count) else {
            value = reported
            readLimit = nil
            return
        }

        func contains(_ offset: Int) throws -> Bool {
            guard let result = try read(NSRange(location: offset, length: 0)) else { return false }
            guard result.isEmpty else { throw EditorError.unreadable }
            return true
        }

        var end = reported.utf16.count
        guard try contains(end) else { throw EditorError.unreadable }
        if try contains(end + 1) {
            end += 1
            var outside = Self.rangeLimit + 1
            guard try !contains(outside) else { throw EditorError.unreadable }
            while outside - end > 1 {
                let middle = end + (outside - end) / 2
                if try contains(middle) { end = middle } else { outside = middle }
            }
        }

        guard let text = try read(NSRange(location: 0, length: end)), text.utf16.count == end else {
            throw EditorError.unreadable
        }
        guard text.utf8.starts(with: reported.utf8), try !contains(end + 1) else { throw EditorError.changed }
        value = text
        readLimit = Self.rangeLimit
    }
}

/// AXValue is usually the text AXSelectedTextRange counts in. Notes builds its value from what it
/// shows instead, leaving out collapsed sections and rewriting Math Notes results, while its
/// ranges, AXSelectedText, AXStringForRange and AXNumberOfCharacters keep counting the stored
/// text. Slicing that value at the range reads the wrong text.
enum RangeText {
    enum Disagreement: Equatable { case outOfBounds, boundary, selectedText }

    /// Why `text` can't be the text `range` counts in, or nil if it can.
    static func disagreement(_ text: String, range: NSRange, selected: String?) -> Disagreement? {
        guard range.location >= 0, range.length >= 0, range.location <= text.utf16.count,
              range.length <= text.utf16.count - range.location else { return .outOfBounds }
        guard let indices = AccessibilityField.exactRange(range, in: text) else { return .boundary }
        if let selected, !text[indices].utf8.elementsEqual(selected.utf8) { return .selectedText }
        return nil
    }

    /// The part of `stored` that `shown` leaves out or rewrites, from the first difference to the
    /// last, in UTF-16 units of `stored`. Nil when the two match.
    static func changedSpan(stored: String, shown: String) -> NSRange? {
        guard !stored.utf8.elementsEqual(shown.utf8) else { return nil }
        let old = Array(stored.utf16), new = Array(shown.utf16)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        return NSRange(location: prefix, length: old.count - prefix - suffix)
    }

    /// Whether `selection` includes any of `span`. An empty span marks text the app only adds,
    /// which a selection includes when the span lies strictly inside it.
    static func includes(_ selection: NSRange, _ span: NSRange) -> Bool {
        guard selection.length > 0 else { return false }
        guard span.length > 0 else { return span.location > selection.location && span.location < NSMaxRange(selection) }
        return NSIntersectionRange(selection, span).length > 0
    }

    /// A range-based field's text in the units AXSelectedTextRange counts.
    struct Contents: Equatable {
        let value: String
        let readLimit: Int?
        let selection: NSRange
        let hidden: HiddenText?
        /// AXNumberOfCharacters, when it agrees with `value`.
        var count: Int? = nil
        /// Whether `value` was read by range because AXValue disagreed with it.
        var byRange = false
    }

    /// Picks the text `range` counts in: AXValue as always, or the field read by range when the
    /// value disagrees with the range or with AXNumberOfCharacters (`count`). `complete` finishes
    /// a clipped value. `stored` reads the whole field by range, or nil if it can't give exactly
    /// that many units. `shown` is how the app shows a range, from AXAttributedStringForRange.
    /// With `trace`, the log records the decision and its lengths. Failures are always logged.
    @MainActor
    static func resolve(value: String, count: Int?, range: NSRange, selected: String?, trace: Bool = true,
                        complete: (String) throws -> AccessibilityText,
                        stored: (Int) throws -> String?,
                        shown: (NSRange) -> String?) throws -> Contents {
        var readable = count
        var unread: HiddenText?
        let lengths: [WriteTrace.Metric] = [.reported(value.utf16.count)] + (count.map { [.count($0)] } ?? [])
        if let count, count != value.utf16.count {
            // Trust the count over the value only if reading by range bears it out. A count that
            // stops short of the value only proves that this app counts differently.
            let text = try stored(count)
            if let text, !value.utf16.starts(with: text.utf16) {
                if trace { WriteTrace.detail(.rangeText, metrics: [.why(.countDisagrees)] + lengths) }
                return try storedContents(text, shown: value, range: range, selected: selected, trace: trace, showing: shown)
            }
            if trace { WriteTrace.detail(.countIgnored, metrics: [.why(text == nil ? .rangeUnreadable : .countShort)] + lengths) }
            readable = nil
            // An app that counts more than it reports may hide the rest, as Notes does with a
            // collapsed section. A fix of the whole value could paste over it. A selection still
            // has to match its selected text below.
            if count > value.utf16.count {
                unread = HiddenText(span: nil, inSelection: false)
                if trace { WriteTrace.detail(.hiddenText, metrics: lengths) }
            }
        }
        let text = try complete(value)
        guard let problem = disagreement(text.value, range: range, selected: selected) else {
            return Contents(value: text.value, readLimit: text.readLimit, selection: range, hidden: unread,
                            count: readable == text.value.utf16.count ? readable : nil)
        }
        // A clipped value was already completed by range, and without a count there's nothing to read.
        guard let readable, text.readLimit == nil, let full = try stored(readable) else { throw error(for: problem) }
        if trace { WriteTrace.detail(.rangeText, metrics: [.why(.selectionDisagrees)] + lengths) }
        return try storedContents(full, shown: value, range: range, selected: selected, trace: trace, showing: shown)
    }

    @MainActor
    private static func storedContents(_ stored: String, shown: String, range: NSRange, selected: String?,
                                       trace: Bool, showing: (NSRange) -> String?) throws -> Contents {
        if let problem = disagreement(stored, range: range, selected: selected) { throw error(for: problem) }
        var hidden: HiddenText?
        if let span = changedSpan(stored: stored, shown: shown) {
            var inSelection = includes(range, span)
            var check = WriteTrace.ShownCheck.notAsked
            // The span runs from the first difference to the last. Ask how the app shows the
            // selection alone, but only once its answer for the span proves it leaves text out.
            if inSelection {
                check = .unproven
                if let spanIndices = AccessibilityField.exactRange(span, in: stored),
                   let shownSpan = showing(span), !shownSpan.utf8.elementsEqual(stored[spanIndices].utf8) {
                    check = .proven
                    if let indices = AccessibilityField.exactRange(range, in: stored),
                       let visible = showing(range), visible.utf8.elementsEqual(stored[indices].utf8) {
                        inSelection = false
                    }
                }
            }
            hidden = HiddenText(span: span, inSelection: inSelection)
            if trace {
                WriteTrace.detail(.hiddenText, .field(stored.utf16.count), .range(span), .selection(inSelection), .shown(check))
            }
        }
        return Contents(value: stored, readLimit: AccessibilityText.rangeLimit, selection: range, hidden: hidden,
                        count: stored.utf16.count, byRange: true)
    }

    @MainActor
    private static func error(for problem: Disagreement) -> EditorError {
        switch problem {
        case .outOfBounds:
            WriteTrace.note(.invalidValue)
            return .unreadable
        case .boundary:
            WriteTrace.note(.invalidBoundary)
            return .unreadable
        case .selectedText:
            WriteTrace.note(.inconsistentSelection)
            return .changed
        }
    }
}

/// Fields Typeee rechecks by their length and the text around an edit instead of their whole
/// value. Notes rebuilds AXValue from what it shows on every read, and a field read by range has
/// an AXValue that disagrees with its ranges. Either way AXNumberOfCharacters has to agree with
/// the text, because a local check compares it.
@MainActor
enum LocalCheck {
    static let notes = "com.apple.Notes"
    /// The Notes probe turns this off to compare with whole-value checks.
    static var enabled = true

    static func applies(to bundleIdentifier: String, _ contents: RangeText.Contents) -> Bool {
        guard enabled, let count = contents.count, count == contents.value.utf16.count else { return false }
        return bundleIdentifier == notes || contents.byRange
    }
}

/// Where Typeee writes with AXSelectedText instead of pasting, which leaves the clipboard alone.
/// The writer is chosen before anything is sent. A failed write never falls back to a paste,
/// because the first one may still land. Off until a live check shows that in Notes the write
/// reaches the note itself, survives reopening, and undoes in one step.
@MainActor
enum DirectWrite {
    static let preferenceKey = "WriteNotesDirectly"

    static func chosen(for bundleIdentifier: String, element: AXUIElement,
                       selectionMode: AccessibilitySelectionMode) -> Bool {
        guard selectionMode == .range, bundleIdentifier == LocalCheck.notes,
              preferences.bool(forKey: preferenceKey) else { return false }
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private static var preferences: UserDefaults {
        #if TYPEEE_DISTRIBUTION
        AppModel.defaultPreferences
        #else
        .standard
        #endif
    }
}

/// macOS 27.3 can answer for a single app. AXIsProcessTrusted turns true once any app is allowed,
/// so it can't. Older SDKs lack the option, so look it up at run time.
@MainActor
enum AppAccess {
    private static let targetOption: String? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "kAXTrustedCheckOptionTargetBundleIdentifier"),
              let value = symbol.load(as: UnsafeRawPointer?.self) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }()

    /// Whether this macOS can answer for a single app.
    static var isAvailable: Bool { targetOption != nil }

    /// Whether Typeee may control the app, or nil where macOS has no per-app answer. Never prompts.
    static func allows(_ bundleIdentifier: String) -> Bool? {
        guard let targetOption else { return nil }
        let options = ["AXTrustedCheckOptionPrompt": false, targetOption: bundleIdentifier] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
}

/// Standalone terminals are rejected before requesting even the focused element (G7).
enum AccessibilityPolicy {
    private static let terminals: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.warp-stable", "dev.warp.warp-preview", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.termius-dmg.mac",
        "com.termius.mac", "com.cmuxterm.app", "com.github.eugeny.tabby", "com.panic.prompt3",
    ]

    static func checkApp(_ bundleIdentifier: String, pid: pid_t, secureInput: Bool, name: String? = nil) throws {
        guard !secureInput else { throw EditorError.secure }
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, !bundleIdentifier.isEmpty else {
            throw EditorError.unfocused
        }
        guard !terminals.contains(bundleIdentifier.lowercased()) else { throw EditorError.terminal }
        try checkMetadata([bundleIdentifier, name])
    }

    /// Whether an app with a window on screen kept its windows from Typeee, the way an app
    /// outside a macOS 27.3 per-app grant does. A busy app times out instead, and an app
    /// without Accessibility support says so.
    static func hidesWindows(status: AXError, count: Int?, timedOut: Bool) -> Bool {
        switch status {
        case .success: count == 0
        case .notImplemented, .invalidUIElement: false
        case .cannotComplete: !timedOut
        default: true
        }
    }

    /// macOS 27.3 answers -25211 for an app outside a per-app grant, while AXIsProcessTrusted
    /// stays true because another app is allowed. Before 27.3, -25211 meant no access at all,
    /// which the access check handles.
    static func failure(_ status: AXError, perAppGrants: Bool, trusted: () -> Bool) -> EditorError {
        perAppGrants && status == .apiDisabled && trusted() ? .appNotAllowed : .unreadable
    }

    // A terminal pane can be exposed as an ordinary editable AXTextArea.
    // Use accessibility labels and identifiers only, never window titles or field values.
    static func checkMetadata(_ labels: [String?]) throws {
        for case let label? in labels {
            if label.contains(/(?i)terminal|xterm|vterm|konsole|console|shell|command[ _-]?line|vt[0-9]{2,3}|(?:^|[^a-z0-9])(?:vt|pty|tty|ssh|bash|zsh|iterm2?|term|termux|cmdline|readline|repl)(?:$|[^a-z0-9])/) {
                throw EditorError.terminal
            }
        }
    }

    // Custom controls can expose a plain text role even for credentials.
    // Inspect just the field's labels, never its value or the app's name.
    static func checkSensitiveField(_ labels: [String?]) throws {
        for case let label? in labels {
            if label.contains(/(?i)password|passphrase|passcode|secure[ _-]?text[ _-]?field|one[ _-]?time[ _-]?(code|pin)|verification[ _-]?code|api[ _-]?key|(?:^|[^a-z0-9])(pin|otp|cvv|cvc)(?:$|[^a-z0-9])|密码|密碼|验证码|驗證碼/) {
                throw EditorError.secure
            }
        }
    }

    static func checkRole(_ role: String?, subrole: String?, editable: Bool? = nil, enabled: Bool? = nil) throws {
        guard role != kAXSecureTextFieldSubrole, subrole != kAXSecureTextFieldSubrole else {
            throw EditorError.secure
        }
        guard enabled != false, editable != false, let role, !role.isEmpty else { throw EditorError.unsupported }
        // An unmarked web page or group is not itself a text input. Custom
        // editors can opt in by exposing editability and a usable text range.
        guard role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole
                || role == kAXSearchFieldSubrole || editable == true else { throw EditorError.unsupported }
    }
}

/// Accessibility identifies the editor, selects the target and verifies each paste.
@MainActor
struct SystemAccessibilityAccess: AccessibilityAccess {
    private let allowedApplication: NSRunningApplication?
    private let pastes: Bool

    /// The integration test pins the adapter to its disposable host process. A pinned adapter
    /// writes with AXSelectedText unless `pastes`, which the Notes probe sets to test the paste
    /// Typeee really uses.
    init(only application: NSRunningApplication? = nil, pastes: Bool = false) {
        allowedApplication = application
        self.pastes = pastes
    }

    func readForCapture() throws -> AccessibilityField { try read(capturing: true) }
    func readForCapture(within duration: Duration) throws -> AccessibilityField {
        let parts = duration.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return try read(capturing: true, budget: min(0.5, seconds))
    }
    func read() throws -> AccessibilityField { try read(capturing: false) }

    func read(within duration: Duration) throws -> AccessibilityField {
        let parts = duration.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return try read(capturing: false, budget: min(0.5, seconds))
    }

    private func read(capturing: Bool, budget: TimeInterval = 0.5) throws -> AccessibilityField {
        let request = Request(budget: budget)
        let (pid, identifier, element) = try request.focusedField(only: allowedApplication)
        let selectionMode: AccessibilitySelectionMode
        if try request.canSelect(on: element) {
            selectionMode = .range
        } else if try request.canSelectMarkers(on: element) {
            selectionMode = .textMarkers
        } else {
            if capturing {
                WriteTrace.detail(.capabilities, .canSetRange(false), .host(EditorHost(identifier)))
            }
            throw EditorError.rejected
        }
        if capturing {
            WriteTrace.detail(.capabilities, .canSetRange(true), .host(EditorHost(identifier)))
        }
        if selectionMode == .range,
           let ranges = try request.attribute(kAXSelectedTextRangesAttribute, of: element) as? [Any],
           ranges.count > 1 {
            WriteTrace.detail(.multipleSelections, .attempt(ranges.count))
            throw EditorError.unsupported
        }
        let value: String
        let range: NSRange
        let readLimit: Int?
        var hidden: HiddenText?
        var checksLocally = false
        switch selectionMode {
        case .range:
            let contents = try request.contents(of: element, only: allowedApplication, trace: capturing)
            value = contents.value
            range = contents.selection
            readLimit = contents.readLimit
            hidden = contents.hidden
            checksLocally = LocalCheck.applies(to: identifier, contents)
        case .textMarkers:
            let contents = try request.markerContents(of: element)
            value = contents.text
            range = contents.selection
            readLimit = nil
        }
        let frame = try? request.windowFrame(of: element)
        guard request.remaining > 0 else { throw EditorError.unreadable }
        guard ForegroundApplication.currentPID == pid,
              !IsSecureEventInputEnabled() else { throw EditorError.cancelled }
        // Decided at capture only. Later reads keep the captured choice.
        let writesDirectly = capturing && allowedApplication == nil
            && DirectWrite.chosen(for: identifier, element: element, selectionMode: selectionMode)
        return AccessibilityField(pid: pid, bundleIdentifier: identifier, element: element,
                                  frame: frame, value: value, selection: range,
                                  readLimit: readLimit, selectionMode: selectionMode, hidden: hidden,
                                  checksLocally: checksLocally, writesDirectly: writesDirectly)
    }

    func readAround(_ window: (Int) -> NSRange?, within duration: Duration) throws -> FieldReading {
        let parts = duration.components
        let request = Request(budget: min(0.5, Double(parts.seconds) + Double(parts.attoseconds) / 1e18))
        let (pid, identifier, element) = try request.focusedField(only: allowedApplication)
        let reading = try request.around(element, pid: pid, identifier: identifier, window: window)
        guard request.remaining > 0 else { throw EditorError.unreadable }
        guard ForegroundApplication.currentPID == pid,
              !IsSecureEventInputEnabled() else { throw EditorError.cancelled }
        return reading
    }

    func attributedText(for range: NSRange, in field: AccessibilityField) throws -> NSAttributedString? {
        // Only query verified AX ranges. Text markers and partially hidden text
        // can refer to different offsets. Keep local checks local on long notes.
        guard field.selectionMode == .range, field.hidden == nil, !field.checksLocally,
              range.length > 0, range.length <= AccessibilityText.rangeLimit else { return nil }
        let request = Request()
        let (pid, id, element) = try request.focusedField(only: allowedApplication)
        guard pid == field.pid, id == field.bundleIdentifier, CFEqual(element, field.element) else {
            throw EditorError.cancelled
        }
        return try request.attributedText(for: range, of: element)
    }

    func select(_ range: NSRange, in field: AccessibilityField) throws {
        switch field.selectionMode {
        case .range:
            var span = CFRange(location: range.location, length: range.length)
            guard let value = AXValueCreate(.cfRange, &span) else { throw EditorError.rejected }
            try set(kAXSelectedTextRangeAttribute, value: value, in: field, around: range)
        case .textMarkers:
            try selectMarkers(range, in: field)
        }
    }

    func replaceSelection(with text: String, in field: AccessibilityField) throws -> PasteboardLease? {
        // The cross-process smoke test is pinned to its own disposable host. Unless the Notes
        // probe asks to paste, it must never touch the user's clipboard or send keyboard events.
        if allowedApplication != nil && !pastes {
            try set(kAXSelectedTextAttribute, value: text as CFString, in: field, around: field.selection)
            return nil
        }
        if allowedApplication == nil, field.writesDirectly {
            WriteTrace.note(.directWrite)
            guard field.selection.length > 0, PasteAction.inputIsClear(pid: field.pid) else {
                throw EditorError.cancelled
            }
            try set(kAXSelectedTextAttribute, value: text as CFString, in: field, around: field.selection)
            return nil
        }
        guard field.selection.length > 0, PasteAction.inputIsClear(pid: field.pid) else {
            throw EditorError.cancelled
        }
        WriteTrace.note(.pasteLookup)
        let action = try PasteAction.find(in: field.pid)
        let shortcut = action == nil ? PasteShortcut.prepare() : nil
        guard action != nil || shortcut != nil else {
            WriteTrace.note(.noPaste)
            throw EditorError.rejected
        }
        try field.check(using: self, around: field.selection)
        guard PasteAction.inputIsClear(pid: field.pid) else { throw EditorError.cancelled }
        let lease: PasteboardLease
        do {
            lease = try PasteboardLease.prepare(text)
        } catch {
            let reason: WriteTrace.ClipboardFailure = switch error as? PasteboardLease.Failure {
            case .busy: .busy
            case .denied: .denied
            case .unreadable: .unreadable
            case .promised: .promised
            case .tooLarge: .tooLarge
            case .changed: .changed
            case .writeFailed: .writeFailed
            case .restoreFailed: .restoreFailed
            case .none: .other
            }
            WriteTrace.detail(.pasteFailed, .clipboard(reason))
            if reason == .denied { throw EditorError.pasteAccessDenied }
            throw EditorError.rejected
        }
        do {
            try field.check(using: self, around: field.selection)
            try Task.checkCancellation()
            guard lease.isCurrent, PasteAction.inputIsClear(pid: field.pid) else { throw EditorError.cancelled }
            if let action {
                try action.perform(using: lease)
            } else {
                guard let shortcut, shortcut.send(to: field.pid, using: lease) else {
                    WriteTrace.note(.noShortcut)
                    throw EditorError.rejected
                }
                WriteTrace.note(.shortcutPaste)
            }
            return lease
        } catch {
            WriteTrace.restore(lease)
            throw error
        }
    }

    /// A field that checks locally is rechecked around `focus` and its selection.
    private func set(_ key: String, value: CFTypeRef, in field: AccessibilityField, around focus: NSRange) throws {
        let request = Request()
        let (pid, identifier, element) = try request.focusedField(only: allowedApplication)
        guard pid == field.pid, identifier == field.bundleIdentifier, CFEqual(field.element, element) else {
            throw EditorError.cancelled
        }
        if field.checksLocally {
            let around = [(text: field.value, focus: NSUnionRange(focus, field.selection))]
            try field.check(request.around(element, pid: pid, identifier: identifier, window: FieldReading.picking(around)))
        } else {
            let current = try request.contents(of: element, only: allowedApplication)
            guard current.selection == field.selection, current.value.utf8.elementsEqual(field.value.utf8) else {
                throw EditorError.changed
            }
        }
        guard ForegroundApplication.currentPID == pid,
              !IsSecureEventInputEnabled() else { throw EditorError.cancelled }
        try request.limitTimeout(on: element)
        let result = AXUIElementSetAttributeValue(element, key as CFString, value)
        WriteTrace.note(key == kAXSelectedTextAttribute ? .axWrite : .axSelect, status: result)
        // A text write may have landed whatever the call answers. Only reading the field
        // back can tell, so never report it as not written from here.
        if key == kAXSelectedTextAttribute { return }
        guard result == .success else { throw EditorError.rejected }
    }

    private func selectMarkers(_ range: NSRange, in field: AccessibilityField) throws {
        let request = Request()
        let (pid, identifier, element) = try request.focusedField(only: allowedApplication)
        guard pid == field.pid, identifier == field.bundleIdentifier, CFEqual(field.element, element) else {
            throw EditorError.cancelled
        }
        let current = try request.markerContents(of: element)
        let text = current.text
        guard current.selection == field.selection, text.utf8.elementsEqual(field.value.utf8) else {
            throw EditorError.changed
        }
        let startOffset = current.origin + range.location
        guard let expectedIndices = AccessibilityField.exactRange(range, in: text),
              let startMarker = try request.textMarker(forIndex: startOffset, on: element) else {
            throw EditorError.rejected
        }
        let endOffset = startOffset + range.length
        let endMarker: AXTextMarker
        if range.length == 0 {
            endMarker = startMarker
        } else {
            guard let resolved = try request.textMarker(forIndex: endOffset, on: element) else {
                throw EditorError.rejected
            }
            endMarker = resolved
        }
        let markerRange = AXTextMarkerRangeCreate(kCFAllocatorDefault, startMarker, endMarker)
        // A range that starts a list line reads with the item's marker, which the selection excludes.
        guard try request.index(for: startMarker, on: element) == startOffset,
              try (range.length == 0 || request.index(for: endMarker, on: element) == endOffset),
              let preview = try request.string(for: markerRange, on: element),
              TextMarkerSnapshot.matches(preview, text[expectedIndices]) else {
            throw EditorError.rejected
        }
        guard ForegroundApplication.currentPID == pid,
              !IsSecureEventInputEnabled() else { throw EditorError.cancelled }
        try request.limitTimeout(on: element)
        let result = AXUIElementSetAttributeValue(element, TextMarkerAttribute.selectedRange as CFString, markerRange)
        WriteTrace.note(.axSelect, status: result)
        guard result == .success else { throw EditorError.rejected }
    }

    @MainActor
    private struct Request {
        private let deadline: TimeInterval
        init(budget: TimeInterval = 0.5) { deadline = ProcessInfo.processInfo.systemUptime + budget }
        var remaining: Double { deadline - ProcessInfo.processInfo.systemUptime }

        func limitTimeout(on element: AXUIElement) throws {
            let seconds = remaining
            guard seconds > 0, AXUIElementSetMessagingTimeout(element, Float(seconds)) == .success else {
                throw EditorError.unreadable
            }
        }

        func focusedField(only allowed: NSRunningApplication?) throws -> (pid_t, String, AXUIElement) {
            guard let app = NSWorkspace.shared.frontmostApplication, let identifier = app.bundleIdentifier else {
                WriteTrace.note(.focusMissingApp)
                throw EditorError.unfocused
            }
            if let allowed, allowed.isTerminated || app != allowed { throw EditorError.cancelled }
            guard let pid = ForegroundApplication.pid(of: app) else {
                WriteTrace.note(.focusMismatch)
                throw EditorError.cancelled
            }
            try AccessibilityPolicy.checkApp(identifier, pid: pid, secureInput: IsSecureEventInputEnabled(),
                                             name: app.localizedName)
            // Some AppKit editors briefly expose only the window on the
            // application root. Ask the system for its actual focused element,
            // never search the window for an arbitrary editable descendant.
            do {
                return (pid, identifier, try focusedElement(on: AXUIElementCreateApplication(pid), owner: pid,
                                                            host: EditorHost(identifier)))
            } catch let failure as EditorError where failure == .unfocused || failure == .unreadable {
                noteFocusedWindow(pid)
                guard remaining > 0 else { throw failure }
                guard ForegroundApplication.currentPID == pid,
                      !IsSecureEventInputEnabled() else { throw EditorError.cancelled }
                WriteTrace.note(.focusSystem)
                let root = AXUIElementCreateSystemWide()
                // macOS 27.3 reportedly answers the system-wide element with -25204 even for an
                // allowed app. Cap the wait there, so the checks below keep their time.
                var lookup = self
                if #available(macOS 27.3, *) { lookup = Request(budget: max(0, min(0.1, remaining))) }
                do {
                    // Setting the timeout on this particular element is process-wide.
                    defer { AXUIElementSetMessagingTimeout(root, 0) }
                    return (pid, identifier, try focusedElement(on: root, owner: pid, host: EditorHost(identifier),
                                                                lookup: lookup))
                } catch let failure as EditorError where failure == .unfocused || failure == .unreadable {
                    if #available(macOS 27.3, *), refusesTypeee(identifier, pid: pid) { throw EditorError.appNotAllowed }
                    throw failure
                }
            }
        }

        /// Whether the app has a focused window at all, so the log can tell an app that reports
        /// nothing apart from a click outside any text. Reads no titles or text.
        private func noteFocusedWindow(_ pid: pid_t) {
            #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
            let app = AXUIElementCreateApplication(pid)
            guard remaining > 0, AXUIElementSetMessagingTimeout(app, Float(min(0.05, remaining))) == .success else { return }
            var window: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window)
            var role: CFTypeRef?
            if status == .success, let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
                AXUIElementSetMessagingTimeout(window as! AXUIElement, Float(min(0.05, max(0.01, remaining))))
                AXUIElementCopyAttributeValue(window as! AXUIElement, kAXSubroleAttribute as CFString, &role)
            }
            WriteTrace.detail(.focusWindow, metrics: [.status(status)] + ((role as? String).map { [.role($0)] } ?? []))
            #endif
        }

        /// Whether the app keeps its windows from Typeee, unless macOS's per-app answer allows it.
        @available(macOS 27.3, *)
        private func refusesTypeee(_ identifier: String, pid: pid_t) -> Bool {
            // The option is undocumented, so it may only overrule the window check, never replace it.
            if let allowed = AppAccess.allows(identifier) {
                WriteTrace.detail(.appAccess, .allowed(allowed))
                if allowed { return false }
            }
            return hidesWindows(pid)
        }

        /// An app outside a macOS 27.3 per-app grant looks as if nothing in it has focus.
        /// Tell that apart from a click outside any text by its windows: the window server
        /// shows them on screen, but the app doesn't list them for Typeee.
        private func hidesWindows(_ pid: pid_t) -> Bool {
            guard ForegroundApplication.windowFrame(of: pid) != nil else { return false }
            let seconds = min(0.1, remaining)
            guard seconds > 0 else { return false }
            let app = AXUIElementCreateApplication(pid)
            guard AXUIElementSetMessagingTimeout(app, Float(seconds)) == .success else { return false }
            let start = ProcessInfo.processInfo.systemUptime
            var windows: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let count = (windows as? [AnyObject])?.count
            WriteTrace.detail(.appWindows, metrics: [.status(status), .duration(Int(elapsed * 1000))]
                              + (count.map { [.windows($0)] } ?? []))
            return AccessibilityPolicy.hidesWindows(status: status, count: count, timedOut: elapsed >= seconds * 0.9)
        }

        private func focusedElement(on root: AXUIElement, owner pid: pid_t, host: EditorHost,
                                    lookup: Request? = nil) throws -> AXUIElement {
            guard let ref = try (lookup ?? self).attribute(kAXFocusedUIElementAttribute, of: root),
                  CFGetTypeID(ref) == AXUIElementGetTypeID() else {
                WriteTrace.note(.focusMissing)
                throw EditorError.unfocused
            }
            let element = ref as! AXUIElement
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else {
                WriteTrace.note(.changedFocus)
                throw EditorError.cancelled
            }
            return try checkContext(element, owner: pid, host: host)
        }

        private func checkContext(_ element: AXUIElement, owner pid: pid_t, host: EditorHost) throws -> AXUIElement {
            var node = element
            // Bound traversal for deep web accessibility trees and malformed parent cycles.
            for level in 0..<8 {
                let role = try attribute(kAXRoleAttribute, of: node) as? String
                if role == kAXWindowRole || role == kAXApplicationRole {
                    guard level > 0 else {
                        WriteTrace.note(.focusContainer)
                        throw EditorError.unfocused
                    }
                    break
                }
                let subrole = try attribute(kAXSubroleAttribute, of: node) as? String
                if role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole { throw EditorError.secure }
                if level == 0 {
                    let editable = try attribute(kAXIsEditableAttribute, of: node) as? Bool
                    let enabled = try attribute(kAXEnabledAttribute, of: node) as? Bool
                    do {
                        try AccessibilityPolicy.checkRole(role, subrole: subrole,
                                                          editable: editable, enabled: enabled)
                    } catch EditorError.unsupported where editable != false && enabled != false {
                        guard let resolved = try editableTextMarkerTarget(for: node, owner: pid) else {
                            WriteTrace.detail(.roleUnsupported, metrics: [.role(role ?? "none"), .editable(editable)]
                                              + (subrole.map { [.role($0)] } ?? []))
                            throw EditorError.unsupported
                        }
                        if !CFEqual(resolved, node) {
                            try checkLeafSafety(node)
                            try checkAncestors(resolved)
                            return resolved
                        }
                    }
                    // TextEdit's native document view has no embedded terminal.
                    // Accessing its optional ancestor metadata can
                    // fail even when the document's text API is available.
                    if host == .textEdit && role == kAXTextAreaRole {
                        WriteTrace.note(.axDocument)
                        return element
                    }
                }
                let identifier = try attribute(kAXIdentifierAttribute, of: node) as? String
                let notesBody = AttributeReadback.isNotesBody(host: host, level: level, role: role, identifier: identifier)
                let labels = try [
                    role, subrole,
                    attribute(kAXRoleDescriptionAttribute, of: node) as? String,
                    attribute(kAXDescriptionAttribute, of: node, notesBody: notesBody) as? String,
                    identifier,
                ]
                try AccessibilityPolicy.checkMetadata(labels)
                if level == 0 {
                    try AccessibilityPolicy.checkSensitiveField(labels + [
                        attribute(kAXPlaceholderValueAttribute, of: node) as? String,
                        attribute(kAXDOMIdentifierAttribute, of: node) as? String,
                    ])
                }
                guard let parent = try attribute(kAXParentAttribute, of: node),
                      CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                node = parent as! AXUIElement
            }
            return element
        }

        private func checkAncestors(_ element: AXUIElement) throws {
            var node = element
            for level in 0..<8 {
                let role = try attribute(kAXRoleAttribute, of: node) as? String
                if role == kAXWindowRole || role == kAXApplicationRole {
                    guard level > 0 else {
                        WriteTrace.note(.focusContainer)
                        throw EditorError.unfocused
                    }
                    break
                }
                let subrole = try attribute(kAXSubroleAttribute, of: node) as? String
                if role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole {
                    throw EditorError.secure
                }
                let labels = try [
                    role, subrole,
                    attribute(kAXRoleDescriptionAttribute, of: node) as? String,
                    attribute(kAXDescriptionAttribute, of: node) as? String,
                    attribute(kAXIdentifierAttribute, of: node) as? String,
                ]
                try AccessibilityPolicy.checkMetadata(labels)
                if level == 0 {
                    try AccessibilityPolicy.checkSensitiveField(labels + [
                        attribute(kAXPlaceholderValueAttribute, of: node) as? String,
                        attribute(kAXDOMIdentifierAttribute, of: node) as? String,
                    ])
                }
                guard let parent = try attribute(kAXParentAttribute, of: node),
                      CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                node = parent as! AXUIElement
            }
        }

        private func checkLeafSafety(_ element: AXUIElement) throws {
            let role = try attribute(kAXRoleAttribute, of: element) as? String
            let subrole = try attribute(kAXSubroleAttribute, of: element) as? String
            if role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole {
                throw EditorError.secure
            }
            let labels = try [
                role, subrole,
                attribute(kAXRoleDescriptionAttribute, of: element) as? String,
                attribute(kAXDescriptionAttribute, of: element) as? String,
                attribute(kAXIdentifierAttribute, of: element) as? String,
            ]
            try AccessibilityPolicy.checkMetadata(labels)
            try AccessibilityPolicy.checkSensitiveField(labels + [
                attribute(kAXPlaceholderValueAttribute, of: element) as? String,
                attribute(kAXDOMIdentifierAttribute, of: element) as? String,
            ])
        }

        /// WebKit editable documents (such as Apple Mail compose) expose AXWebArea without
        /// AXIsEditable or AXSelectedTextRange. Verify editability at both selection endpoints
        /// via AXEditableAncestor before accepting the text-marker surface.
        private func editableTextMarkerTarget(for element: AXUIElement, owner pid: pid_t) throws -> AXUIElement? {
            guard try canSelectMarkers(on: element) else { return nil }
            guard let rangeRef = try attribute(TextMarkerAttribute.selectedRange, of: element),
                  CFGetTypeID(rangeRef) == AXTextMarkerRangeGetTypeID() else { return nil }
            let markerRange = rangeRef as! AXTextMarkerRange
            let startMarker = AXTextMarkerRangeCopyStartMarker(markerRange)
            let endMarker = AXTextMarkerRangeCopyEndMarker(markerRange)
            guard let startElement = try uiElement(for: startMarker, on: element) else { return nil }
            let endElement: AXUIElement
            if CFEqual(startMarker, endMarker) {
                endElement = startElement
            } else {
                guard let resolved = try uiElement(for: endMarker, on: element) else { return nil }
                endElement = resolved
            }
            try checkLeafSafety(startElement)
            if !CFEqual(startElement, endElement) {
                try checkLeafSafety(endElement)
            }
            guard let startEditable = try editableAncestor(of: startElement) else { return nil }
            let endEditable: AXUIElement
            if CFEqual(startElement, endElement) {
                endEditable = startEditable
            } else {
                guard let resolved = try editableAncestor(of: endElement) else { return nil }
                endEditable = resolved
            }
            guard CFEqual(startEditable, endEditable) else { return nil }
            var targetOwner: pid_t = 0
            guard AXUIElementGetPid(startEditable, &targetOwner) == .success, targetOwner == pid else {
                WriteTrace.note(.changedFocus)
                throw EditorError.cancelled
            }
            guard try attribute(kAXEnabledAttribute, of: startEditable) as? Bool != false,
                  try attribute(kAXIsEditableAttribute, of: startEditable) as? Bool != false else {
                return nil
            }
            return startEditable
        }

        private func editableAncestor(of element: AXUIElement) throws -> AXUIElement? {
            if let ancestor = try attribute(TextMarkerAttribute.editableAncestor, of: element),
               CFGetTypeID(ancestor) == AXUIElementGetTypeID() {
                return (ancestor as! AXUIElement)
            }
            if try attribute(kAXIsEditableAttribute, of: element) as? Bool == true {
                return element
            }
            return nil
        }

        private func selection(of element: AXUIElement) throws -> NSRange {
            var selection = CFRange()
            guard try value(kAXSelectedTextRangeAttribute, of: element, type: .cfRange, into: &selection),
                  selection.location >= 0, selection.length >= 0 else {
                WriteTrace.note(.invalidSelection)
                throw EditorError.unreadable
            }
            return NSRange(location: selection.location, length: selection.length)
        }

        private func string(for range: NSRange, of element: AXUIElement) throws -> String? {
            try Task.checkCancellation()
            guard !IsSecureEventInputEnabled() else { throw EditorError.secure }
            var span = CFRange(location: range.location, length: range.length)
            guard let parameter = AXValueCreate(.cfRange, &span) else { throw EditorError.unreadable }
            try limitTimeout(on: element)
            var result: CFTypeRef?
            let status = AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &result)
            // Chromium reports noValue past the end. NSTextView reports
            // illegalArgument. Neither status is valid for the full read.
            if range.length == 0 && (status == .noValue || status == .illegalArgument) { return nil }
            guard status == .success, let string = result as? String else {
                WriteTrace.note(.axStringForRange, status: status)
                throw status == .success ? EditorError.unreadable : failure(status)
            }
            return string
        }

        func contents(of element: AXUIElement, only allowed: NSRunningApplication?,
                      trace: Bool = false) throws -> RangeText.Contents {
            guard !IsSecureEventInputEnabled() else { throw EditorError.secure }
            let range = try selection(of: element)
            let selected = try attribute(kAXSelectedTextAttribute, of: element) as? String
            guard let value = try attribute(kAXValueAttribute, of: element) as? String else {
                WriteTrace.note(.invalidValue)
                throw EditorError.unreadable
            }
            // Optional. Without it, the value has to speak for itself, as it always did.
            let count = (try? attribute(kAXNumberOfCharactersAttribute, of: element)) as? Int
            return try RangeText.resolve(
                value: value, count: count, range: range, selected: selected, trace: trace,
                complete: { value in
                    let text = try AccessibilityText(value) { try string(for: $0, of: element) }
                    if text.readLimit != nil {
                        // The extra round trips can outlast a focus or selection change.
                        let (_, _, focused) = try focusedField(only: allowed)
                        guard CFEqual(focused, element) else { throw EditorError.cancelled }
                        guard try selection(of: element) == range else { throw EditorError.changed }
                        WriteTrace.detail(.axStringForRange, .field(text.value.utf16.count))
                    }
                    return text
                },
                stored: { count in
                    guard count > 0, count <= AccessibilityText.rangeLimit else { return nil }
                    do {
                        guard let stored = try string(for: NSRange(location: 0, length: count), of: element),
                              stored.utf16.count == count else { return nil }
                        return stored
                    } catch EditorError.unreadable {
                        return nil
                    }
                },
                shown: { try? attributedText(for: $0, of: element)?.string })
        }

        /// The selection, the length and the text in the range `window` picks for that length,
        /// without AXValue. Notes builds that from what it shows, which costs a whole note.
        func around(_ element: AXUIElement, pid: pid_t, identifier: String,
                    window: (Int) -> NSRange?) throws -> FieldReading {
            guard !IsSecureEventInputEnabled() else { throw EditorError.secure }
            if let ranges = try attribute(kAXSelectedTextRangesAttribute, of: element) as? [Any], ranges.count > 1 {
                WriteTrace.detail(.multipleSelections, .attempt(ranges.count))
                throw EditorError.unsupported
            }
            let range = try selection(of: element)
            guard let count = try attribute(kAXNumberOfCharactersAttribute, of: element) as? Int, count >= 0 else {
                WriteTrace.note(.invalidValue)
                throw EditorError.unreadable
            }
            var seen = FieldReading.Seen.skipped
            if let span = window(count), span.location >= 0, span.length >= 0, NSMaxRange(span) <= count {
                let text = span.length == 0 ? "" : try string(for: span, of: element)
                guard let text, text.utf16.count == span.length else {
                    WriteTrace.note(.invalidValue)
                    throw EditorError.unreadable
                }
                seen = .part(span, text)
            }
            return FieldReading(pid: pid, bundleIdentifier: identifier, element: element, selectionMode: .range,
                                selection: range, count: count, seen: seen)
        }

        func attributedText(for range: NSRange, of element: AXUIElement) throws -> NSAttributedString? {
            var span = CFRange(location: range.location, length: range.length)
            guard let parameter = AXValueCreate(.cfRange, &span) else { return nil }
            let shown = try parameterizedAttribute(kAXAttributedStringForRangeParameterizedAttribute,
                                                   of: element, parameter: parameter)
            return shown as? NSAttributedString
        }

        /// The field's text in WebKit's index space, without the list markers WebKit adds,
        /// so `selection` and `origin + selection` can be used as text-marker indices.
        struct MarkerContents {
            let text: String
            let selection: NSRange
            let origin: Int
        }

        func markerContents(of element: AXUIElement) throws -> MarkerContents {
            guard !IsSecureEventInputEnabled() else { throw EditorError.secure }
            guard let rangeRef = try attribute(TextMarkerAttribute.selectedRange, of: element),
                  CFGetTypeID(rangeRef) == AXTextMarkerRangeGetTypeID() else {
                WriteTrace.note(.invalidSelection)
                throw EditorError.unreadable
            }
            let selectionRange = rangeRef as! AXTextMarkerRange
            let startMarker = AXTextMarkerRangeCopyStartMarker(selectionRange)
            let endMarker = AXTextMarkerRangeCopyEndMarker(selectionRange)
            guard let fullRange = try fullMarkerRange(of: element),
                  let reported = try string(for: fullRange, on: element),
                  let selected = try string(for: selectionRange, on: element) else {
                WriteTrace.note(.invalidValue)
                throw EditorError.unreadable
            }
            let fullStart = AXTextMarkerRangeCopyStartMarker(fullRange)
            let fullEnd = AXTextMarkerRangeCopyEndMarker(fullRange)
            guard let origin = try index(for: fullStart, on: element),
                  let end = try index(for: fullEnd, on: element), end >= origin else {
                WriteTrace.note(.invalidValue)
                throw EditorError.unreadable
            }
            guard let startIndex = try index(for: startMarker, on: element),
                  let endIndex = try index(for: endMarker, on: element) else {
                WriteTrace.note(.invalidSelection)
                throw EditorError.unreadable
            }
            let text: String
            let leading: Int
            do {
                (text, leading) = try TextMarkerSnapshot.canonical(reported, length: end - origin) { start, line, marker in
                    try hasListMarker(marker, at: origin + start, line: line, on: element)
                }
            } catch {
                WriteTrace.note(.invalidValue)
                throw EditorError.unreadable
            }
            if text.utf16.count != reported.utf16.count { WriteTrace.note(.listMarkers) }
            let prefixRange = AXTextMarkerRangeCreate(kCFAllocatorDefault, fullStart, startMarker)
            let prefixLength = try length(for: prefixRange, on: element)
            do {
                let range = try TextMarkerSnapshot.resolve(
                    text: text, selected: selected,
                    startIndex: startIndex - origin, endIndex: endIndex - origin,
                    prefixLength: prefixLength, leading: leading
                )
                return MarkerContents(text: text, selection: range, origin: origin)
            } catch .invalidSelection {
                WriteTrace.note(.invalidSelection)
                throw EditorError.unreadable
            } catch .invalidValue {
                WriteTrace.note(.invalidValue)
                throw EditorError.unreadable
            } catch .invalidBoundary {
                WriteTrace.note(.invalidBoundary)
                throw EditorError.unreadable
            } catch .inconsistentSelection {
                WriteTrace.note(.inconsistentSelection)
                throw EditorError.changed
            }
        }

        private func fullMarkerRange(of element: AXUIElement) throws -> AXTextMarkerRange? {
            if let ref = try parameterizedAttribute(TextMarkerAttribute.rangeForElement,
                                                    of: element, parameter: element),
               CFGetTypeID(ref) == AXTextMarkerRangeGetTypeID() {
                return (ref as! AXTextMarkerRange)
            }
            guard try attribute(kAXRoleAttribute, of: element) as? String == TextMarkerAttribute.webAreaRole,
                  let startRef = try attribute(TextMarkerAttribute.startMarker, of: element),
                  let endRef = try attribute(TextMarkerAttribute.endMarker, of: element),
                  CFGetTypeID(startRef) == AXTextMarkerGetTypeID(),
                  CFGetTypeID(endRef) == AXTextMarkerGetTypeID() else { return nil }
            return AXTextMarkerRangeCreate(kCFAllocatorDefault,
                                           startRef as! AXTextMarker,
                                           endRef as! AXTextMarker)
        }

        /// Whether a line of a full read starts with a marker WebKit added, rather than typed text
        /// that looks like one. A range that starts the line gets WebKit's marker on any version.
        private func hasListMarker(_ marker: Substring, at index: Int, line: Substring,
                                   on element: AXUIElement) throws -> Bool {
            let rest = line.utf16.count - marker.utf16.count
            guard let start = try textMarker(forIndex: index, on: element),
                  let end = try textMarker(forIndex: index + rest, on: element),
                  let reported = try string(for: AXTextMarkerRangeCreate(kCFAllocatorDefault, start, end),
                                            on: element) else { throw EditorError.unreadable }
            guard let marked = TextMarkerSnapshot.lineHasMarker(line, marker: marker, reported: reported) else {
                throw EditorError.unreadable
            }
            return marked
        }

        func uiElement(for marker: AXTextMarker, on element: AXUIElement) throws -> AXUIElement? {
            guard let ref = try parameterizedAttribute(TextMarkerAttribute.elementForMarker,
                                                       of: element, parameter: marker),
                  CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return (ref as! AXUIElement)
        }

        func string(for range: AXTextMarkerRange, on element: AXUIElement) throws -> String? {
            try parameterizedAttribute(TextMarkerAttribute.stringForRange, of: element, parameter: range) as? String
        }

        func length(for range: AXTextMarkerRange, on element: AXUIElement) throws -> Int? {
            (try parameterizedAttribute(TextMarkerAttribute.lengthForRange, of: element, parameter: range) as? NSNumber)?.intValue
        }

        func index(for marker: AXTextMarker, on element: AXUIElement) throws -> Int? {
            (try parameterizedAttribute(TextMarkerAttribute.indexForMarker, of: element, parameter: marker) as? NSNumber)?.intValue
        }

        func textMarker(forIndex index: Int, on element: AXUIElement) throws -> AXTextMarker? {
            guard let ref = try parameterizedAttribute(TextMarkerAttribute.markerForIndex,
                                                       of: element, parameter: NSNumber(value: index)),
                  CFGetTypeID(ref) == AXTextMarkerGetTypeID() else { return nil }
            return (ref as! AXTextMarker)
        }

        private func failure(_ status: AXError) -> EditorError {
            var perApp = false
            if #available(macOS 27.3, *) { perApp = true }
            let failure = AccessibilityPolicy.failure(status, perAppGrants: perApp, trusted: AXIsProcessTrusted)
            if failure == .appNotAllowed { WriteTrace.note(.apiRefused, status: status) }
            return failure
        }

        func parameterizedAttribute(_ key: String, of element: AXUIElement,
                                    parameter: CFTypeRef) throws -> CFTypeRef? {
            try limitTimeout(on: element)
            var result: CFTypeRef?
            let status = AXUIElementCopyParameterizedAttributeValue(element, key as CFString, parameter, &result)
            switch status {
            case .success: return result
            case .attributeUnsupported, .noValue, .parameterizedAttributeUnsupported, .notImplemented: return nil
            default:
                WriteTrace.note(.axParameterized, status: status)
                throw failure(status)
            }
        }

        func attribute(_ key: String, of element: AXUIElement, notesBody: Bool = false) throws -> CFTypeRef? {
            try limitTimeout(on: element)
            var result: CFTypeRef?
            var status = AXUIElementCopyAttributeValue(element, key as CFString, &result)
            #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
            if status != .success {
                switch key {
                case kAXFocusedUIElementAttribute: WriteTrace.note(.focusMissing, status: status)
                case kAXSelectedTextRangeAttribute: WriteTrace.note(.axReadRange, status: status)
                case kAXValueAttribute: WriteTrace.note(.axReadValue, status: status)
                case kAXSelectedTextAttribute: WriteTrace.note(.axReadSelection, status: status)
                default:
                    if status != .noValue && status != .attributeUnsupported {
                        let step: WriteTrace.Step = switch key {
                        case kAXRoleAttribute: .axRole
                        case kAXSubroleAttribute: .axSubrole
                        case kAXDescriptionAttribute: .axDescription
                        case kAXRoleDescriptionAttribute: .axRoleDescription
                        case kAXIdentifierAttribute: .axIdentifier
                        case kAXParentAttribute: .axParent
                        case kAXSelectedTextRangesAttribute: .axReadRanges
                        default: .axRead
                        }
                        WriteTrace.note(step, status: status)
                    }
                }
            }
            #endif
            if status == .failure {
                // Retry this single key on the same element. Never combine a
                // metadata check with a read of the document's contents.
                try limitTimeout(on: element)
                var values: CFArray?
                status = AXUIElementCopyMultipleAttributeValues(element, [key] as CFArray, [], &values)
                if status == .success {
                    (status, result) = AttributeReadback.decode(values as? [AnyObject])
                }
                WriteTrace.note(.axAlternate, status: status)
                if status == .failure && notesBody && key == kAXDescriptionAttribute { return nil }
                if status == .failure && AttributeReadback.optionalKeys.contains(key) {
                    try limitTimeout(on: element)
                    var names: CFArray?
                    if AXUIElementCopyAttributeNames(element, &names) == .success,
                       let supported = names as? [String], AttributeReadback.unlistedOptional(key, supported: supported) {
                        WriteTrace.note(.axUnlisted)
                        return nil
                    }
                }
            }
            switch status {
            case .success: return result
            case .attributeUnsupported, .noValue: return nil
            default: throw failure(status)
            }
        }

        func canSelect(on element: AXUIElement) throws -> Bool {
            try limitTimeout(on: element)
            var settable: DarwinBoolean = false
            let status = AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable)
            if status != .success { WriteTrace.note(.axRangeSettable, status: status) }
            switch status {
            case .success: return settable.boolValue
            case .attributeUnsupported, .noValue: return false
            default: throw failure(status)
            }
        }

        func canSelectMarkers(on element: AXUIElement) throws -> Bool {
            try limitTimeout(on: element)
            var settable: DarwinBoolean = false
            let status = AXUIElementIsAttributeSettable(element, TextMarkerAttribute.selectedRange as CFString, &settable)
            switch status {
            case .success: return settable.boolValue
            case .attributeUnsupported, .noValue, .notImplemented: return false
            default: throw failure(status)
            }
        }

        func value<T: BitwiseCopyable>(_ key: String, of element: AXUIElement,
                                       type: AXValueType, into result: inout T) throws -> Bool {
            guard let ref = try attribute(key, of: element), CFGetTypeID(ref) == AXValueGetTypeID() else {
                return false
            }
            return AXValueGetValue(ref as! AXValue, type, &result)
        }

        func windowFrame(of element: AXUIElement) throws -> NSRect? {
            guard let ref = try attribute(kAXWindowAttribute, of: element),
                  CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            let window = ref as! AXUIElement
            var origin = CGPoint.zero
            var size = CGSize.zero
            guard try value(kAXPositionAttribute, of: window, type: .cgPoint, into: &origin),
                  try value(kAXSizeAttribute, of: window, type: .cgSize, into: &size) else { return nil }
            return ForegroundApplication.appKitFrame(CGRect(origin: origin, size: size))
        }
    }
}
