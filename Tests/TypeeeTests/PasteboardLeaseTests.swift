import AppKit
import Testing
@testable import Typeee

@MainActor
struct PasteboardLeaseTests {
    private let custom = NSPasteboard.PasteboardType("dev.typeee.lease-fixture")

    private func withBoard(_ test: (NSPasteboard) throws -> Void) throws {
        let board = NSPasteboard.withUniqueName()
        try #require(board.name != .general)
        defer { board.releaseGlobally() }
        board.clearContents()
        try test(board)
    }

    @Test func restoresEveryItemAndFormatExactly() throws {
        try withBoard { board in
            let first = NSPasteboardItem()
            let second = NSPasteboardItem()
            let original = "  café 👩🏽‍💻\n"
            let rtf = Data(#"{\rtf1\ansi Sample}"#.utf8)
            let binary = Data([0, 255, 128, 0])
            try #require(first.setString(original, forType: .string))
            try #require(first.setData(rtf, forType: .rtf))
            try #require(second.setData(binary, forType: custom))
            try #require(board.writeObjects([first, second]))
            let before = try #require(board.pasteboardItems)
            let types = before.map(\.types)
            let bytes = before.map { item in item.types.map { item.data(forType: $0) } }

            let lease = try PasteboardLease.prepare("temporary 🦊", board: board)
            #expect(lease.isCurrent)
            let items = try #require(board.pasteboardItems)
            try #require(items.count == 1)
            #expect(items[0].string(forType: .string) == "temporary 🦊")
            #expect(items[0].types.contains(.init("org.nspasteboard.TransientType")))
            #expect(items[0].types.contains(.init("org.nspasteboard.ConcealedType")))
            #expect(lease.restore())
            #expect(!lease.isCurrent)
            let after = try #require(board.pasteboardItems)
            #expect(after.map(\.types) == types)
            let restored = after.map { item in item.types.map { item.data(forType: $0) } }
            #expect(restored == bytes)
            let count = board.changeCount
            #expect(lease.restore())
            #expect(board.changeCount == count)
        }
    }

    @Test func preservesAnEmptyBoardAndRestoresOnScopeExit() throws {
        try withBoard { board in
            do {
                let lease = try PasteboardLease.prepare("temporary", board: board)
                #expect(lease.isCurrent)
            }
            #expect(board.pasteboardItems?.isEmpty == true)
        }
    }

    @Test func newerCopyWinsEvenWhenItHasTheSameText() throws {
        try withBoard { board in
            try #require(board.setString("original", forType: .string))
            let lease = try PasteboardLease.prepare("new", board: board)
            board.clearContents()
            try #require(board.setString("new", forType: .string))
            let generation = board.changeCount
            #expect(!lease.isCurrent)
            #expect(!lease.restore())
            #expect(!lease.restore())
            #expect(board.changeCount == generation)
            #expect(board.string(forType: .string) == "new")
            let next = try PasteboardLease.prepare("another", board: board)
            #expect(next.restore())
            #expect(board.string(forType: .string) == "new")
        }
    }

    @Test func preventsOverlapAndRestoresOwnedBoardsAtQuit() throws {
        try withBoard { first in
            try withBoard { second in
                try #require(first.setString("first", forType: .string))
                try #require(second.setString("second", forType: .string))
                let owned = try PasteboardLease.prepare("temporary", board: first)
                let other = try PasteboardLease.prepare("temporary", board: second)
                #expect(throws: PasteboardLease.Failure.busy) {
                    try PasteboardLease.prepare("overlap", board: NSPasteboard(name: first.name))
                }
                #expect(owned.isCurrent)
                second.clearContents()
                try #require(second.setString("newer", forType: .string))
                // Parallel tests may have their own temporary boards in flight.
                PasteboardLease.restoreOutstanding(only: [first.name, second.name])
                #expect(!owned.isCurrent)
                #expect(!other.isCurrent)
                #expect(first.string(forType: .string) == "first")
                #expect(second.string(forType: .string) == "newer")
                let next = try PasteboardLease.prepare("another", board: first)
                #expect(next.restore())
            }
        }
    }

