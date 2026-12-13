#if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
import Foundation
import Testing
@testable import Typeee

extension ReplacementLog {
    func entries() throws -> [Entry] {
        try Data(contentsOf: file).split(separator: 0x0A).map { try JSONDecoder().decode(Entry.self, from: $0) }
    }
}

@MainActor
struct EvaluationLogTests {
    @Test func oneRowIncludesVerbatimTextAndUsageEvenWithNestedWrites() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = ReplacementLog(directory: directory)
        let original = "  请看 \"teh\" 👩🏽‍🍳\r\n\nnext\tline\\\n"
        let corrected = original.replacing("teh", with: "the")
        await log.capture(.fix) {
            WriteTrace.detail(.focusHost, .host(EditorHost("com.apple.TextEdit")))
            WriteTrace.note(.firstPreview)
            await log.capture(.prepareWrite) { WriteTrace.note(.verified) }
            WriteTrace.current?.entry.original = original
            WriteTrace.current?.entry.corrected = corrected
            WriteTrace.current?.entry.outcome = .applied
        }
        let reopened = ReplacementLog(directory: directory)
        await reopened.capture(.undo) { WriteTrace.note(.restored) }
        let rows = try log.entries()
        try #require(rows.count == 2)
        #expect(rows[0].event == "fix")
        #expect(rows[0].original?.utf8.elementsEqual(original.utf8) == true)
        #expect(rows[0].corrected?.utf8.elementsEqual(corrected.utf8) == true)
        #expect(rows[0].adapter == EditorHost("com.apple.TextEdit").rawValue)
        #expect(rows[0].firstPreviewMs != nil)
        #expect(rows[0].steps.contains { $0.contains(WriteTrace.Step.verified.rawValue) })
        #expect(rows[1].event == "undo" && rows[1].outcome == .restored)
        #expect(rows[1].original == nil && rows[1].corrected == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["activity.private.jsonl"])
        reopened.delete()
        #expect(!log.hasFile)
        reopened.event(.launched)
        #expect(try log.entries().map(\.event) == ["launch"])
    }

    @Test func aRedirectedDirectoryCannotReceiveOrDeleteCorrections() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let target = root.appending(path: "target")
        let link = root.appending(path: "link")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let log = ReplacementLog(directory: link)
        let other = target.appending(path: log.file.lastPathComponent)
        try Data("existing".utf8).write(to: other)
        log.event(.launched)
        #expect(log.fileError)
        #expect(!log.hasFile)
        log.delete()
        #expect(try String(contentsOf: other, encoding: .utf8) == "existing")
    }

    @Test func cancelledFixesAndRedirectedFilesAreSkipped() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let log = ReplacementLog(directory: directory)
        await Task {
            await log.capture(.fix) {
                WriteTrace.current?.entry.original = "private"
                WriteTrace.current?.entry.corrected = "private answer"
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }.value
        let row = try #require(try log.entries().first)
        #expect(row.outcome == .cancelled)
        #expect(row.original == nil && row.corrected == nil)
        log.delete()
        let other = directory.appending(path: "other")
        try Data().write(to: other)
        try fm.createSymbolicLink(at: log.file, withDestinationURL: other)
        log.event(.launched)
        #expect(log.fileError)
        #expect(try Data(contentsOf: other).isEmpty)
    }
}
#endif
