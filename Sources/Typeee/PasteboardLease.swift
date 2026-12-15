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
        var listed = 0
        // Name the check that stopped and the type involved, so the debug log can tell
        // one odd format apart from a pasteboard Typeee can't read at all.
        func stop(_ failure: Failure, at stage: WriteTrace.ClipboardStage,
                  type: NSPasteboard.PasteboardType? = nil, extra: [WriteTrace.Metric] = []) -> Failure {
            let access: WriteTrace.ClipboardAccess = switch board.accessBehavior {
            case .ask: .ask
            case .alwaysAllow: .allow
            case .alwaysDeny: .deny
            default: .standard
            }
            var metrics: [WriteTrace.Metric] = [.clipboardStage(stage), .clipboardItems(listed), .clipboardAccess(access)]
            if let type { metrics.append(.pasteboardType(type.rawValue)) }
            WriteTrace.detail(.clipboardStopped, metrics: metrics + extra)
            return failure
        }
        guard let items = board.pasteboardItems else { throw stop(readFailure(board), at: .items) }
        listed = items.count
        if items.isEmpty, board.name == .general, board.accessBehavior == .ask { throw stop(.denied, at: .permission) }
        // Check the public Pasteboard Manager metadata before requesting bytes.
        // NSPasteboardItem alone does not expose all promised flavors.
        let name = board.name == .general ? kPasteboardClipboard : board.name.rawValue
        var reference: Pasteboard?
        guard PasteboardCreate(name as CFString, &reference) == noErr, let reference else {
            throw stop(readFailure(board), at: .manager)
        }
        var count = 0
        let counted = PasteboardGetItemCount(reference, &count)
        guard counted == noErr, count == items.count else {
            // Tell an error apart from a clipboard that changed between the two reads.
            throw stop(readFailure(board), at: .count, extra: [.managerItems(count), .osStatus(counted)])
        }
        for (index, item) in items.enumerated() {
            var identifier: PasteboardItemID?
            guard !item.types.isEmpty,
                  PasteboardGetItemIdentifier(reference, index + 1, &identifier) == noErr,
                  let identifier else { throw stop(.unreadable, at: .identifier) }
            for type in item.types {
                guard !type.rawValue.localizedCaseInsensitiveContains("promise"),
                      !item.writingOptions(forType: type, pasteboard: board).contains(.promised) else {
                    throw stop(.promised, at: .promise, type: type)
                }
                var flags = PasteboardFlavorFlags()
                guard PasteboardGetItemFlavorFlags(reference, identifier, type.rawValue as CFString, &flags) == noErr
                else { throw stop(.unreadable, at: .flavor, type: type) }
                guard !flags.contains(.promised), !flags.contains(.notSaved) else {
                    throw stop(.promised, at: .promise, type: type)
                }
            }
        }

        // Materialize every representation before clearing anything. Items read
        // from an NSPasteboard are bound to it and cannot be written back directly.
        var remaining = byteLimit
        return try items.map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard start.duration(to: .now) < .milliseconds(500) else { throw stop(.promised, at: .timeout, type: type) }
                let data = item.data(forType: type)
                guard start.duration(to: .now) < .milliseconds(500) else { throw stop(.promised, at: .timeout, type: type) }
                if data == nil, type == derivedText, item.types.contains(.string) { continue }
                guard let data else { throw stop(readFailure(board), at: .data, type: type) }
                guard data.count < remaining else { throw stop(.tooLarge, at: .size, type: type) }
                remaining -= data.count
                guard copy.setData(data, forType: type) else { throw stop(.unreadable, at: .copy, type: type) }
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
