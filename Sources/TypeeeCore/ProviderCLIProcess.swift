import Darwin
import Foundation

enum CLIProcess {
    struct Result {
        var status: Int32
        var output = Data()
        var errors = Data()
    }

    // Keep stdin and both output pipes moving together, including when the child
    // exits before reading or fills stderr before reading the first byte of stdin.
    @concurrent
    static func run(_ cli: ProviderCLI, paths: [String] = ProviderCLI.paths, arguments: [String],
                    input: Data = Data(), timeout: Duration) async throws -> Result {
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + timeout
        guard let executable = cli.find(in: paths) else { throw ProviderError.cliMissing(cli) }

        let directory = FileManager.default.temporaryDirectory.appending(component: "Typeee-" + UUID().uuidString)
        let process = Process()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // Don't forward API keys, client hooks, or session flags from the process that launched Typeee.
        let allowed = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "CODEX_HOME", "CLAUDE_CONFIG_DIR"]
        var environment = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        environment["PATH"] = paths.joined(separator: ":")
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let writer = stdin.fileHandleForWriting
        let readers = [stdout.fileHandleForReading, stderr.fileHandleForReading]
        for handle in readers + [writer] {
            guard fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else { throw ProviderError.cliFailed(cli) }
        }
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw ProviderError.cliFailed(cli) }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw ProviderError.cliFailed(cli) }
        defer {
            if process.isRunning {
                // An npm launcher may have spawned a native CLI in its own process group.
                let pid = process.processIdentifier
                if pid > 1 { kill(getpgid(pid) == pid ? -pid : pid, SIGKILL) }
            }
            try? FileManager.default.removeItem(at: directory)
        }
        try Task.checkCancellation()
        do { try process.run() } catch { throw ProviderError.cliFailed(cli) }
        var result = Result(status: -1)
        var written = 0
        var inputClosed = input.isEmpty
        var buffer = [UInt8](repeating: 0, count: 32_768)
        var outputDone = false, errorsDone = false

        func readChunk(_ handle: FileHandle, into data: inout Data, done: inout Bool) throws -> Bool {
            guard !done else { return false }
            let count = read(handle.fileDescriptor, &buffer, buffer.count)
            if count == 0 { done = true }
            if count < 0, errno != EAGAIN, errno != EINTR { throw ProviderError.cliFailed(cli) }
            guard count > 0 else { return false }
            guard data.count + count <= ProviderStream.byteLimit else { throw ProviderError.unusableReply }
            data.append(contentsOf: buffer.prefix(count))
            return true
        }

        if inputClosed { try? writer.close() }
        while true {
            try Task.checkCancellation()
            guard .now < deadline else { throw ProviderError.timeout }
            var progressed = false
            if !inputClosed {
                let count = input.withUnsafeBytes { bytes in
                    write(writer.fileDescriptor, bytes.baseAddress!.advanced(by: written), input.count - written)
                }
                if count > 0 {
                    written += count
                    progressed = true
                    inputClosed = written == input.count
                } else if count < 0, errno != EAGAIN, errno != EINTR {
                    if errno != EPIPE { throw ProviderError.cliFailed(cli) }
                    inputClosed = true
                }
                if inputClosed { try? writer.close() }
            }
            if try readChunk(readers[0], into: &result.output, done: &outputDone) { progressed = true }
            if try readChunk(readers[1], into: &result.errors, done: &errorsDone) { progressed = true }
            if outputDone, errorsDone, !process.isRunning {
                guard process.terminationReason == .exit,
                      process.terminationStatus != 0 || written == input.count else { throw ProviderError.cliFailed(cli) }
                result.status = process.terminationStatus
                return result
            }
            if !progressed { try await Task.sleep(for: .milliseconds(15)) }
        }
    }
}
