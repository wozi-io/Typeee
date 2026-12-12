import AppKit
import ApplicationServices
import Foundation

/// Use the real NSTextView accessibility implementation even without permission
/// to test across processes. No keyboard events or pasteboard access are needed.
@MainActor
private struct LocalTextView: AccessibilityAccess {
    let view: NSTextView
    private let identity = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)

    func read() throws -> AccessibilityField {
        guard let text = view.accessibilityValue() else { throw EditorError.unreadable }
        return AccessibilityField(
            pid: ProcessInfo.processInfo.processIdentifier, bundleIdentifier: "fixture",
            element: identity, frame: nil, value: text, selection: view.accessibilitySelectedTextRange()
        )
    }

    func select(_ range: NSRange, in field: AccessibilityField) {
        view.setAccessibilitySelectedTextRange(range)
    }

    func replaceSelection(with text: String, in field: AccessibilityField) -> PasteboardLease? {
        view.setAccessibilitySelectedText(text)
        return nil
    }
}

@MainActor
@main
private enum AccessibilitySmoke {
    static let original = "👋 Fix teh typo.\nPreserve this line."
    static let corrected = "👋 Fix the first typo.\nPreserve this line."

    static func main() async {
        let application = NSApplication.shared
        let fixture = CommandLine.arguments.contains("--fixture")
        application.setActivationPolicy(fixture ? .accessory : .prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 96),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Typeee test field"
        let view = NSTextView(frame: window.contentView!.bounds)
        view.isRichText = false
        view.string = original
        window.contentView = view
        window.makeFirstResponder(view)
        view.setSelectedRange((original as NSString).range(of: "teh"))
        if fixture {
            window.center()
            window.makeKeyAndOrderFront(nil)
            Task {
                try? await Task.sleep(for: .seconds(10))
                application.terminate(nil)
            }
            application.run()
            return
        }
        do {
            try await exercise(LocalTextView(view: view))
            print("PASS  NSTextView selection, replacement, caret, whole field, undo and redacted diagnostics per edit")
            guard AXIsProcessTrusted() else {
                print("SKIP  Cross-process AXSelectedText status requires permission. No prompt requested.")
                return
            }
            try await exerciseFixture(at: URL(fileURLWithPath: CommandLine.arguments[1]))
            print("PASS  Cross-process read, AXSelectedText write status, verification and undo")
        } catch {
            print("FAIL  \(error.localizedDescription)")
            exit(1)
        }
    }

    static func exercise(_ access: any AccessibilityAccess) async throws {
        let editor = AccessibilityEditor(access: access)
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "replacement-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        editor.debugLog = ReplacementLog(directory: scratch)
        let start = ContinuousClock.now
        let selected = try editor.capture()
        guard start.duration(to: .now) < .milliseconds(500), selected.isSelection,
              selected.text == "teh" else { throw EditorError.unreadable }
        let undo = try await editor.replace(selected, with: "the first")
        let report = try String(contentsOf: editor.debugLog.file, encoding: .utf8)
        guard !editor.debugLog.fileError,
              report.contains(WriteTrace.Step.selection.rawValue),
              report.contains(WriteTrace.Step.matched.rawValue),
              report.contains(WriteTrace.Step.verified.rawValue) else { throw EditorError.unexpectedResult }
        let result = try access.read()
        guard result.value == corrected, result.selection == NSRange(location: "👋 Fix the first".utf16.count, length: 0)
        else { throw EditorError.unexpectedResult }
        _ = try await editor.replace(undo, with: selected.text)
        let whole = try editor.capture()
        guard !whole.isSelection, whole.text == original else { throw EditorError.unexpectedResult }
        let restore = try await editor.replace(whole, with: corrected)
        _ = try await editor.replace(restore, with: original)
        let history = try String(contentsOf: editor.debugLog.file, encoding: .utf8)
        let lines = history.components(separatedBy: "\n")
        let forbidden = [selected.text, "the first", "👋", "Preserve this line", "typo."]
        guard try access.read().value == original, !editor.debugLog.fileError, history.hasPrefix(report),
              !forbidden.contains(where: { history.contains($0) }),
              history.contains(WriteTrace.Step.wholeField.rawValue),
              lines.filter({ $0.contains(WriteTrace.Step.write.rawValue) }).count == 4,
              lines.filter({ $0.contains(WriteTrace.Step.verified.rawValue) }).count == 4 else {
            throw EditorError.unexpectedResult
        }
        // AppKit's in-process setter returns Void. Only the external AX adapter
        // can supply a real AXError status, so never synthesize one here.
        let writes = lines.filter { $0.contains(WriteTrace.Step.axWrite.rawValue) }
        let success = WriteTrace.Step.axWrite.rawValue + " — success (\(AXError.success.rawValue))"
        guard writes.count == (access is SystemAccessibilityAccess ? 4 : 0),
              writes.allSatisfy({ $0.contains(success) }) else {
            throw EditorError.unexpectedResult
        }
    }

    static func exerciseFixture(at url: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.addsToRecentItems = false
        config.arguments = ["--fixture"]
        let host = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        guard host.bundleIdentifier == "io.wozi.typeee.ax-fixture",
              host.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath(),
              host.processIdentifier != ProcessInfo.processInfo.processIdentifier else { throw EditorError.cancelled }
        defer { host.terminate() }
        let deadline = ContinuousClock.now + .seconds(3)
        while NSWorkspace.shared.frontmostApplication != host {
            guard !host.isTerminated, ContinuousClock.now < deadline else { throw EditorError.cancelled }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await exercise(SystemAccessibilityAccess(only: host))
    }
}
