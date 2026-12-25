import AppKit
import Testing
@testable import Typeee

@MainActor
private final class FocusFixture: AccessibilityAccess {
    var pid: pid_t = 111
    var error: EditorError?
    var calls = 0
    var onRead: (() -> Void)?
    let field = AXUIElementCreateApplication(getpid())

    func read() throws -> AccessibilityField {
        calls += 1
        onRead?()
        if let error { throw error }
        return AccessibilityField(pid: pid, bundleIdentifier: "com.apple.TextEdit", element: field,
                                  frame: nil, value: "Example text", selection: NSRange(location: 8, length: 4))
    }

    func select(_ range: NSRange, in field: AccessibilityField) throws {
        Issue.record("Capture must not move a selection")
    }

    func replaceSelection(with text: String, in field: AccessibilityField) throws -> PasteboardLease? {
        Issue.record("Capture must not change any text")
        throw EditorError.rejected
    }
}

@MainActor
struct FocusRecoveryTests {
    @Test func batchReadsPreserveRequiredAttributeFailuresAndRangeTypes() throws {
        let role = AttributeReadback.decode([kAXTextAreaRole as NSString])
        #expect(role.0 == .success)
        #expect(role.1 as? String == kAXTextAreaRole)
        #expect(AttributeReadback.decode(nil).0 == .failure)
        #expect(AttributeReadback.decode([NSNull()]).0 == .failure)
        var status = AXError.failure
        let error = try #require(AXValueCreate(.axError, &status))
        #expect(AttributeReadback.decode([error]).0 == .failure)
        var selection = CFRange(location: 0, length: 40)
        let range = try #require(AXValueCreate(.cfRange, &selection))
        let recovered = AttributeReadback.decode([range])
        #expect(recovered.0 == .success)
        #expect(recovered.1 === range)
    }

    @Test func onlyTheFocusedAppleNotesDocumentCanLackItsAdvertisedDescription() {
        func matches(_ bundle: String = "com.apple.Notes", level: Int = 0,
                     role: String = kAXTextAreaRole, identifier: String? = "Note[id=123]") -> Bool {
            AttributeReadback.isNotesBody(host: EditorHost(bundle), level: level, role: role, identifier: identifier)
        }
        #expect(matches())
        #expect(!matches("com.apple.Notes.fake"))
        #expect(!matches("com.apple.TextEdit"))
        #expect(!matches(level: 1))
        #expect(!matches(role: kAXTextFieldRole))
        #expect(!matches(identifier: nil))
        #expect(!matches(identifier: "Folder[id=123]"))
        #expect(!AttributeReadback.optionalKeys.contains(kAXDescriptionAttribute))
    }

