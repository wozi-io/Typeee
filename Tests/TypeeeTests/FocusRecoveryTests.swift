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

    @Test func optionalAttributesNeedExplicitEvidenceOfAbsence() {
        let listed = [kAXRoleAttribute, kAXSubroleAttribute]
        #expect(!AttributeReadback.unlistedOptional(kAXRoleAttribute, supported: []))
        #expect(!AttributeReadback.unlistedOptional(kAXSubroleAttribute, supported: []))
        #expect(!AttributeReadback.unlistedOptional(kAXSubroleAttribute, supported: listed))
        #expect(AttributeReadback.unlistedOptional(kAXSubroleAttribute, supported: [kAXRoleAttribute]))
        #expect(AttributeReadback.unlistedOptional(kAXSelectedTextRangesAttribute, supported: listed))
        for key in [kAXIsEditableAttribute, kAXEnabledAttribute, kAXPlaceholderValueAttribute, kAXDOMIdentifierAttribute] {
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

    @Test func adapterNamesDoNotExposeOtherAppIdentifiers() {
        #expect(EditorHost("com.apple.TextEdit") == .textEdit)
        #expect(EditorHost("com.apple.MobileSMS") == .messages)
        #expect(EditorHost("com.apple.iChat") == .messages)
        #expect(EditorHost("com.openai.codex") == .codex)
        #expect(EditorHost("sh.paseo.desktop") == .paseo)
        #expect(EditorHost("com.anysphere.sand") == .grokBot)
        #expect(EditorHost("com.tencent.xinWeChat") == .weChat)
        #expect(EditorHost("com.anysphere.sand.electron-helper") == .standard)
        #expect(EditorHost("com.apple.TextEdit.fake") == .standard)
        #expect(EditorHost("other.private.application") == .standard)
    }
}

