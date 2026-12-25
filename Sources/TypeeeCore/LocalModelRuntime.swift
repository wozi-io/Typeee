import Darwin
import Foundation
import Synchronization

/// How to reach the running server. The key changes on every launch.
struct LocalServer: Sendable, Equatable {
    let url: URL
    let key: String
}

/// Runs the downloaded llama.cpp server (`llama-server`): one process, one model and one request at a
/// time, bound to the loopback interface and protected by a random key that never appears in the
/// process list. The server unloads the model after five idle minutes and reloads it on the next fix.
/// Typeee stops it when switching models, when macOS reports critical memory pressure, and on quit.
public final class LocalModelRuntime: Sendable {
    public static let shared = LocalModelRuntime()

    private struct Running: @unchecked Sendable {
        let process: Process
        let server: LocalServer
        let modelFile: URL
        let watchdog: Watchdog?
    }

    /// Stops the server if Typeee dies without quitting, for example after a crash or a force quit.
    /// The shell blocks reading a pipe that only Typeee holds open. When Typeee exits, the kernel
    /// closes it, the read returns and the shell stops the server. It never polls.
    private struct Watchdog: @unchecked Sendable {
        let process: Process
        let pipe: Pipe

        init?(guarding pid: pid_t) {
            process = Process()
            pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "read _; kill -TERM \(pid) 2>/dev/null; sleep 2; kill -KILL \(pid) 2>/dev/null"]
            process.environment = [:]
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            try? pipe.fileHandleForReading.close()
        }

