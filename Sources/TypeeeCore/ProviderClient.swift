import Foundation

/// The response guard that turned a reply away. The debug log names it so a run of
/// rejections can be traced to one check.
public enum UnsafeCheck: String, Sendable {
    /// The reply is less than half or more than twice the original's length.
    case length
    /// On-device replies must keep the original's emoji and line breaks.
    case layout
    /// Links, addresses, @mentions, number values and attachments must survive in order.
    case tokens
    /// The reply drops or adds an attachment, such as an image or a tag.
    case attachments
    /// A literal star or footnote marker changed, or a teaching marker came back.
    case stars
    /// A word marked for the dictionary didn't survive.
    case dictionary
    /// A fenced block, inline code or tag changed, moved, disappeared or appeared.
    case code
    /// Most of a non-Latin script disappeared, as when a model translates a Chinese clause to English.
    case script
    /// Too many of the original's words are missing, as when a model obeys a request in the text and
    /// drops it.
    case words
    /// A name was swapped for another, or a word typed in capitals lost them.
    case names
}

public enum ProviderError: LocalizedError, Equatable, Sendable {
    case invalidURL, invalidRegion, invalidModel, missingKey, invalidKey, invalidExtraJSON, instructionsTooLong
    case keyExpired, keyFileUnreadable, keyNotInFile(String)
    case emptyText, tooLong(Int)
    case offline, timeout, unauthorized, noCredit, rateLimited, unknownModel, badRequest, server(Int)
    case unusableReply, unsafeReply(String, UnsafeCheck), redirect, network
    case onDevice(AppleModelIssue)
    case localModel(LocalModelIssue)
    case cliMissing(ProviderCLI), cliFailed(ProviderCLI), cliSignIn(ProviderCLI)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter an HTTPS base URL without credentials or a query."
        case .invalidRegion: "Enter a valid AWS region, such as us-east-1."
        case .invalidModel: "Enter a valid model ID."
        case .missingKey: "Enter your API key."
        case .invalidKey: "Check your API key for spaces or invalid characters."
        case .keyExpired: "Your Bedrock key has expired."
        case .keyFileUnreadable: "Couldn’t read your key file."
        case .keyNotInFile(let region): "Your key file has no short-term key for \(region)."
        case .invalidExtraJSON: "Extra request options must be a JSON object without credentials or reserved fields."
        case .instructionsTooLong: "Keep instructions under 2,001 characters."
        case .emptyText: "Nothing to fix."
        case .tooLong(let count): "Too long (\(count.formatted()) characters, limit 4,000). Select a smaller part."
        case .offline: "No internet connection. Nothing was changed."
        case .timeout: "Timed out. Nothing was changed."
        case .unauthorized: "The API key was rejected."
        case .noCredit: "The provider says you’re out of credit."
        case .rateLimited: "Rate limited. Try again in a moment."
        case .unknownModel: "That model isn’t available with this key."
        case .badRequest: "The provider rejected the request. Check the model and extra request options."
        case .server(let code): "Provider error (\(code)). Nothing was changed."
        case .unusableReply: "The reply was unusable. Nothing was changed."
        case .unsafeReply: "The result looked wrong, so it wasn’t applied."
        case .redirect: "The provider redirected the request. Check the base URL."
        case .network: "Couldn’t reach the provider. Check your connection and settings."
        case .onDevice(let issue): issue.rawValue
        case .localModel(let issue): issue.rawValue
        case .cliMissing(let cli): "Couldn’t find \(cli.name) on your shell’s PATH. Install it, then run \(cli.loginCommand) in Terminal."
        case .cliSignIn(let cli): "Sign in with \(cli.loginCommand) in Terminal, then try again."
        case .cliFailed(let cli): "\(cli.name) failed. Check the model, sign-in and CLI version in Terminal."
        }
    }

    static func http(_ code: Int) -> Self {
        switch code {
        case 300..<400: .redirect
        case 400, 422: .badRequest
        case 401, 403: .unauthorized
        case 402: .noCredit
        case 404: .unknownModel
        case 408, 504: .timeout
        case 429: .rateLimited
        default: .server(code)
        }
    }
}

public struct ProviderClient: Sendable {
    private enum Reply: Sendable {
        case data(Data, Int)
        case content(String)
    }

    private let send: @Sendable (URLRequest, ProviderKind, ProviderStream.Preview?) async throws -> Reply
    private let apple: AppleProofreader
    private let cli: CLIProofreader
    private let localServer: @Sendable (LocalModel?) async throws -> LocalServer

    public static var appleModelIssue: AppleModelIssue? { AppleProofreader.issue }

