import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Closed categories keep arbitrary app names and identifiers out of the log.
enum EditorHost: String {
    case textEdit = "textedit"
    case weChat = "wechat"
    case grokBot = "grokbot"
    case messages, codex, paseo, standard

    // Some editors advertise direct text writes but silently ignore them.
    // Every other app can still paste when the focused field needs it.
    var prefersPaste: Bool { self != .standard }

    init(_ identifier: String) {
        switch identifier.lowercased() {
        case "com.apple.textedit": self = .textEdit
        case "com.apple.mobilesms", "com.apple.ichat": self = .messages
        case "com.openai.codex": self = .codex
        case "sh.paseo.desktop": self = .paseo
        // Grok Bot acknowledges AXSelectedText writes without updating the composer.
        case "com.anysphere.sand": self = .grokBot
        // WeChat permits setting the selection range but rejects AXSelectedText writes.
        case "com.tencent.xinwechat": self = .weChat
        default: self = .standard
        }
    }
}

/// Prefer an enabled Edit > Paste command in hosts that reject or ignore
/// AXSelectedText. Never retry an edit once a command has been dispatched.
@MainActor
struct PasteAction {
    private let item: AXUIElement
    private let pid: pid_t

    static func matches(title: String?, key: String?, modifiers: Int?, enabled: Bool) -> Bool {
        title == "Paste" && key?.uppercased() == "V" && modifiers == 0 && enabled
    }

    static func find(in pid: pid_t) throws -> PasteAction? {
        let app = AXUIElementCreateApplication(pid)
        guard let raw = attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let bar = raw as! AXUIElement
        guard let edit = children(bar).first(where: {
            attribute($0, kAXTitleAttribute) as? String == "Edit"
        }) else { return nil }
        let items = children(edit).flatMap(children)
        guard !items.isEmpty else { return nil }
        let named = items.filter { attribute($0, kAXTitleAttribute) as? String == "Paste" }
        // A visible Edit menu with a missing, ambiguous or remapped Paste
        // command is unsafe for the keyboard shortcut as well.
        guard named.count == 1, let item = named.first,
              attribute(item, kAXRoleAttribute) as? String == kAXMenuItemRole,
              matches(title: "Paste", key: attribute(item, kAXMenuItemCmdCharAttribute) as? String,
                      modifiers: (attribute(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue,
                      enabled: true) else {
            WriteTrace.note(.noPaste)
            throw EditorError.rejected
        }
        // An empty clipboard can leave the menu disabled until the pasteboard
        // is populated. The verified shortcut is still available in this case.
        guard attribute(item, kAXEnabledAttribute) as? Bool == true else { return nil }
        var actions: CFArray?
        guard AXUIElementCopyActionNames(item, &actions) == .success,
              (actions as? [String])?.contains(kAXPressAction) == true else { return nil }
        return PasteAction(item: item, pid: pid)
    }

    static func inputIsClear(pid: pid_t) -> Bool {
        let held: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        return ForegroundApplication.currentPID == pid
            && !IsSecureEventInputEnabled()
            && CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty
            && NSEvent.pressedMouseButtons == 0
    }

    func perform(using lease: PasteboardLease) throws {
        var owner: pid_t = 0
        guard AXUIElementGetPid(item, &owner) == .success, owner == pid, Self.isPaste(item),
              Self.inputIsClear(pid: pid), !Task.isCancelled, lease.isCurrent else { throw EditorError.cancelled }
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        WriteTrace.note(.paste, status: result)
        // AppKit can schedule a menu invocation even when the accessibility
        // action reports failure. Keep the lease until the editor confirms the
        // text or the paste deadline expires. Never dispatch a second command.
    }

    private static func isPaste(_ item: AXUIElement) -> Bool {
        guard attribute(item, kAXRoleAttribute) as? String == kAXMenuItemRole else { return false }
        return matches(title: attribute(item, kAXTitleAttribute) as? String,
                       key: attribute(item, kAXMenuItemCmdCharAttribute) as? String,
                       modifiers: (attribute(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue,
                       enabled: (attribute(item, kAXEnabledAttribute) as? Bool) == true)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 0.10)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
}