        func dismiss() {
            if process.isRunning { process.terminate() }
            try? pipe.fileHandleForWriting.close()
        }
    }

    private struct State: @unchecked Sendable {
        var running: Running?
        var starting: (file: URL, task: Task<LocalServer, Error>)?
        var lastUse: ContinuousClock.Instant?
        var modelOverride: URL?
        var memoryWatch: DispatchSourceMemoryPressure?
    }

    private let state = Mutex(State())
    let model: LocalModel
    let runtime: LocalRuntime
    let store: LocalModelStore
    /// Seconds of inactivity before the server unloads the model. A fix after that reloads it.
    static let idleSeconds = 300

    init(model: LocalModel = .current, runtime: LocalRuntime = .pinned, store: LocalModelStore = LocalModelStore()) {
        self.model = model
        self.runtime = runtime
        self.store = store
    }

    /// The server setup downloaded. Development builds can point at another copy for evaluations.
    var executable: URL? {
        #if !TYPEEE_DISTRIBUTION
        if let path = ProcessInfo.processInfo.environment["TYPEEE_LLAMA_SERVER"],
           FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        #endif
        return store.executable(for: runtime)
    }

    /// What stops a local model from running now. Setup's Download fixes `.notInstalled`.
    public func issue(model requested: LocalModel? = nil,
                      memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> LocalModelIssue? {
        if let hardware = LocalModel.hardwareIssue(memory: memory) { return hardware }
        if executable == nil { return .notInstalled }
        if resolvedFile(for: requested) == nil { return .notInstalled }
        return nil
    }

    /// Resolves the verified GGUF file to launch for an optional explicit model selection.
    func resolvedFile(for requested: LocalModel?) -> URL? {
        if let override = state.withLock({ $0.modelOverride }) { return override }
        if let requested {
            return store.isInstalled(requested) ? store.url(for: requested) : nil
        }
        return installed.map(store.url(for:))
    }

    /// This Mac's model, or the other one when only that is installed, as after Migration Assistant
    /// moves a set-up Typeee from a MacBook Air to a MacBook Pro.
    var installed: LocalModel? {
        [model, model == .standard ? .compact : .standard].first(where: store.isInstalled)
    }

    /// Evaluations run other GGUF files through the same server settings.
    public func overrideModel(_ url: URL) {
        state.withLock { $0.modelOverride = url }
    }

    func arguments(model file: URL, port: Int, context: Int? = nil) -> [String] {
        var extra: [String] = []
        #if !TYPEEE_DISTRIBUTION
        // Evaluations of other models can add their own flags, such as --swa-full for Gemma.
        extra = ProcessInfo.processInfo.environment["TYPEEE_LLAMA_EXTRA"]?.split(separator: " ").map(String.init) ?? []
        #endif
        return [
            "-m", file.path, "--alias", "typeee", "--host", "127.0.0.1", "--port", String(port),
            "--offline", "--no-webui", "--no-slots", "--no-mmproj", "--log-disable",
            "-ngl", "all", "-fa", "on", "-np", "1", "-c", String(context ?? model.context), "--jinja",
            "--cache-prompt", "--cache-ram", "128", "--ctx-checkpoints", "4",
            "--sleep-idle-seconds", String(Self.idleSeconds), "--reasoning", "off",
            "--temp", "0", "--repeat-penalty", "1", "--presence-penalty", "0", "--frequency-penalty", "0",
        ] + extra
    }

    /// Starts the server if needed (or restarts it if switching models) and waits until it accepts requests.
    func endpoint(model requested: LocalModel? = nil) async throws -> LocalServer {
        guard let file = resolvedFile(for: requested) else { throw ProviderError.localModel(.notInstalled) }
        let context = (requested ?? installed ?? model).context
        enum Next { case ready(LocalServer), wait(Task<LocalServer, Error>), switchAndStart }
        func begin() -> Next {
            state.withLock { state in
                if let running = state.running, running.process.isRunning {
                    if running.modelFile == file {
                        state.lastUse = .now
                        return .ready(running.server)
                    }
                    return .switchAndStart
                }
                if let starting = state.starting {
                    return starting.file == file ? .wait(starting.task) : .switchAndStart
                }
                let task = Task { try await self.launch(file: file, context: context) }
                state.starting = (file, task)
                return .wait(task)
            }
        }
        while true {
            switch begin() {
            case .ready(let server): return server
            case .wait(let task): return try await task.value
            case .switchAndStart: stop()
            }
        }
    }

    @concurrent
    private func launch(file: URL, context: Int) async throws -> LocalServer {
        defer {
            state.withLock {
                if $0.starting?.file == file { $0.starting = nil }
            }
        }
        guard let executable else { throw ProviderError.localModel(.notInstalled) }
        Self.reapStale(executable)
        // Another process can take the chosen port before the server binds it. Try once more.
        for _ in 0..<2 {
            try Task.checkCancellation()
            let port = try Self.freePort()
            let key = Self.randomKey()
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments(model: file, port: port, context: context)
            process.environment = [
                "LLAMA_API_KEY": key, "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(),
            ]
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] ended in self?.ended(ended) }
            do { try process.run() } catch { throw ProviderError.localModel(.failedToStart) }
            Self.recordPID(process.processIdentifier)
            let watchdog = Watchdog(guarding: process.processIdentifier)
            let server = LocalServer(url: URL(string: "http://127.0.0.1:\(port)/v1")!, key: key)
            let ready: Bool
            do { ready = try await Self.waitUntilReady(process, port: port) } catch {
                // Cancelled or timed out while loading. Don't leave a half-started server behind.
                watchdog?.dismiss()
                if process.isRunning { process.terminate() }
                throw error
            }
            if !ready { watchdog?.dismiss() }
            if ready {
                state.withLock {
                    $0.running = Running(process: process, server: server, modelFile: file, watchdog: watchdog)
                    $0.lastUse = .now
                }
                watchMemory()
                return server
            }
        }
        throw ProviderError.localModel(.failedToStart)
    }

    private func ended(_ process: Process) {
        let watchdog = state.withLock { state -> Watchdog?? in
            guard let running = state.running, running.process === process else { return .none }
            state.running = nil
            return .some(running.watchdog)
        }
        guard let watchdog else { return }
        watchdog?.dismiss()
        try? FileManager.default.removeItem(at: Self.pidFile)
    }

    /// Stops the server now. Safe to call from `applicationWillTerminate`.
    public func stop() {
        let (running, starting) = state.withLock { state in
            defer { state.running = nil; state.starting = nil }
            return (state.running, state.starting?.task)
        }
        starting?.cancel()
        running?.watchdog?.dismiss()
        guard let process = running?.process, process.isRunning else { return }
        process.terminate()
        let deadline = Date.now.addingTimeInterval(0.5)
        while process.isRunning, Date.now < deadline { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(at: Self.pidFile)
    }

    /// Starts the server and waits until the model is loaded. Setup calls this before timing its
    /// sample, because real fixes load the model on the first tap of the shortcut.
    public func warmUp(model requested: LocalModel? = nil) async throws {
        _ = try await endpoint(model: requested)
    }

    /// Loads the model and caches the system prompt between the two taps of the shortcut. Skips the
    /// request when the server ran a fix recently for the same model, because one slot would make
    /// the real fix wait.
    public func prewarm(rules: String, model requested: LocalModel? = nil) {
        guard let file = resolvedFile(for: requested), issue(model: requested) == nil else { return }
        let needed = state.withLock { state -> Bool in
            if let starting = state.starting, starting.file == file { return false }
            guard let running = state.running, running.process.isRunning, running.modelFile == file else { return true }
            guard let lastUse = state.lastUse else { return true }
            return lastUse.duration(to: .now) > .seconds(Self.idleSeconds - 30)
        }
        guard needed else { return }
        Task.detached(priority: .userInitiated) { [self] in
            guard let server = try? await endpoint(model: requested) else { return }
            let body: [String: Any] = [
                "model": "typeee", "max_tokens": 1, "temperature": 0, "cache_prompt": true,
                "chat_template_kwargs": ["enable_thinking": false],
                "messages": [["role": "system", "content": rules], ["role": "user", "content": "<text>Hi.</text>"]],
            ]
            var request = URLRequest(url: server.url.appending(path: "chat/completions"), timeoutInterval: 60)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(server.key)", forHTTPHeaderField: "Authorization")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            _ = try? await Self.loopback.data(for: request)
        }
    }

    private func watchMemory() {
        state.withLock { state in
            guard state.memoryWatch == nil else { return }
            let source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .global(qos: .utility))
            source.setEventHandler { [weak self] in self?.stop() }
            source.resume()
            state.memoryWatch = source
        }
    }

    // MARK: - Process helpers

    static let loopback: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 60
        // Room for the longest text. Each request carries its own, usually shorter, limit.
        configuration.timeoutIntervalForResource = (ProviderKind.longestLocalReply + .seconds(10)) / .seconds(1)
        return URLSession(configuration: configuration)
    }()

    /// A large model can take a while to read from disk the first time after a restart.
    @concurrent
    static func waitUntilReady(_ process: Process, port: Int, timeout: Duration = .seconds(120)) async throws -> Bool {
        let health = URL(string: "http://127.0.0.1:\(port)/health")!
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard process.isRunning else { return false }
            var request = URLRequest(url: health, timeoutInterval: 1)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let (_, response) = try? await loopback.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                return true
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        process.terminate()
        throw ProviderError.localModel(.failedToStart)
    }

    static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ProviderError.localModel(.failedToStart) }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else { throw ProviderError.localModel(.failedToStart) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    static func randomKey() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    static var pidFile: URL {
        URL.applicationSupportDirectory.appending(components: "Typeee", "llama-server.pid")
    }

    private static func recordPID(_ pid: pid_t) {
        try? FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(String(pid).utf8).write(to: pidFile, options: .atomic)
    }

    /// A server left behind when Typeee crashed keeps its memory until something stops it.
    /// Only stop a process that is this exact server binary.
    static func reapStale(_ executable: URL) {
        defer { try? FileManager.default.removeItem(at: pidFile) }
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard URL(fileURLWithPath: path).resolvingSymlinksInPath() == executable.resolvingSymlinksInPath() else { return }
        kill(pid, SIGKILL)
    }
}
