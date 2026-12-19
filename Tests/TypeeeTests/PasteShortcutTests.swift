import AppKit
import Carbon.HIToolbox
import Testing
@testable import Typeee

/// All translations and events are synthetic. Never dispatch to a process.
@MainActor
struct PasteShortcutTests {
    @Test func usesThePositionThatProducesCommandV() {
        let us = CGKeyCode(kVK_ANSI_V)
        let dvorak = CGKeyCode(kVK_ANSI_Period)
        #expect(PasteShortcut.keyCode { $0 == us ? 0x76 : nil } == us)
        #expect(PasteShortcut.keyCode { $0 == dvorak ? 0x76 : 0x6B } == dvorak)
        #expect(PasteShortcut.keyCode { $0 == us ? 0x56 : nil } == us)
    }

    @Test func refusesUnknownAmbiguousAndLookalikeKeys() {
        #expect(PasteShortcut.keyCode { _ in nil } == nil)
        #expect(PasteShortcut.keyCode { _ in 0xFF56 } == nil)
        #expect(PasteShortcut.keyCode { _ in 0x76 } == nil)
    }

    @Test func returnAndControlKeysAreNeverConsidered() {
        for raw in [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Delete, kVK_Space, kVK_Escape, kVK_Command] {
            let key = CGKeyCode(raw)
            #expect(PasteShortcut.keyCode { $0 == key ? 0x76 : nil } == nil)
            #expect(PasteShortcut.events(for: key) == nil)
        }
    }

    @Test func bothEventsUseOnlyCommandAndOurMarker() throws {
        let key = CGKeyCode(kVK_ANSI_Period)
        let pair = try #require(PasteShortcut.events(for: key))
        let unmarked = try #require(CGEventSource(stateID: .privateState))
        #expect(pair.down.type == .keyDown)
        #expect(pair.up.type == .keyUp)
        for event in [pair.down, pair.up] {
            #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(key))
            #expect(event.flags == .maskCommand)
            #expect(PasteShortcut.isOwnEvent(event))
            // The user data is captured at creation. A new source models
            // an unrelated event with the same key and modifier.
            let foreign = try #require(CGEvent(keyboardEventSource: unmarked, virtualKey: key,
                                               keyDown: event.type == .keyDown))
            foreign.flags = .maskCommand
            #expect(!PasteShortcut.isOwnEvent(foreign))
        }
    }
}