    public init() {
        apple = AppleProofreader()
        cli = CLIProofreader()
        localServer = { try await LocalModelRuntime.shared.endpoint(model: $0) }
        send = { request, kind, preview in
            // A local model can be loading or streaming a long passage well past 15 seconds.
            let session = kind == .local ? LocalModelRuntime.loopback : Self.session
            if let preview {
                // URLSession restarts a request's timeout with every byte, so check the total here.
                let deadline = ContinuousClock.now + .seconds(request.timeoutInterval)
                let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
                defer { bytes.task.cancel() }
                guard let http = response as? HTTPURLResponse else { throw ProviderError.network }
                var parser = try ProviderStream(status: http.statusCode, kind: kind, preview: preview)
                for try await byte in bytes {
                    guard ContinuousClock.now < deadline else { throw ProviderError.timeout }
                    try parser.append(byte)
                }
                return .content(try parser.finish())
            }
            let (data, response) = try await session.data(for: request, delegate: NoRedirects())
            guard let http = response as? HTTPURLResponse else { throw ProviderError.network }
            return .data(data, http.statusCode)
        }
    }

    init(apple: AppleProofreader = AppleProofreader(), cli: CLIProofreader = CLIProofreader(),
         localServer: @escaping @Sendable () async throws -> LocalServer = {
             LocalServer(url: URL(string: "http://127.0.0.1:9/v1")!, key: "test")
         },
         send: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) {
        self.init(apple: apple, cli: cli, localServerForModel: { _ in try await localServer() }, send: send)
    }

    init(apple: AppleProofreader = AppleProofreader(), cli: CLIProofreader = CLIProofreader(),
         localServerForModel: @escaping @Sendable (LocalModel?) async throws -> LocalServer,
         send: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) {
        self.apple = apple
        self.cli = cli
        self.localServer = localServerForModel
        self.send = { request, kind, preview in
            let (body, status) = try await send(request)
            guard let preview else { return .data(body, status) }
            var parser = try ProviderStream(status: status, kind: kind, preview: preview)
            for byte in body { try parser.append(byte) }
            return .content(try parser.finish())
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    /// Loads the on-device model or finds the CLI. This never contacts a server or starts a CLI.
    public func prewarm(settings: ProviderSettings, learning: Bool) {
        if settings.kind.cli != nil, cli.paths == nil { Task { await CLILocator.shared.warm() } }
        if settings.kind == .local {
            let requested = settings.model.isEmpty ? nil : LocalModel.named(settings.model)
            LocalModelRuntime.shared.prewarm(rules: learning ? settings.learningPrompt : settings.prompt, model: requested)
            return
        }
        guard settings.kind == .foundationModels else { return }
        apple.prewarm(rules: learning ? settings.learningPrompt : settings.prompt)
    }

    public func correct(
        _ text: String, settings: ProviderSettings, key: String, knownWords: [String] = [],
        preview: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        try await perform(text, settings: settings, key: key, knownWords: knownWords,
                          learning: false, preview: preview).text
    }

    public func proofread(
        _ text: String, settings: ProviderSettings, key: String, knownWords: [String],
        preview: (@Sendable (String) -> Void)? = nil
    ) async throws -> (text: String, terms: [String]) {
        try await perform(text, settings: settings, key: key, knownWords: knownWords,
                          learning: true, preview: preview)
    }

    private func perform(
        _ text: String, settings: ProviderSettings, key: String, knownWords: [String], learning: Bool,
        preview: (@Sendable (String) -> Void)?
    ) async throws -> (text: String, terms: [String]) {
        try Task.checkCancellation()
        if !settings.kind.usesServerSettings { try settings.validate(key: key) }
        let input = try settings.input(text, knownWords: knownWords, learning: learning)
        if !settings.kind.usesServerSettings && settings.kind != .local {
            if let tool = settings.kind.cli {
                let content = try await cli.correct(input, with: tool, model: settings.model)
                try Task.checkCancellation()
                return try ProviderReply.validatedContent(content, original: text, tag: input.tag, learning: learning)
            }
            return try await apple.correct(input, preview: preview)
        }
        do {
            let request: URLRequest
            let streaming: Bool
            if settings.kind == .local {
                let requested = settings.model.isEmpty ? nil : LocalModel.named(settings.model)
                let server = try await localServer(requested)
                request = try settings.localRequest(input, server: server, model: requested ?? .current, stream: preview != nil)
                streaming = preview != nil
            } else {
                (request, streaming) = try settings.preparedRequest(input, key: key, stream: preview != nil)
            }
            let response = try await send(request, settings.kind, streaming ? preview : nil)
            try Task.checkCancellation()
            // A 4B model can join lines like Apple's on-device model does. Guard layout the same way.
            let layout = settings.kind == .local
            switch response {
            case .data(let body, let status):
                return try ProviderReply.parse(
                    body, status: status, kind: settings.kind, original: text, tag: input.tag, learning: learning,
                    preserveLayout: layout, namesOptional: layout
                )
            case .content(let content):
                return try ProviderReply.validatedContent(content, original: text, tag: input.tag, learning: learning,
                                                          preserveLayout: layout, namesOptional: layout)
            }
        } catch let error as ProviderError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut where settings.kind == .local: throw ProviderError.timeout
            // A loopback request never needs the internet. A failure means the server stopped.
            case _ where settings.kind == .local: throw ProviderError.localModel(.failedToStart)
            case .notConnectedToInternet, .networkConnectionLost: throw ProviderError.offline
            case .timedOut: throw ProviderError.timeout
            default: throw ProviderError.network
            }
        } catch {
            throw ProviderError.network
        }
    }
}
