import Foundation
import Testing
@testable import TypeeeCore

struct ProviderCLITests {
    private func fixture(_ cli: ProviderCLI, _ script: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(component: "CLI test " + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let executable = directory.appending(component: cli.rawValue)
        try ("#!/bin/sh\nset -eu\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return directory
    }

    @Test func lookupUsesAbsolutePathsThenCommonInstallLocations() throws {
        let paths = ProviderCLI.searchPaths(path: ":.:/usr/bin:local/bin:/usr/bin", home: "/Users/example")
        #expect(paths.first == "/usr/bin")
        #expect(paths.count == Set(paths).count)
        #expect(paths.allSatisfy { $0.hasPrefix("/") })
        #expect(paths.contains("/Users/example/.local/bin") && paths.contains("/Users/example/.claude/local"))
        let directory = try fixture(.codex, "exit 0")
        defer { try? FileManager.default.removeItem(at: directory) }
        let linkDirectory = directory.appending(component: "linked")
        try FileManager.default.createDirectory(at: linkDirectory, withIntermediateDirectories: false)
        let link = linkDirectory.appending(component: "codex")
        let target = directory.appending(component: "codex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(ProviderCLI.codex.find(in: [linkDirectory.path, directory.path])?.path == link.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        #expect(ProviderCLI.codex.find(in: [directory.path]) == nil)
        try FileManager.default.createDirectory(at: directory.appending(component: "claude"), withIntermediateDirectories: false)
        #expect(ProviderCLI.claude.find(in: [directory.path]) == nil)
    }

    /// Stands in for a login shell whose startup file adds a directory no default covers.
    private func shell(_ startup: String) throws -> (shell: URL, home: URL) {
        let home = FileManager.default.temporaryDirectory.appending(component: "CLI home " + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let shell = home.appending(component: "shell")
        try ("#!/bin/sh\n" + startup + "\nfor command; do :; done\neval \"$command\"\n")
            .write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
        return (shell, home)
    }

    @Test func shellPathFindsInstallsOutsideTheDefaults() async throws {
        let directory = try fixture(.codex, "exit 0")
        // A noisy startup file and a helper that keeps stdout open must not hide or delay the answer.
        let (shell, home) = try shell("echo 'PATH=/wrong'; echo welcome >&2; /bin/sleep 4 &\nexport PATH=\"\(directory.path):$PATH\"")
        defer { for url in [directory, home] { try? FileManager.default.removeItem(at: url) } }
        let locator = CLILocator(shell: shell, inherited: "/usr/bin:/bin", home: home.path)
        let start = ContinuousClock.now
        let found = try #require(await locator.find(.codex))
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(found.executable.path == directory.appending(component: "codex").path)
        // Script-based CLIs need the same PATH to find their runtime.
        #expect(Array(found.paths.prefix(3)) == [directory.path, "/usr/bin", "/bin"])
    }

    @Test func missingCLIIsFoundAfterItIsInstalled() async throws {
        let directory = try fixture(.codex, "exit 0")
        let (shell, home) = try shell(". \"$(/usr/bin/dirname \"$0\")/rc\"")
        defer { for url in [directory, home] { try? FileManager.default.removeItem(at: url) } }
        let rc = home.appending(component: "rc")
        try "".write(to: rc, atomically: true, encoding: .utf8)
        let locator = CLILocator(shell: shell, inherited: "/usr/bin:/bin", home: home.path)
        await locator.warm()
        let renamed = directory.appending(component: "claude")
        try FileManager.default.moveItem(at: directory.appending(component: "codex"), to: renamed)
        #expect(await locator.find(.claude) == nil)
        try "export PATH=\"\(directory.path):$PATH\"".write(to: rc, atomically: true, encoding: .utf8)
        #expect(await locator.find(.claude)?.executable.path == renamed.path)
    }

    @Test(arguments: ["exit 1", "exec /bin/sleep 10"])
    func brokenShellFallsBackToUsualFolders(_ startup: String) async throws {
        let (shell, home) = try shell(startup)
        defer { try? FileManager.default.removeItem(at: home) }
        let local = home.appending(path: ".claude/local")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: shell, to: local.appending(component: "claude"))
        let locator = CLILocator(shell: shell, inherited: "", home: home.path, timeout: .milliseconds(300))
        let start = ContinuousClock.now
        #expect(await locator.find(.claude)?.executable.path == local.appending(component: "claude").path)
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash", "/bin/sh", "/bin/tcsh", "/bin/ksh"])
    func realShellsReportTheirPath(_ shell: String) async throws {
        let path = await CLILocator.shellPath(URL(filePath: shell), inherited: "/usr/bin:/bin", timeout: .seconds(10))
        #expect(try #require(path).split(separator: ":").contains("/usr/bin"))
    }

    @Test func pickerOnlySuggestsVisibleModelIDsOnce() {
        let catalog = """
        {"models":[{"slug":"one","visibility":"list"},{"slug":"two","visibility":"hide"},
                   {"slug":"one","visibility":"list"},{"slug":"--flag","visibility":"list"},
                   {"slug":"three-1.2","visibility":"list"}]}
        """
        #expect(ProviderCLI.modelIDs(in: Data(catalog.utf8)) == ["one", "three-1.2"])
        #expect(ProviderCLI.modelIDs(in: Data("not a catalog".utf8)).isEmpty)
    }

    @Test(arguments: [ProviderKind.codex, .claudeCode])
    func keylessProvidersRejectCredentialsAndFlags(_ kind: ProviderKind) throws {
        var settings = ProviderSettings()
        settings.kind = kind
        try settings.validate(key: "")
        #expect(!settings.identity.isEmpty)
        let identity = settings.identity
        settings.baseURL = "https://example.org"
        settings.model = "custom-v2[1m]"
        try settings.validate(key: "")
        #expect(settings.identity == identity)
        settings.kind = kind == .codex ? .claudeCode : .codex
        #expect(settings.identity != identity)
        settings.kind = kind
        #expect(throws: ProviderError.invalidKey) { try settings.validate(key: "private") }
        #expect(throws: ProviderError.invalidURL) { _ = try settings.request("teh", key: "") }
        settings.extraJSON = "{}"
        #expect(throws: ProviderError.invalidExtraJSON) { try settings.validate(key: "") }
        settings.extraJSON = ""
        for id in ["--dangerous", "bad\nid", "one two", String(repeating: "a", count: 257)] {
            settings.model = id
            #expect(throws: ProviderError.invalidModel) { try settings.validate(key: "") }
        }
    }

    @Test(arguments: [ProviderKind.codex, .claudeCode])
    func correctionUsesOnlyStdinAndValidatedFinalReply(_ kind: ProviderKind) async throws {
        let cli = try #require(kind.cli)
        #expect(!cli.arguments(model: "").contains("--model"))
        let response = cli == .codex ? #"""
        {"type":"thread.started","thread_id":"example"}
        {"type":"turn.started"}
        {"type":"item.completed","item":{"type":"agent_message","text":"<text>Please send the note to Typeee.</text>\n<names>Typeee</names>"}}
        {"type":"turn.completed"}
        """# : #"""
        {"type":"result","subtype":"success","is_error":false,"stop_reason":"end_turn","result":"Please send the note to Typeee.\n<names>Typeee</names>"}
        """#
        let directory = try fixture(cli, """
        case "$*" in *Typeee*|*private*|*teh*) exit 2 ;; esac
        case "$*" in *"--model example-id"*) ;; *) exit 3 ;; esac
        /usr/bin/head -c 100000 /dev/zero >&2
        prompt=$(/bin/cat)
        case "$prompt" in *"private instructions"*"Known words: Typeee"*"<text>  Please send teh note to Typeee.  </text>"*) ;; *) exit 4 ;; esac
        /bin/cat <<'JSON'
        \(response)
        JSON
        """)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = ProviderClient(cli: CLIProofreader(paths: [directory.path])) { _ in
            Issue.record("CLI fixes must never use the HTTP transport")
            throw ProviderError.network
        }
        var settings = ProviderSettings()
        settings.kind = kind
        settings.instructions = "private instructions"
        settings.model = "example-id"
        let preview: @Sendable (String) -> Void = { _ in Issue.record("Unexpected partial reply") }
        let result = try await client.proofread("  Please send teh note to Typeee.  ", settings: settings, key: "",
                                                knownWords: ["Typeee"], preview: preview)
        #expect(result.text == "  Please send the note to Typeee.  ")
        #expect(result.terms == ["Typeee"])
    }

    @Test func incompleteRepliesAndToolCallsAreRejected() {
        let message = #"{"type":"item.completed","item":{"type":"agent_message","text":"hello"}}"#
        let end = #"{"type":"turn.completed"}"#
        let tool = #"{"type":"item.started","item":{"type":"command_execution"}}"#
        for output in [message, end, "\(tool)\n\(message)\n\(end)", "\(message)\n\(message)\n\(end)", "hello"] {
            #expect(throws: ProviderError.unusableReply) {
                _ = try ProviderCLI.codex.completion(.init(status: 0, output: Data(output.utf8)))
            }
        }
        let truncated = #"{"type":"result","subtype":"success","is_error":false,"stop_reason":"max_tokens","result":"some"}"#
        #expect(throws: ProviderError.unusableReply) {
            _ = try ProviderCLI.claude.completion(.init(status: 0, output: Data(truncated.utf8)))
        }
    }

    @Test func failuresNeverExposeDiagnosticsOrUseAnotherProvider() async throws {
        await #expect(throws: ProviderError.cliMissing(.codex)) {
            _ = try await CLIProcess.run(.codex, paths: [], arguments: [], timeout: .seconds(1))
        }
        let directory = try fixture(.claude, "echo 'Not logged in. private diagnostic'; exit 1")
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = try await CLIProcess.run(.claude, paths: [directory.path], arguments: [],
                                              input: Data(repeating: 65, count: 200_000), timeout: .seconds(1))
        #expect(throws: ProviderError.cliSignIn(.claude)) { _ = try ProviderCLI.claude.completion(result) }
        #expect(!ProviderError.cliSignIn(.claude).localizedDescription.contains("private"))
    }

    @Test func cliFixesWaitLongerThanServerFixes() {
        // A cold CLI run on a long passage and a slow model routinely passes 15 seconds. The built-in
        // model can load from disk and stream a long passage on a MacBook Air.
        for kind in ProviderKind.allCases {
            let expected: Duration = kind == .local ? .seconds(120) : kind.cli == nil ? .seconds(15) : .seconds(60)
            #expect(kind.replyTimeout == expected)
        }
        #expect(CLIProofreader().timeout == .seconds(60))
    }

    @Test func childStopsOnTimeoutAndCancellation() async throws {
        let directory = try fixture(.codex, "exec /bin/sleep 10")
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = ContinuousClock.now
        await #expect(throws: ProviderError.timeout) {
            _ = try await CLIProcess.run(.codex, paths: [directory.path], arguments: [], timeout: .milliseconds(80))
        }
        let task = Task { try await CLIProcess.run(.codex, paths: [directory.path], arguments: [], timeout: .seconds(10)) }
        try await Task.sleep(for: .milliseconds(80))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(start.duration(to: .now) < .seconds(2))
    }
}
