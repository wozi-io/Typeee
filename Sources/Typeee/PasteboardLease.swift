import AppKit
import ApplicationServices

/// Owns the temporary paste until the caller confirms it or declares it failed.
/// Ownership is lost as soon as another writer replaces the pasteboard.
@MainActor
final class PasteboardLease {
    enum Failure: Error, Equatable {
        case busy, denied, unreadable, promised, tooLarge, changed, writeFailed, restoreFailed
    }

    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let byteLimit = 50_000_000
    /// When another app copies rich text and plain text, macOS also lists this encoding of the
    /// plain text, but it reads as nil. The saved plain text still has it after the restore.
    private static let derivedText = NSPasteboard.PasteboardType("public.utf16-external-plain-text")
    private final class Reservation { weak var lease: PasteboardLease? }
    private static var outstanding: [NSPasteboard.Name: Reservation] = [:]

    private let board: NSPasteboard
    private let generation: Int
    private var saved: [NSPasteboardItem]
    private var restored: Bool?

    private init(board: NSPasteboard, generation: Int, saved: [NSPasteboardItem]) {
        self.board = board
        self.generation = generation
        self.saved = saved
    }

    static func prepare(_ text: String, board: NSPasteboard = .general) throws -> PasteboardLease {
        // Reserve before any reads, which can reenter the main run loop.
        guard outstanding[board.name] == nil else { throw Failure.busy }
        let reservation = Reservation()
        outstanding[board.name] = reservation
        defer {
            if reservation.lease == nil && outstanding[board.name] === reservation {
                outstanding[board.name] = nil
            }
        }
        guard board.accessBehavior != .alwaysDeny else { throw Failure.denied }
        let temporary = NSPasteboardItem()
        guard !text.isEmpty,
              temporary.setString(text, forType: .string),
              temporary.setData(Data(), forType: transient),
              temporary.setData(Data(), forType: concealed) else { throw Failure.writeFailed }

        let initial = board.changeCount
        let saved = try snapshot(board)
        guard board.accessBehavior != .alwaysDeny else { throw Failure.denied }
        guard board.changeCount == initial else { throw Failure.changed }
        let generation = board.prepareForNewContents(with: [.currentHostOnly])
        guard generation != initial else { throw Failure.writeFailed }
        let lease = PasteboardLease(board: board, generation: generation, saved: saved)
        reservation.lease = lease
        guard lease.isCurrent else { throw Failure.changed }
        guard board.writeObjects([temporary]) else {
            guard lease.isCurrent else { throw Failure.changed }
            guard lease.restore() else { throw Failure.restoreFailed }
            throw Failure.writeFailed
        }
        guard lease.isCurrent else { throw Failure.changed }
        return lease
    }

    var isCurrent: Bool { restored == nil && board.changeCount == generation }

    static func restoreOutstanding(only names: Set<NSPasteboard.Name>? = nil) {
        let leases = outstanding.values.compactMap(\.lease)
        for lease in leases where names?.contains(lease.board.name) ?? true {
            lease.restore()
        }
    }

    @discardableResult
    func restore() -> Bool {
        if let restored { return restored }
        defer {
            saved.removeAll()
            Self.outstanding[board.name] = nil
        }
        let current = isCurrent
        restored = false
        guard current else { return false }
        let cleared = board.prepareForNewContents(with: [.currentHostOnly])
        guard cleared != generation, board.changeCount == cleared else { return false }
        let success = saved.isEmpty || board.writeObjects(saved)
        restored = success
        return success
    }

    isolated deinit { restore() }

    private static func snapshot(_ board: NSPasteboard) throws -> [NSPasteboardItem] {
        let start = ContinuousClock.now
        guard let items = board.pasteboardItems else { throw readFailure(board) }
        if items.isEmpty, board.name == .general, board.accessBehavior == .ask { throw Failure.denied }
        // Check the public Pasteboard Manager metadata before requesting bytes.
        // NSPasteboardItem alone does not expose all promised flavors.
        let name = board.name == .general ? kPasteboardClipboard : board.name.rawValue
        var reference: Pasteboard?
        guard PasteboardCreate(name as CFString, &reference) == noErr, let reference else { throw readFailure(board) }
        var count = 0
        guard PasteboardGetItemCount(reference, &count) == noErr, count == items.count else {
            throw readFailure(board)
        }
        for (index, item) in items.enumerated() {
            var identifier: PasteboardItemID?
            guard !item.types.isEmpty,
                  PasteboardGetItemIdentifier(reference, index + 1, &identifier) == noErr,
                  let identifier else { throw Failure.unreadable }
            for type in item.types {
                guard !type.rawValue.localizedCaseInsensitiveContains("promise"),
                      !item.writingOptions(forType: type, pasteboard: board).contains(.promised) else {
                    throw Failure.promised
                }
                var flags = PasteboardFlavorFlags()
                guard PasteboardGetItemFlavorFlags(reference, identifier, type.rawValue as CFString, &flags) == noErr
                else { throw Failure.unreadable }
                guard !flags.contains(.promised), !flags.contains(.notSaved) else { throw Failure.promised }
            }
        }

        // Materialize every representation before clearing anything. Items read
        // from an NSPasteboard are bound to it and cannot be written back directly.
        var remaining = byteLimit
        return try items.map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard start.duration(to: .now) < .milliseconds(500) else { throw Failure.promised }
                let data = item.data(forType: type)
                guard start.duration(to: .now) < .milliseconds(500) else { throw Failure.promised }
                if data == nil, type == derivedText, item.types.contains(.string) { continue }
                guard let data else { throw readFailure(board) }
                guard data.count < remaining else { throw Failure.tooLarge }
                remaining -= data.count
                guard copy.setData(data, forType: type) else { throw Failure.unreadable }
            }
            return copy
        }
    }

    private static func readFailure(_ board: NSPasteboard) -> Failure {
        switch board.accessBehavior {
        case .alwaysDeny, .ask: .denied
        default: .unreadable
        }
    }
}