    @Test func preparationFailureReleasesReservation() throws {
        try withBoard { board in
            try #require(board.setString("original", forType: .string))
            let generation = board.changeCount
            #expect(throws: PasteboardLease.Failure.writeFailed) {
                try PasteboardLease.prepare("", board: board)
            }
            #expect(board.changeCount == generation)
            let next = try PasteboardLease.prepare("new attempt", board: board)
            #expect(next.restore())
        }
    }

    @Test func refusesPromisedFilesBeforeRequestingData() throws {
        try withBoard { board in
            let type = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")
            let provider = MissingData()
            let item = NSPasteboardItem()
            try #require(item.setDataProvider(provider, forTypes: [type]))
            try #require(board.writeObjects([item]))
            let generation = board.changeCount
            #expect(throws: PasteboardLease.Failure.promised) {
                try PasteboardLease.prepare("temporary", board: board)
            }
            #expect(board.changeCount == generation)
            #expect(!provider.wasRequested)
        }
    }

    @Test func refusesPartialSnapshotIfOneRepresentationIsUnavailable() throws {
        try withBoard { board in
            let item = NSPasteboardItem()
            let provider = MissingData()
            try #require(item.setString("readable", forType: .string))
            try #require(item.setDataProvider(provider, forTypes: [custom]))
            try #require(board.writeObjects([item]))
            let generation = board.changeCount
            #expect(throws: PasteboardLease.Failure.self) {
                try PasteboardLease.prepare("temporary", board: board)
            }
            #expect(board.changeCount == generation)
            #expect(board.string(forType: .string) == "readable")
        }
    }

    /// Rich text copied in another app lists a plain-text encoding that reads as nil here.
    /// Every fix failed with pasteboard=unreadable while such a copy was on the clipboard.
    @Test func savesRichTextCopiedInAnotherApp() throws {
        try withBoard { board in
            let rtf = Data(#"{\rtf1\ansi Sample}"#.utf8)
            let script = Process()
            script.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            script.arguments = ["-l", "JavaScript", "-e", #"""
                ObjC.import('AppKit');
                var board = $.NSPasteboard.pasteboardWithName('\#(board.name.rawValue)');
                board.clearContents;
                var item = $.NSPasteboardItem.alloc.init;
                item.setDataForType($('{\\rtf1\\ansi Sample}').dataUsingEncoding($.NSUTF8StringEncoding), 'public.rtf');
                item.setStringForType('Sample', 'public.utf8-plain-text');
                board.writeObjects($([item]));
                """#]
            script.standardOutput = FileHandle.nullDevice
            try script.run()
            script.waitUntilExit()
            try #require(script.terminationStatus == 0)
            try #require(board.pasteboardItems?.first?.data(forType: .rtf) == rtf)

            for fix in ["first fix", "second fix"] {
                let lease = try PasteboardLease.prepare(fix, board: board)
                #expect(board.string(forType: .string) == fix)
                #expect(lease.restore())
                let restored = try #require(board.pasteboardItems?.first)
                #expect(restored.data(forType: .rtf) == rtf)
                #expect(restored.string(forType: .string) == "Sample")
            }
        }
    }

    @Test func rejectsFiftyMegabytesAcrossItemsWithoutClearing() throws {
        try withBoard { board in
            let payload = Data(repeating: 0x41, count: 25_000_000)
            let items = [NSPasteboardItem(), NSPasteboardItem()]
            for item in items { try #require(item.setData(payload, forType: custom)) }
            try #require(board.writeObjects(items))
            let generation = board.changeCount
            #expect(throws: PasteboardLease.Failure.tooLarge) {
                try PasteboardLease.prepare("temporary", board: board)
            }
            #expect(board.changeCount == generation)
            #expect(board.pasteboardItems?.count == 2)
        }
    }
}

private final class MissingData: NSObject, NSPasteboardItemDataProvider {
    var wasRequested = false
    func pasteboard(_ sender: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        wasRequested = true
    }
}
