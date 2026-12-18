#if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
import AppKit
import ApplicationServices
import Testing
@testable import Typeee

@MainActor
struct ReplacementLogTests {
    @Test func appPreferencesControlOnlyThisBuildsLog() async throws {
        let suite = "Typeee.LogTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        #if TYPEEE_DISTRIBUTION
        let bundle = "io.wozi.typeee-mac"
        let folder = "Typeee"
        #else
        let bundle = "io.wozi.typeee-mac.local"
        let folder = "Typeee-Local"
        #endif
        func launch() -> ReplacementLog {
            ReplacementLog.forApp(bundleID: bundle, preferences: preferences, logs: root)
        }
        let log = launch()
        #expect(log.file == root.appending(path: folder + "/activity.private.jsonl"))
        #if TYPEEE_DISTRIBUTION
        #expect(!log.isEnabled)
        #else
        #expect(log.isEnabled)
        log.setEnabled(false)
        #endif
        log.event(.launched)
        log.event(.permissionGranted)
        let result = await log.capture(.fix) {
            #expect(WriteTrace.current == nil)
            WriteTrace.note(.accepted)
            return "the"
        }
        #expect(result == "the")
        #expect(!FileManager.default.fileExists(atPath: root.path))

        log.setEnabled(true)
        #expect(log.hasFile)
        #expect(launch().isEnabled)
        let fixture = ReplacementLog.forApp(bundleID: "io.wozi.typeee.ax-fixture", preferences: preferences, logs: root)
        #expect(!fixture.isEnabled)
        #expect(fixture.file != log.file)
        await log.capture(.fix) {
            WriteTrace.current?.entry.original = "teh"
            WriteTrace.current?.entry.corrected = "the"
            WriteTrace.current?.entry.outcome = .applied
        }
        log.setEnabled(false)
        let reopened = launch()
        #expect(!reopened.isEnabled && reopened.hasFile)
        reopened.event(.launched)
        await reopened.capture(.undo) { WriteTrace.note(.restored) }
        let entries = try reopened.entries()
        #expect(entries.map(\.event) == ["event", "fix"])
        #expect(entries.last?.original == "teh" && entries.last?.corrected == "the")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(reopened.copyPath(to: board))
        #expect(board.string(forType: .string) == log.file.path)
        reopened.delete()
        #expect(!reopened.hasFile && !launch().isEnabled)
        #expect(!reopened.copyPath(to: board))
    }

