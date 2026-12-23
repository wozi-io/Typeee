import CryptoKit
import Foundation

/// Why a local model can't run yet. Each case is something the user can see or act on.
public enum LocalModelIssue: String, Sendable, Equatable {
    case memory = "Running a local model needs a Mac with at least 16 GB of memory."
    case processor = "Running a local model needs a Mac with Apple silicon."
    case notInstalled = "Download a local model first."
    case failedToStart = "The local model couldn’t start. Try again, or restart your Mac."
    case diskSpace = "Not enough free space to download the local model."
    case downloadFailed = "The model download failed. Check your connection and try again."
    case damaged = "The downloaded model didn’t match. Download it again."
}

/// The llama.cpp server that runs the model: the official macOS arm64 build, pinned by tag and
/// SHA-256. Setup downloads it with the model, so the app itself stays small. Only the server, the
/// libraries it loads and the MIT notice are kept.
public struct LocalRuntime: Sendable, Equatable {
    public let tag: String
    public let url: URL
    public let bytes: Int64
    public let sha256: String
    /// Files to keep from the archive's `llama-<tag>` folder. The first is the server.
    public let files: [String]

    public init(tag: String, url: URL, bytes: Int64, sha256: String, files: [String]) {
        self.tag = tag
        self.url = url
        self.bytes = bytes
        self.sha256 = sha256
        self.files = files
    }

    /// Update the tag, size and SHA-256 together, then rerun docs/local-model/testing-plan.md.
    public static let pinned = LocalRuntime(
        tag: "b11146",
        url: URL(string: "https://github.com/ggml-org/llama.cpp/releases/download/b11146/llama-b11146-bin-macos-arm64.tar.gz")!,
        bytes: 11_189_714,
        sha256: "1ad3f9eff80edb9dbef4259ad564d1720612ef7eea48fa4afed0e54f5f3d5711",
        files: [
            "llama-server", "libllama-server-impl.dylib", "libllama-common.0.dylib", "libmtmd.0.dylib",
            "libllama.0.dylib", "libggml.0.dylib", "libggml-base.0.dylib", "libggml-cpu.0.dylib",
            "libggml-blas.0.dylib", "libggml-metal.0.dylib", "libggml-rpc.0.dylib", "LICENSE",
        ]
    )
}

