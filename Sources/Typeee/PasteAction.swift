import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Closed categories keep arbitrary app names and identifiers out of the log.
enum EditorHost: String {
    case textEdit = "textedit"
    case mail = "mail"
    case weChat = "wechat"
    case grokBot = "grokbot"
    case messages, notes, codex, paseo, standard

    init(_ identifier: String) {
        switch identifier.lowercased() {
        case "com.apple.textedit": self = .textEdit
        case "com.apple.mail": self = .mail
        case "com.apple.notes": self = .notes
        case "com.apple.mobilesms", "com.apple.ichat": self = .messages
        case "com.openai.codex": self = .codex
        case "sh.paseo.desktop": self = .paseo
        case "com.anysphere.sand": self = .grokBot
        case "com.tencent.xinwechat": self = .weChat
        default: self = .standard
        }
    }
}

/// Prefer an enabled Paste command in every editor, found by its shortcut so it works in any
/// language. Never retry an edit once a command has been dispatched.
@MainActor
struct PasteAction {
    private let item: AXUIElement
    private let pid: pid_t

    /// What the AX menu reports for one item. `modifiers` 0 means Command alone.
    struct MenuEntry: Equatable {
        var title: String?
        var key: String?
        var modifiers: Int?
        var enabled = true
    }

    enum Choice: Equatable {
        /// Press this item: `menu` counts top-level menus after the Apple menu.
        case item(menu: Int, index: Int)
        /// No usable command. The verified Command-V shortcut is still safe.
        case shortcut
        /// Command-V is missing, ambiguous or remapped, so the shortcut is unsafe too.
        case unsafe
    }

    static func isCommandV(key: String?, modifiers: Int?) -> Bool {
        key?.uppercased() == "V" && modifiers == 0
    }

    /// A menu with Command-C and Command-X, the way an Edit menu has in every language.
    static func editsText(_ menu: [MenuEntry]) -> Bool {
        let keys = menu.compactMap { $0.modifiers == 0 ? $0.key?.uppercased() : nil }
        return keys.contains("C") && keys.contains("X")
    }

    /// Picks the item a physical Command-V presses, by shortcut alone, since titles are translated.
    /// Paste and Match Style, Paste Style and Paste Special differ only by modifiers.
    /// An English "Paste" with another shortcut means the user remapped it. When a menu edits
    /// text, only its Command-V counts, so another menu's Command-V is never pressed instead.
    static func choose(_ menus: [[MenuEntry]]) -> Choice {
        var found: [(menu: Int, index: Int)] = []
        for (menu, entries) in menus.enumerated() {
            for (index, entry) in entries.enumerated() {
                let commandV = isCommandV(key: entry.key, modifiers: entry.modifiers)
                if entry.title == "Paste", !commandV { return .unsafe }
                if commandV { found.append((menu, index)) }
            }
        }
        let hasEditMenu = menus.contains(where: editsText)
        if hasEditMenu { found = found.filter { editsText(menus[$0.menu]) } }
        guard found.count <= 1 else { return .unsafe }
        guard let match = found.first else {
            // An Edit menu without Command-V can't say what the shortcut would do.
            return hasEditMenu ? .unsafe : .shortcut
        }
        // An empty clipboard can leave the menu disabled until the pasteboard
        // is populated. The verified shortcut is still available in this case.
        return menus[match.menu][match.index].enabled ? .item(menu: match.menu, index: match.index) : .shortcut
    }

    static func find(in pid: pid_t) throws -> PasteAction? {
        let app = AXUIElementCreateApplication(pid)
        guard let raw = attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let bar = raw as! AXUIElement
        // Each top menu's own items, after the Apple menu. Submenus never hold Paste. Read the
        // English Edit menu first, then the rest in order, and stop at a menu that edits text
        // and has Command-V, since no other menu's Command-V could count after it.
        let tops = Array(children(bar).dropFirst())
        let edit = tops.firstIndex { attribute($0, kAXTitleAttribute) as? String == "Edit" }
        let order = edit.map { [$0] + tops.indices.filter { $0 != edit } } ?? Array(tops.indices)
        var menus: [[AXUIElement]] = []
        var entries: [[MenuEntry]] = []
        for index in order {
            let items = children(tops[index]).flatMap(children)
            let menu = items.map(entry)
            menus.append(items)
            entries.append(menu)
            if editsText(menu), menu.contains(where: { isCommandV(key: $0.key, modifiers: $0.modifiers) }) { break }
        }
        switch choose(entries) {
        case .shortcut:
            return nil
        case .unsafe:
            WriteTrace.note(.noPaste)
            throw EditorError.rejected
        case .item(let menu, let index):
            let item = menus[menu][index]
            var actions: CFArray?
            guard AXUIElementCopyActionNames(item, &actions) == .success,
                  (actions as? [String])?.contains(kAXPressAction) == true else { return nil }
            return PasteAction(item: item, pid: pid)
        }
    }

    /// One batch read per item. A separator or submenu has no role of a menu item.
    private static func entry(_ item: AXUIElement) -> MenuEntry {
        let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXMenuItemCmdCharAttribute,
                    kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute] as CFArray
        AXUIElementSetMessagingTimeout(item, 0.10)
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(item, keys, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let slots = values as? [AnyObject], slots.count == 5,
              AttributeReadback.decode([slots[0]]).1 as? String == kAXMenuItemRole else { return MenuEntry(enabled: false) }
        return MenuEntry(title: AttributeReadback.decode([slots[1]]).1 as? String,
                         key: AttributeReadback.decode([slots[2]]).1 as? String,
                         modifiers: (AttributeReadback.decode([slots[3]]).1 as? NSNumber)?.intValue,
                         enabled: AttributeReadback.decode([slots[4]]).1 as? Bool == true)
    }

    static func inputIsClear(pid: pid_t) -> Bool {
        let held: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        return ForegroundApplication.currentPID == pid
            && !IsSecureEventInputEnabled()
            && CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty
            && (NSEvent.pressedMouseButtons == 0 || HUD.dragging)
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
        let entry = entry(item)
        return entry.enabled && isCommandV(key: entry.key, modifiers: entry.modifiers)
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