    @Test func togglingOrDeletingDuringAFixDiscardsThePendingEntry() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ReplacementLog(directory: root)
        await log.capture(.fix) {
            WriteTrace.current?.entry.original = "discard"
            log.setEnabled(false)
            log.setEnabled(true)
        }
        #expect(try log.entries().map(\.event) == ["event"])
        await log.capture(.fix) {
            log.delete()
            WriteTrace.current?.entry.original = "discard"
        }
        #expect(!log.hasFile)
        log.event(.launched)
        #expect(try log.entries().map(\.event) == ["launch"])
    }

    @Test func historyPersistsAcrossAttemptsAndLaunches() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let log = ReplacementLog(directory: scratch)
        do {
            try await log.capture(.fix) {
                WriteTrace.note(.axWrite, status: .cannotComplete)
                throw EditorError.unexpectedResult
            }
        } catch EditorError.unexpectedResult {}
        let problem = try String(contentsOf: log.file, encoding: .utf8)
        #expect(problem.contains("AXSelectedText write — cannotComplete"))
        #expect(problem.contains(WriteTrace.Step.uncertain.rawValue))
        let permissions = try FileManager.default.attributesOfItem(atPath: log.file.path)
        #expect(permissions[.posixPermissions] as? Int == 0o600)
        await log.capture(.undo) { WriteTrace.note(.verified) }
        let another = ReplacementLog(directory: scratch)
        await another.capture(.fix) {
            WriteTrace.detail(.captured, .range(NSRange(location: 5, length: 4)), .field(21))
            WriteTrace.detail(.requesting, .input(4))
        }
        let updated = try String(contentsOf: log.file, encoding: .utf8)
        #expect(updated.hasPrefix(problem))
        #expect(updated.contains(WriteTrace.Step.verified.rawValue))
        #expect(updated.contains("rangeUTF16=5+4 fieldUTF16=21"))
        #expect(updated.contains("inputUTF16=4"))
        #expect(updated.contains("ms | "))
        another.delete()
        #expect(!log.hasFile)
        #expect(!log.fileError)
    }

    @Test func previousEvaluationRowsSurviveTheOldDiagnosticLimit() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let log = ReplacementLog(directory: scratch)
        let text = String(repeating: "字", count: 4_000)
        for _ in 0..<50 {
            await log.capture(.fix) {
                WriteTrace.current?.entry.original = text
                WriteTrace.current?.entry.corrected = text
                WriteTrace.current?.entry.outcome = .unchanged
            }
        }
        #expect(try Data(contentsOf: log.file).count > 1_048_576)
        #expect(try log.entries().count == 50)
    }

    @Test func cannotPersistArbitraryErrors() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let log = ReplacementLog(directory: scratch)
        let sensitive = "PRIVATE-FIXTURE@example.invalid"
        do {
            try await log.capture {
                throw NSError(domain: sensitive, code: 111, userInfo: [NSLocalizedDescriptionKey: sensitive])
            }
        } catch {
            #expect(error.localizedDescription == sensitive)
        }
        let report = try String(contentsOf: log.file, encoding: .utf8)
        #expect(!report.contains(sensitive))
        #expect(!report.contains("code=111"))
    }

    @Test func unavailableLogDoesNotChangeEditOutcome() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: scratch, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let log = ReplacementLog(directory: scratch)
        let result = await log.capture { WriteTrace.note(.verified); return true }
        #expect(result)
        #expect(log.fileError)
    }

    /// "pasteboard=unreadable" alone hid that a single empty type stopped every paste.
    @Test func pasteboardStopsNameTheStageAndTypeButNoContents() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let log = ReplacementLog(directory: scratch)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        let item = NSPasteboardItem()
        let provider = NoData()
        try #require(item.setString("PRIVATE-CLIPBOARD", forType: .string))
        try #require(item.setDataProvider(provider, forTypes: [.init("dev.typeee.log-fixture")]))
        try #require(board.writeObjects([item]))
        _ = await log.capture(.fix) {
            #expect(throws: PasteboardLease.Failure.self) { try PasteboardLease.prepare("temporary", board: board) }
        }
        let report = try String(contentsOf: log.file, encoding: .utf8)
        #expect(!report.contains("PRIVATE-CLIPBOARD"))
        let steps = try #require(try log.entries().first).steps
        let stop = try #require(steps.first { $0.contains(WriteTrace.Step.clipboardStopped.rawValue) })
        #expect(stop.contains(" stage=data items=1 access="))
        #expect(stop.hasSuffix(" type=dev.typeee.log-fixture"))
        #expect(WriteTrace.Metric.pasteboardType("odd type\nname").value == "type=other")
        #expect(WriteTrace.Metric.pasteboardType("public.utf16-external-plain-text").value
            == "type=public.utf16-external-plain-text")
    }

    @Test func diagnosticMetricsKeepOnlyIdentifiersAndNumbers() {
        #expect(WriteTrace.Metric.role("AXTextArea").value == "role=AXTextArea")
        // A role comes from another app, so anything but an identifier is dropped.
        #expect(WriteTrace.Metric.role("My note: hello world").value == "role=other")
        #expect(WriteTrace.Metric.editable(nil).value == "editable=unknown")
        #expect(WriteTrace.Metric.editable(false).value == "editable=false")
        #expect(WriteTrace.Metric.managerItems(0).value == "managerItems=0")
        #expect(WriteTrace.Metric.osStatus(-25130).value == "osStatus=-25130")
    }

    @Test func launchesRecordTheAppVersion() throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let log = ReplacementLog(directory: scratch)
        log.event(.launched)
        let line = try #require(try log.entries().first?.steps.first)
        #expect(line.contains(" typeee=") && line.contains(" build=") && line.contains(" perAppCheck=")
                && line.hasSuffix(" logFormat=4"))
    }
}

private final class NoData: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ sender: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {}
}
#endif