/// An open-weight model Typeee can download and run locally via llama.cpp. Pinned by revision, size and SHA-256.
public struct LocalModel: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let file: String
    public let url: URL
    public let bytes: Int64
    public let sha256: String
    /// Total tokens for the system prompt, the text and the reply.
    public let context: Int

    public init(id: String = "", name: String, file: String, url: URL, bytes: Int64, sha256: String, context: Int) {
        self.id = id.isEmpty ? file : id
        self.name = name
        self.file = file
        self.url = url
        self.bytes = bytes
        self.sha256 = sha256
        self.context = context
    }

    /// Qwen3.5 4B, Q4_K_M, Apache 2.0. Recommended for Pro, Max and Ultra chips and available as a
    /// higher-quality choice on any 16 GB+ Apple silicon Mac (docs/local-model/eval.md).
    public static let standard = LocalModel(
        id: "qwen3.5-4b",
        name: "Qwen3.5 4B",
        file: "Qwen3.5-4B-Q4_K_M.gguf",
        url: URL(string: "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523/Qwen3.5-4B-Q4_K_M.gguf")!,
        bytes: 2_740_937_888,
        sha256: "00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4",
        context: 8_192
    )

    /// Qwen3.5 2B, Q4_K_M, Apache 2.0. Recommended for base chips such as every MacBook Air for faster
    /// decoding on 153 GB/s memory bandwidth, with lower memory usage.
    public static let compact = LocalModel(
        id: "qwen3.5-2b",
        name: "Qwen3.5 2B",
        file: "Qwen3.5-2B-Q4_K_M.gguf",
        url: URL(string: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/f6d5376be1edb4d416d56da11e5397a961aca8ae/Qwen3.5-2B-Q4_K_M.gguf")!,
        bytes: 1_280_835_840,
        sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
        context: 8_192
    )

    /// All open-weight models available to download and run locally, smallest first.
    public static let all: [LocalModel] = [.compact, .standard]

    /// The default model for this Mac: the 4B on Pro, Max and Ultra chips, the 2B everywhere else.
    public static let current = recommended()

    public static func named(_ id: String) -> LocalModel? {
        all.first { $0.id == id }
    }

    /// Resolves a saved model ID (`""` means this Mac's default recommendation).
    public static func selected(for id: String, fallback: LocalModel = .current) -> LocalModel {
        id.isEmpty ? fallback : (named(id) ?? fallback)
    }

    public static func recommended(chip: String = chipName) -> LocalModel {
        chip.range(of: #"\b(Pro|Max|Ultra)\b"#, options: .regularExpression) != nil ? .standard : .compact
    }

    /// For example "Apple M5" on a MacBook Air or "Apple M5 Max".
    public static var chipName: String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var name = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0) == 0 else { return "" }
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// A 16 GB Mac reports exactly 16 GiB. 8 GB Macs keep Apple's model, because a 4B model would
    /// leave too little room for everything else.
    public static let minimumMemory: UInt64 = 15 << 30

    /// Download size for the interface, such as "2.7 GB".
    public var size: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// Room for the corrected text, an optional names line and the end of the reply. A token is
    /// rarely shorter than a UTF-8 byte, so this covers the whole text without filling the context.
    public func outputLimit(for text: String) -> Int {
        min(context / 2, max(128, text.utf8.count + 96))
    }

    /// Whether this Mac can run the model at all, before any download.
    public static func hardwareIssue(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> LocalModelIssue? {
        #if arch(arm64)
        return memory >= minimumMemory ? nil : .memory
        #else
        return .processor
        #endif
    }
}

/// Where the model lives. A sidecar records the SHA-256 that was verified, so a launch only checks the size.
public struct LocalModelStore: Sendable {
    /// Holds `Models` and `Runtime`.
    public let root: URL
    public var directory: URL { root.appending(component: "Models", directoryHint: .isDirectory) }
    var runtimeRoot: URL { root.appending(component: "Runtime", directoryHint: .isDirectory) }

    public init(root: URL = LocalModelStore.defaultRoot) {
        self.root = root
    }

    public static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(component: "Typeee", directoryHint: .isDirectory)
    }

    // MARK: Runtime

    func runtimeDirectory(for runtime: LocalRuntime) -> URL {
        runtimeRoot.appending(component: "llama-" + runtime.tag, directoryHint: .isDirectory)
    }

    private func runtimeMarker(for runtime: LocalRuntime) -> URL {
        runtimeRoot.appending(component: "llama-" + runtime.tag + ".sha256")
    }

    /// Every kept file is present and the archive was verified when it was unpacked.
    public func isRuntimeInstalled(_ runtime: LocalRuntime) -> Bool {
        let folder = runtimeDirectory(for: runtime)
        return (try? String(contentsOf: runtimeMarker(for: runtime), encoding: .utf8)) == runtime.sha256
            && runtime.files.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(component: $0).path) }
            && FileManager.default.isExecutableFile(atPath: folder.appending(component: runtime.files[0]).path)
    }

    public func executable(for runtime: LocalRuntime) -> URL? {
        isRuntimeInstalled(runtime) ? runtimeDirectory(for: runtime).appending(component: runtime.files[0]) : nil
    }

    /// Downloads the archive, checks its SHA-256, unpacks only the kept files and removes older versions.
    public func installRuntime(
        _ runtime: LocalRuntime, configuration: URLSessionConfiguration? = nil,
        progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
    ) async throws {
        if isRuntimeInstalled(runtime) { return }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: runtimeRoot, withIntermediateDirectories: true)
        let archive = runtimeRoot.appending(component: "llama-\(runtime.tag).tar.gz")
        let resumeFile = runtimeRoot.appending(component: "llama-\(runtime.tag).resume")
        defer { try? fileManager.removeItem(at: archive) }
        let resumeData = try? Data(contentsOf: resumeFile)
        try? fileManager.removeItem(at: resumeFile)
        try await LocalModelDownload(destination: archive, resumeFile: resumeFile, progress: progress)
            .run(url: runtime.url, resumeData: resumeData, configuration: configuration)
        guard size(of: archive) == runtime.bytes, try await Self.sha256(of: archive) == runtime.sha256 else {
            throw ProviderError.localModel(.damaged)
        }
        let work = runtimeRoot.appending(component: "unpack-" + UUID().uuidString, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: work) }
        try await Self.unpack(archive, into: work)
        let source = work.appending(component: "llama-" + runtime.tag, directoryHint: .isDirectory)
        let staged = work.appending(component: "kept", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staged, withIntermediateDirectories: false)
        for file in runtime.files {
            // The archive links versioned library names to real files. Keep the files themselves.
            let real = source.appending(component: file).resolvingSymlinksInPath()
            guard real.path.hasPrefix(work.resolvingSymlinksInPath().path + "/"),
                  fileManager.fileExists(atPath: real.path) else { throw ProviderError.localModel(.damaged) }
            let target = staged.appending(component: file)
            try fileManager.copyItem(at: real, to: target)
            try fileManager.setAttributes([.posixPermissions: file == "LICENSE" ? 0o644 : 0o755], ofItemAtPath: target.path)
        }
        let folder = runtimeDirectory(for: runtime)
        try? fileManager.removeItem(at: folder)
        try fileManager.moveItem(at: staged, to: folder)
        try Data(runtime.sha256.utf8).write(to: runtimeMarker(for: runtime), options: .atomic)
        // An update leaves the previous version behind. Nothing else uses it.
        for item in (try? fileManager.contentsOfDirectory(at: runtimeRoot, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent.hasPrefix("llama-") && !item.lastPathComponent.hasPrefix("llama-" + runtime.tag) {
            try? fileManager.removeItem(at: item)
        }
    }

    @concurrent
    private static func unpack(_ archive: URL, into folder: URL) async throws {
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", folder.path]
        tar.standardOutput = FileHandle.nullDevice
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw ProviderError.localModel(.damaged) }
    }

    // MARK: Model

    public func url(for model: LocalModel) -> URL { directory.appending(component: model.file) }

    private func marker(for model: LocalModel) -> URL { directory.appending(component: model.file + ".sha256") }
    private func partial(for model: LocalModel) -> URL { directory.appending(component: model.file + ".download") }
    private func resume(for model: LocalModel) -> URL { directory.appending(component: model.file + ".resume") }

    /// The file is complete and was verified when it was installed.
    public func isInstalled(_ model: LocalModel) -> Bool {
        size(of: url(for: model)) == model.bytes
            && (try? String(contentsOf: marker(for: model), encoding: .utf8)) == model.sha256
    }

    /// A file of the right size that hasn't been verified yet, such as one copied in by hand.
    public func needsVerification(_ model: LocalModel) -> Bool {
        !isInstalled(model) && size(of: url(for: model)) == model.bytes
    }

    private func size(of url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    /// Hashes an existing file and records it. A mismatch removes the file.
    @concurrent
    public func verify(_ model: LocalModel) async throws {
        let file = url(for: model)
        guard try await Self.sha256(of: file) == model.sha256 else {
            try? FileManager.default.removeItem(at: file)
            throw ProviderError.localModel(.damaged)
        }
        try Data(model.sha256.utf8).write(to: marker(for: model), options: .atomic)
    }

    /// Removes the model and any partial download.
    public func remove(_ model: LocalModel) throws {
        for item in [url(for: model), marker(for: model), partial(for: model), resume(for: model)] {
            do { try FileManager.default.removeItem(at: item) }
            catch CocoaError.fileNoSuchFile {}
        }
    }

    @concurrent
    static func sha256(of url: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Downloads, verifies and installs the model. A cancelled or failed download keeps resume data.
    /// `progress` receives bytes written and the expected total.
    public func install(
        _ model: LocalModel, configuration: URLSessionConfiguration? = nil,
        progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
    ) async throws {
        if isInstalled(model) { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if needsVerification(model) {
            do {
                try await verify(model)
                return
            } catch ProviderError.localModel(.damaged) {}
        }
        let free = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? Int64.max
        guard free > model.bytes + (512 << 20) else { throw ProviderError.localModel(.diskSpace) }

        let staged = partial(for: model)
        let resumeFile = resume(for: model)
        let download = LocalModelDownload(destination: staged, resumeFile: resumeFile, progress: progress)
        let resumeData = try? Data(contentsOf: resumeFile)
        try? FileManager.default.removeItem(at: resumeFile)
        try await download.run(url: model.url, resumeData: resumeData, configuration: configuration)

        guard size(of: staged) == model.bytes else {
            try? FileManager.default.removeItem(at: staged)
            throw ProviderError.localModel(.damaged)
        }
        guard try await Self.sha256(of: staged) == model.sha256 else {
            try? FileManager.default.removeItem(at: staged)
            throw ProviderError.localModel(.damaged)
        }
        var final = url(for: model)
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: staged, to: final)
        // A multi-gigabyte download belongs in neither Time Machine nor iCloud backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? final.setResourceValues(values)
        try Data(model.sha256.utf8).write(to: marker(for: model), options: .atomic)
    }
}

/// One download task with progress, resume data and cancellation.
final class LocalModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let resumeFile: URL
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    /// A result that arrived before the continuation existed, such as an immediate cancellation.
    private var early: Result<Void, Error>?
    private var moved: Result<Void, Error>?

    init(destination: URL, resumeFile: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.resumeFile = resumeFile
        self.progress = progress
    }

    func run(url: URL, resumeData: Data?, configuration provided: URLSessionConfiguration?) async throws {
        let configuration = provided ?? URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        configuration.httpAdditionalHeaders = ["User-Agent": "HTTPClient/1.0", "Accept-Language": "*"]
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let early = lock.withLock {
                    if early == nil { self.continuation = continuation }
                    return early
                }
                if let early { continuation.resume(with: early); return }
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            task.cancel { [resumeFile] data in
                if let data { try? data.write(to: resumeFile, options: .atomic) }
            }
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        let continuation = lock.withLock {
            defer { self.continuation = nil }
            if self.continuation == nil, early == nil { early = result }
            return self.continuation
        }
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file disappears when this method returns, so move it now.
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let result: Result<Void, Error>
        if (200..<300).contains(status) {
            result = Result {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
            }
        } else {
            result = .failure(ProviderError.localModel(.downloadFailed))
        }
        lock.withLock { moved = result }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            if let data { try? data.write(to: resumeFile, options: .atomic) }
            if (error as? URLError)?.code == .cancelled { finish(.failure(CancellationError())); return }
            finish(.failure(ProviderError.localModel(.downloadFailed)))
            return
        }
        finish(lock.withLock { moved } ?? .failure(ProviderError.localModel(.downloadFailed)))
    }
}
