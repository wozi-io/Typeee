import AppKit
import ApplicationServices
import Foundation

// The probe has no floating window or drag gestures.
@MainActor enum HUD { static let dragging = false }

private struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Opt-in live check of Typeee's Accessibility code against Apple Notes. It makes two throwaway
/// notes in a folder of its own, drives only those, and deletes them. Writes use AXSelectedText,
/// never the clipboard or the keyboard, unless `--paste` asks for the paste Typeee really uses.
/// That saves the clipboard first and restores it after each write. `--whole` rechecks the whole
/// note on every read, the way Typeee did before local checks, to compare the two.
/// Any text it prints comes from its own notes.
/// `--apps` instead lists how each running app answers, with no text at all.
@MainActor
@main
private enum NotesProbe {
    static let notesID = "com.apple.Notes"
    static let image = "\u{FFFC}"
    static var failures = 0
    static var mainNote = ""
    /// Typeee's own trace of every capture and write, printed at the end.
    static var trace: ReplacementLog?

    static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        print("INFO  \(ProcessInfo.processInfo.operatingSystemVersionString), trusted=\(AXIsProcessTrusted())")
        if CommandLine.arguments.contains("--apps") {
            listApps()
            finish()
        }
        if let allowed = AppAccess.allows(notesID) { print("INFO  macOS per-app answer for Notes: \(allowed)") }
        guard AXIsProcessTrusted() else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            print("STOP  Allow TypeeeNotesProbe to control your computer (on macOS 27.3, allow it for Notes), then run again.")
            exit(2)
        }
        do { try await runNotes() } catch { check(false, "Probe stopped: \(error)") }
        printTrace()
        finish()
    }

    static func finish() -> Never {
        print("RESULT \(failures == 0 ? "PASS" : "FAIL") failures=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }

    static func check(_ ok: Bool, _ label: String) {
        print((ok ? "PASS  " : "FAIL  ") + label)
        if !ok { failures += 1 }
    }

    static func info(_ text: String) { print("INFO  " + text) }

    static func shown(_ text: String) -> String {
        text.replacingOccurrences(of: image, with: "[attachment]").replacingOccurrences(of: "\n", with: "⏎")
    }

    // MARK: Notes

    static func runNotes() async throws {
        let token = UUID().uuidString.prefix(8)
        let folder = "Typeee Probe \(token)"
        let title = "Typeee probe \(token)"
        let mathTitle = "Typeee probe math \(token)"
        let png = try imageData()
        let main = """
            <div><h1>\(title)</h1></div>\
            <div>Look at teh photo<img src='data:image/png;base64,\(png)'> and teh chart.</div>\
            <div><h2>Folded</h2></div><div>Hidden teh text.</div>\
            <div><h2>Open</h2></div><div>Visible teh text.</div>
            """
        let math = "<div><h1>\(mathTitle)</h1></div><div>Total teh 2*3=</div><div>Price 10-4=</div>"
        let ids = try script("""
            tell application "Notes"
                set probeFolder to make new folder with properties {name:"\(folder)"}
                set mathNote to make new note at probeFolder with properties {body:"\(math)"}
                set mainNote to make new note at probeFolder with properties {body:"\(main)"}
                return (id of mainNote) & linefeed & (id of mathNote)
            end tell
            """).components(separatedBy: "\n")
        mainNote = ids[0]
        defer {
            _ = try? script("""
                tell application "Notes"
                    repeat with probeID in {"\(ids[0])", "\(ids.last ?? ids[0])"}
                        delete note id probeID
                    end repeat
                    delete folder "\(folder)"
                end tell
                """)
            info("Deleted the probe notes and folder. Notes keeps them in Recently Deleted.")
        }
        guard let notes = NSRunningApplication.runningApplications(withBundleIdentifier: notesID).first else {
            throw ProbeError("Notes isn't running")
        }
        let app = AXUIElementCreateApplication(notes.processIdentifier)
        let pastes = CommandLine.arguments.contains("--paste")
        if CommandLine.arguments.contains("--whole") { LocalCheck.enabled = false }
        info("Writes \(pastes ? "by pasting, as Typeee does" : "with AXSelectedText"), "
             + "rechecks \(LocalCheck.enabled ? "around each edit" : "the whole note")")
        let editor = AccessibilityEditor(access: SystemAccessibilityAccess(only: notes, pastes: pastes))
        let scratch = FileManager.default.temporaryDirectory.appending(path: "TypeeeNotesProbe-\(UUID().uuidString)")
        let log = ReplacementLog(directory: scratch)
        editor.debugLog = log
        trace = log

        // With an empty editor, Notes can ignore "show note" until a folder is open.
        _ = try script("""
            tell application "Notes"
                activate
                show folder "\(folder)"
            end tell
            """)
        let body = try await show(ids[0], marker: title, in: app, pid: notes.processIdentifier)
        try await attachments(body, editor: editor)
        try await nativeUndo(body, app: app, editor: editor)
        try await collapsedSection(body, app: app, editor: editor)
        if ids.count > 1 {
            let mathBody = try await show(ids[1], marker: mathTitle, in: app, pid: notes.processIdentifier)
            try await mathNote(mathBody, editor: editor)
        }
    }

    static func attachments(_ body: AXUIElement, editor: AccessibilityEditor) async throws {
        let original = try stored(body)
        info("Stored text: \(shown(original))")
        check(value(body) == original, "AXValue matches the stored text while nothing is collapsed")
        guard original.contains(image) else {
            info("SKIP attachments: Notes didn't turn the image into an attachment")
            return
        }
        let attachments = try attachmentCount()
        // Notes may put the image in its own paragraph. Keep the separators it stored.
        guard let span = original.range(of: #"Look at teh photo\s*\uFFFC\s*and teh chart\."#,
                                        options: .regularExpression) else {
            throw ProbeError("Couldn't locate the sentence around the attachment")
        }
        let line = String(original[span])
        let fixed = line.replacingOccurrences(of: "teh", with: "the")
        try await select(body, NSRange(span, in: original))
        let target = try await traced { try editor.capture() }
        guard target.isSelection, target.text == line else {
            throw ProbeError("Didn't capture the expected selection around the attachment")
        }
        check(true, "Captures a selection that holds an attachment")
        let after = try await editor.replace(target, with: fixed)
        let written = try stored(body)
        check(written.contains(fixed), "Writes the fix around the attachment")
        check(try savedText().contains("Look at the photo"), "Notes keeps the fix in the note itself, not just on screen")
        let survived = try attachmentCount()
        check(survived == attachments, "The attachment survives the fix")
        _ = try await editor.replace(after, with: line)
        let undone = try stored(body)
        let kept = try attachmentCount()
        check(undone == original && kept == attachments, "Undo restores the text and keeps the attachment")

        // The whole note, with nothing selected, the way a stream writes it.
        try await select(body, NSRange(location: (original as NSString).length, length: 0))
        let whole = try await traced { try editor.capture() }
        check(!whole.isSelection && whole.text == original, "Captures the whole note when nothing is selected")
        let corrected = original.replacingOccurrences(of: "teh", with: "the")
        let streamed = try await editor.replaceIncrement(whole, with: corrected)
        let done = try await editor.finishIncrement(streamed)
        let streamedText = try stored(body)
        let streamedCount = try attachmentCount()
        check(streamedText == corrected && streamedCount == attachments, "Streams a whole-note fix around the attachment")
        _ = try await editor.replace(done, with: original)
        let restored = try stored(body)
        check(restored == original, "Undo restores the whole note")
    }

    /// A fix Notes saved and can take back with its own Undo, in one step.
    static func nativeUndo(_ body: AXUIElement, app: AXUIElement, editor: AccessibilityEditor) async throws {
        let before = try stored(body)
        let chart = (before as NSString).range(of: "teh chart")
        guard chart.location != NSNotFound else {
            info("SKIP Notes Undo: the note has no \"teh chart\"")
            return
        }
        try await select(body, NSRange(location: chart.location, length: 3))
        let word = try await traced { try editor.capture() }
        _ = try await editor.replace(word, with: "the")
        check(try stored(body).contains("the chart."), "Fixes one word for the Notes Undo check")
        check(try savedText().contains("the chart."), "Notes saves that fix in the note")
        guard pressUndo(in: app) else {
            check(false, "Notes offers Edit > Undo after the fix")
            return
        }
        try await Task.sleep(for: .milliseconds(400))
        check(try stored(body) == before, "One Notes Undo puts back the text from before the fix")
    }

    static func collapsedSection(_ body: AXUIElement, app: AXUIElement, editor: AccessibilityEditor) async throws {
        let expanded = try stored(body)
        try await select(body, NSRange(location: (expanded as NSString).range(of: "Folded").location + 2, length: 0))
        guard press("Collapse Section", in: app) else {
            info("SKIP collapsed section: Notes offered no Collapse Section command here")
            return
        }
        try await Task.sleep(for: .milliseconds(400))
        let storedText = try stored(body)
        let valueText = value(body) ?? ""
        info("Collapsed. AXValue: \(shown(valueText))")
        check(storedText == expanded, "AXStringForRange still returns the collapsed text")
        let leftOut = !valueText.contains("Hidden teh text.")
        info("AXValue \(leftOut ? "leaves out" : "still includes") the collapsed section")
        let hidden = (storedText as NSString).range(of: "Hidden teh text.")
        info("AXAttributedStringForRange \(attributed(body, hidden) == "Hidden teh text." ? "returns" : "leaves out") the collapsed text")

        let visible = (storedText as NSString).range(of: "Visible teh text.")
        try await select(body, NSRange(location: NSMaxRange(visible), length: 0))
        await expect(.partlyHidden, "Refuses a whole-note fix while a section is collapsed", leftOut) { try editor.capture() }

        try await select(body, NSRange(location: visible.location + 8, length: 3))
        let word = try await traced { try editor.capture() }
        check(word.text == "teh", "Captures a selection after the collapsed section")
        _ = try await editor.replace(word, with: "the")
        let afterFix = try stored(body)
        check(afterFix.contains("Visible the text.") && afterFix.contains("Hidden teh text."),
              "Fixes the selection and leaves the collapsed text alone")

        let folded = (afterFix as NSString).range(of: "Folded")
        let visibleNow = (afterFix as NSString).range(of: "Visible the text.")
        try await select(body, NSRange(location: folded.location, length: NSMaxRange(visibleNow) - folded.location))
        await expect(.partlyHidden, "Refuses a selection across the collapsed section", leftOut) { try editor.capture() }

        _ = press("Expand All Sections", in: app)
        try await Task.sleep(for: .milliseconds(400))
        let reopened = try stored(body)
        check(value(body) == reopened, "AXValue matches the stored text again once expanded")
    }

    static func mathNote(_ body: AXUIElement, editor: AccessibilityEditor) async throws {
        try await Task.sleep(for: .milliseconds(600))
        let storedText = try stored(body)
        let valueText = value(body) ?? ""
        info("Math stored: \(shown(storedText))")
        info("Math AXValue: \(shown(valueText))")
        guard storedText != valueText else {
            info("Notes shows this math as stored, so there is nothing to refuse")
            return
        }
        let product = (storedText as NSString).range(of: "2*3")
        if product.location != NSNotFound {
            try await select(body, product)
            await expect(.partlyHidden, "Refuses a selection that includes a calculation shown differently", true) {
                try editor.capture()
            }
        }
    }

    /// Fails only when `required`. Otherwise reports what happened.
    static func expect(_ error: EditorError, _ label: String, _ required: Bool,
                       _ body: () throws -> EditorSnapshot) async {
        do {
            let snapshot = try await traced(body)
            if required { check(false, label + ", but captured \(shown(snapshot.text))") }
            else { info(label + ": not needed, captured \(shown(snapshot.text))") }
        } catch let issue as EditorError {
            if required || issue == error { check(issue == error, label + (issue == error ? "" : ", got \(issue)")) }
            else { info(label + ": got \(issue)") }
        } catch {
            check(false, label + ", got \(error)")
        }
    }

    /// A capture is only the first step. Logging a standalone capture as a complete
    /// fix would mark it failed even on success, since the write has its own entry.
    static func traced(_ body: () throws -> EditorSnapshot) async throws -> EditorSnapshot {
        guard let trace else { return try body() }
        return try await trace.capture(.capture) { try body() }
    }

    /// Typeee's log for this run. It holds only the probe's own text.
    static func printTrace() {
        guard let trace, let data = try? String(contentsOf: trace.file, encoding: .utf8) else { return }
        for line in data.split(separator: "\n") {
            guard let entry = try? JSONDecoder().decode(ReplacementLog.Entry.self, from: Data(line.utf8)) else { continue }
            let event = entry.event == "event" ? "capture" : entry.event
            print("TRACE \(event)\(entry.outcome.map { " \($0)" } ?? "")")
            for step in entry.steps { print("      \(step)") }
        }
        try? FileManager.default.removeItem(at: trace.file.deletingLastPathComponent())
    }

    // MARK: Accessibility

    static func show(_ id: String, marker: String, in app: AXUIElement, pid: pid_t) async throws -> AXUIElement {
        _ = try script("tell application \"Notes\"\nshow note id \"\(id)\"\nactivate\nend tell")
        for attempt in 0..<60 {
            if attempt == 15 {
                info("Retrying with an explicit Notes selection")
                _ = try script("""
                    tell application "Notes"
                        set selection to {note id "\(id)"}
                        show note id "\(id)"
                    end tell
                    """)
            }
            try await Task.sleep(for: .milliseconds(100))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let body = textArea(in: app, starting: marker) else { continue }
            AXUIElementSetAttributeValue(body, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            if let focused = attribute(app, kAXFocusedUIElementAttribute), CFEqual(focused, body) { return body }
        }
        throw ProbeError("Notes didn't focus the note \(marker). Check the screen lock and the selected folder in Notes.")
    }

    static func textArea(in app: AXUIElement, starting marker: String) -> AXUIElement? {
        var queue = (attribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        var visited = 0
        while !queue.isEmpty, visited < 4_000 {
            let node = queue.removeFirst()
            visited += 1
            if attribute(node, kAXRoleAttribute) as? String == kAXTextAreaRole,
               let text = try? stored(node), text.hasPrefix(marker + "\n") || text == marker {
                return node
            }
            queue += (attribute(node, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        }
        return nil
    }

    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 1)
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success ? result : nil
    }

    static func value(_ element: AXUIElement) -> String? { attribute(element, kAXValueAttribute) as? String }

    static func stored(_ element: AXUIElement) throws -> String {
        guard let count = attribute(element, kAXNumberOfCharactersAttribute) as? Int,
              let text = parameterized(element, kAXStringForRangeParameterizedAttribute,
                                       NSRange(location: 0, length: count)) as? String else {
            throw ProbeError("AXStringForRange failed")
        }
        return text
    }

    static func attributed(_ element: AXUIElement, _ range: NSRange) -> String? {
        (parameterized(element, kAXAttributedStringForRangeParameterizedAttribute, range) as? NSAttributedString)?.string
    }

    static func parameterized(_ element: AXUIElement, _ key: String, _ range: NSRange) -> CFTypeRef? {
        var span = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &span) else { return nil }
        var result: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(element, key as CFString, parameter, &result)
        return status == .success ? result : nil
    }

    static func select(_ element: AXUIElement, _ range: NSRange) async throws {
        var span = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &span),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success else {
            throw ProbeError("Couldn't select \(range)")
        }
        try await Task.sleep(for: .milliseconds(150))
    }

    /// Presses a menu item by its English title.
    static func press(_ title: String, in app: AXUIElement) -> Bool {
        guard let bar = attribute(app, kAXMenuBarAttribute) else { return false }
        var queue = [bar as! AXUIElement]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            if attribute(node, kAXTitleAttribute) as? String == title, attribute(node, kAXEnabledAttribute) as? Bool == true {
                return AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
            }
            queue += (attribute(node, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        }
        return false
    }

    /// Presses Notes' Undo command, found by its Command-Z shortcut and English title.
    static func pressUndo(in app: AXUIElement) -> Bool {
        guard let bar = attribute(app, kAXMenuBarAttribute) else { return false }
        var queue = [bar as! AXUIElement]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            if (attribute(node, kAXTitleAttribute) as? String)?.hasPrefix("Undo") == true,
               (attribute(node, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "Z",
               (attribute(node, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue == 0,
               attribute(node, kAXEnabledAttribute) as? Bool == true {
                return AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
            }
            queue += (attribute(node, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        }
        return false
    }

    // MARK: Setup

    static func script(_ source: String) throws -> String {
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error), error == nil else {
            throw ProbeError("AppleScript failed: \(error?[NSAppleScript.errorMessage] ?? "unknown"). Allow TypeeeNotesProbe to control Notes.")
        }
        return result.stringValue ?? ""
    }

    /// The note as Notes saved it, read through AppleScript instead of Accessibility.
    static func savedText() throws -> String {
        try script("tell application \"Notes\" to get plaintext of note id \"\(mainNote)\"")
    }

    static func attachmentCount() throws -> Int {
        Int(try script("tell application \"Notes\" to count attachments of note id \"\(mainNote)\"")) ?? -1
    }

    static func imageData() throws -> String {
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
            NSColor.systemOrange.setFill()
            rect.fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw ProbeError("No image") }
        return png.base64EncodedString()
    }

    // MARK: Apps

    /// How each running app answers Typeee, with status codes only.
    static func listApps() {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focus: CFTypeRef?
        let start = ProcessInfo.processInfo.systemUptime
        let systemStatus = AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focus)
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        AXUIElementSetMessagingTimeout(system, 0)
        info("system-wide focus status=\(systemStatus.rawValue) elapsedMS=\(elapsed)")
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.25)
            var windows: CFTypeRef?
            let windowStatus = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &windows)
            var focused: CFTypeRef?
            let focusStatus = AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &focused)
            let count = (windows as? [AnyObject]).map { "\($0.count)" } ?? "-"
            let perApp = AppAccess.allows(id).map { "\($0)" } ?? "n/a"
            print("APP   \(id) windows=\(windowStatus.rawValue)/\(count) focus=\(focusStatus.rawValue) perApp=\(perApp)")
        }
    }
}