    @Test func optionalAttributesNeedExplicitEvidenceOfAbsence() {
        let listed = [kAXRoleAttribute, kAXSubroleAttribute]
        #expect(!AttributeReadback.unlistedOptional(kAXRoleAttribute, supported: []))
        #expect(!AttributeReadback.unlistedOptional(kAXSubroleAttribute, supported: []))
        #expect(!AttributeReadback.unlistedOptional(kAXSubroleAttribute, supported: listed))
        #expect(AttributeReadback.unlistedOptional(kAXSubroleAttribute, supported: [kAXRoleAttribute]))
        #expect(AttributeReadback.unlistedOptional(kAXSelectedTextRangesAttribute, supported: listed))
        for key in [kAXIsEditableAttribute, kAXEnabledAttribute, kAXPlaceholderValueAttribute,
                    kAXDOMIdentifierAttribute, "AXEditableAncestor"] {
            #expect(AttributeReadback.unlistedOptional(key, supported: listed))
            #expect(!AttributeReadback.unlistedOptional(key, supported: listed + [key]))
        }
        #expect(!AttributeReadback.unlistedOptional(kAXSelectedTextRangeAttribute, supported: listed))
        #expect(!AttributeReadback.unlistedOptional(kAXValueAttribute, supported: listed))
        #expect(throws: EditorError.secure) {
            try AccessibilityPolicy.checkRole(kAXTextAreaRole, subrole: kAXSecureTextFieldSubrole)
        }
    }

    @Test func missingAppKitPIDRequiresAnIdenticalFocusedApplication() async throws {
        let access = FocusFixture()
        let resolver = {
            ForegroundApplication.resolve(reported: -1, focused: { 111 }, matches: { $0 == 111 })
        }
        let recovered = try #require(resolver())
        let snapshot = try await AccessibilityEditor(access: access).capture(
            in: recovered, until: .now + .seconds(2), frontmost: resolver)
        #expect(recovered == 111)
        #expect(snapshot.text == "text")
        #expect(access.calls == 1)
        #expect(ForegroundApplication.resolve(reported: -1, focused: { 222 }, matches: { $0 == 111 }) == nil)
        #expect(ForegroundApplication.resolve(reported: -1, focused: { nil }, matches: { _ in true }) == nil)
        #expect(ForegroundApplication.resolve(reported: -1, focused: { -1 }, matches: { _ in true }) == nil)
        #expect(ForegroundApplication.resolve(reported: 0, focused: { 0 }, matches: { _ in true }) == nil)
    }

    @Test func validAppKitPIDDoesNotConsultAnotherApplication() {
        let pid = ForegroundApplication.resolve(reported: 111, focused: {
            Issue.record("Unnecessary system-wide lookup")
            return 222
        }, matches: { _ in false })
        #expect(pid == 111)
    }

    @Test func recoversTheOriginalAppAfterAnEmptyFocusResponse() async throws {
        let access = FocusFixture()
        access.onRead = { [weak access] in
            access?.error = access?.calls == 1 ? .unfocused : nil
        }
        let editor = AccessibilityEditor(access: access)
        let target = try await editor.capture(in: 111, until: .now + .seconds(2), frontmost: { 111 })
        #expect(target.text == "text")
        #expect(access.calls == 2)
    }

    @Test func doesNotFollowFocusToAnotherApplication() async throws {
        let access = FocusFixture()
        access.error = .unfocused
        var front: pid_t = 111
        access.onRead = { front = 222 }
        let editor = AccessibilityEditor(access: access)
        do {
            _ = try await editor.capture(in: 111, until: .now + .seconds(2), frontmost: { front })
            Issue.record("Followed a switch to another application")
        } catch EditorError.cancelled {}
        #expect(access.calls == 1)
    }

    @Test func verifiesReturnedOwner() async throws {
        let access = FocusFixture()
        access.pid = 222
        do {
            _ = try await AccessibilityEditor(access: access).capture(in: 111, until: .now + .seconds(2), frontmost: { 111 })
            Issue.record("Accepted a different process")
        } catch EditorError.cancelled {}
        #expect(access.calls == 1)
    }

    @Test func noRetriesInProtectedOrUnsupportedFields() async {
        for blocked in [EditorError.secure, .terminal, .unsupported, .cancelled] {
            let access = FocusFixture()
            access.error = blocked
            do {
                _ = try await AccessibilityEditor(access: access).capture(in: 111, until: .now + .seconds(2), frontmost: { 111 })
                Issue.record("Accepted a protected target")
            } catch { #expect(error as? EditorError == blocked) }
            #expect(access.calls == 1)
        }
    }

    @Test func waitsForAnAppThatHidesItsText() async throws {
        // Without its text tree, Electron can report no focus or a plain view.
        for hidden in [EditorError.unfocused, .unsupported, .unreadable, .rejected] {
            let access = FocusFixture()
            access.error = hidden
            var requests = 0
            var readsBeforeRequest = 0
            access.onRead = { [weak access] in
                guard let access, requests > 0, access.calls >= readsBeforeRequest + 4 else { return }
                access.error = nil
            }
            let target = try await AccessibilityEditor(access: access).capture(
                in: 111, until: .now + .milliseconds(500), frontmost: { 111 }, requestText: {
                    requests += 1
                    readsBeforeRequest = access.calls
                    return .now + .seconds(5)
                })
            #expect(target.text == "text")
            #expect(requests == 1)
        }
    }

    @Test func stopsWaitingWhenTheTextNeverAppears() async {
        let access = FocusFixture()
        access.error = .unsupported
        let start = ContinuousClock.now
        await #expect(throws: EditorError.unsupported) {
            _ = try await AccessibilityEditor(access: access).capture(
                in: 111, until: .now + .milliseconds(500), frontmost: { 111 },
                requestText: { .now + .milliseconds(250) })
        }
        #expect(access.calls >= 2)
        #expect(start.duration(to: .now) >= .milliseconds(250))
    }

    @Test func neverAsksForProtectedTextOrAfterAnAppSwitch() async {
        for blocked in [EditorError.secure, .terminal, .cancelled, .empty, .tooLong(5_000), .appNotAllowed] {
            let access = FocusFixture()
            access.error = blocked
            await #expect(throws: blocked) {
                _ = try await AccessibilityEditor(access: access).capture(
                    in: 111, until: .now + .seconds(2), frontmost: { 111 }, requestText: {
                        Issue.record("Asked for text that must stay private")
                        return nil
                    })
            }
            #expect(access.calls == 1)
        }
        let access = FocusFixture()
        access.error = .unsupported
        var front: pid_t = 111
        await #expect(throws: EditorError.cancelled) {
            _ = try await AccessibilityEditor(access: access).capture(
                in: 111, until: .now + .seconds(2), frontmost: { front }, requestText: {
                    front = 222
                    return .now + .seconds(5)
                })
        }
        #expect(access.calls == 1)
    }

    @Test func apiDisabledFromATrustedTypeeeMeansThisAppIsNotAllowed() {
        // macOS 27.3 refuses one app with -25211 while Typeee stays trusted for others.
        #expect(AccessibilityPolicy.failure(.apiDisabled, perAppGrants: true, trusted: { true }) == .appNotAllowed)
        // Before 27.3, or without trust at all, it means no access, which setup handles.
        #expect(AccessibilityPolicy.failure(.apiDisabled, perAppGrants: false, trusted: { true }) == .unreadable)
        #expect(AccessibilityPolicy.failure(.apiDisabled, perAppGrants: true, trusted: { false }) == .unreadable)
        #expect(AccessibilityPolicy.failure(.cannotComplete, perAppGrants: true, trusted: { true }) == .unreadable)
        // Without the per-app option, macOS has no answer for a single app.
        if #unavailable(macOS 27.3) { #expect(AppAccess.allows("com.apple.Notes") == nil) }
    }

    @Test func anAppThatHidesItsWindowsHasNotAllowedTypeee() {
        // The window server shows a window on screen, so an app that lists none is refusing Typeee.
        #expect(AccessibilityPolicy.hidesWindows(status: .success, count: 0, timedOut: false))
        #expect(AccessibilityPolicy.hidesWindows(status: .noValue, count: nil, timedOut: false))
        #expect(AccessibilityPolicy.hidesWindows(status: .attributeUnsupported, count: nil, timedOut: false))
        #expect(AccessibilityPolicy.hidesWindows(status: .apiDisabled, count: nil, timedOut: false))
        #expect(AccessibilityPolicy.hidesWindows(status: .failure, count: nil, timedOut: false))
        #expect(AccessibilityPolicy.hidesWindows(status: .cannotComplete, count: nil, timedOut: false))
        // An app that lists its windows answered, so the click missed the text.
        #expect(!AccessibilityPolicy.hidesWindows(status: .success, count: 1, timedOut: false))
        // A busy app runs out the clock, and an app without Accessibility support says so.
        #expect(!AccessibilityPolicy.hidesWindows(status: .cannotComplete, count: nil, timedOut: true))
        #expect(!AccessibilityPolicy.hidesWindows(status: .notImplemented, count: nil, timedOut: false))
        #expect(!AccessibilityPolicy.hidesWindows(status: .invalidUIElement, count: nil, timedOut: false))
    }

    @Test func appAccessHelpNamesTheAppFirst() {
        let help = FixController.appAccessHelp("Mail")
        #expect(help.hasPrefix("Typeee isn’t allowed to control Mail."))
        #expect(help.contains("System & App Protection Override"))
        #expect(FixController.appAccessHelp(nil) == EditorError.appNotAllowed.localizedDescription)
        #expect(FixController.appAccessHelp("") == EditorError.appNotAllowed.localizedDescription)
        #expect(!EditorError.appNotAllowed.mayBeHiddenText)
    }

    @Test func cancellingStopsTheWait() async {
        let access = FocusFixture()
        access.error = .unfocused
        let editor = AccessibilityEditor(access: access)
        let wait = Task {
            _ = try await editor.capture(in: 111, until: .now + .milliseconds(500), frontmost: { 111 },
                                         requestText: { .now + .seconds(30) })
        }
        try? await Task.sleep(for: .milliseconds(150))
        wait.cancel()
        await #expect(throws: CancellationError.self) { try await wait.value }
    }

    @Test func adapterNamesDoNotExposeOtherAppIdentifiers() {
        #expect(EditorHost("com.apple.TextEdit") == .textEdit)
        #expect(EditorHost("com.apple.mail") == .mail)
        #expect(EditorHost("com.apple.MobileSMS") == .messages)
        #expect(EditorHost("com.apple.iChat") == .messages)
        #expect(EditorHost("com.openai.codex") == .codex)
        #expect(EditorHost("sh.paseo.desktop") == .paseo)
        #expect(EditorHost("com.anysphere.sand") == .grokBot)
        #expect(EditorHost("com.tencent.xinWeChat") == .weChat)
        #expect(EditorHost("com.anysphere.sand.electron-helper") == .standard)
        #expect(EditorHost("com.apple.TextEdit.fake") == .standard)
        #expect(EditorHost("com.apple.mail.fake") == .standard)
        #expect(EditorHost("other.private.application") == .standard)
    }
}

