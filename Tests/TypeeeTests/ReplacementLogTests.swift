#if TYPEEE_LOCAL_DIAGNOSTICS
import Foundation
import ApplicationServices
import Testing
@testable import Typeee

@MainActor
struct ReplacementLogTests {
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
}
#endif

