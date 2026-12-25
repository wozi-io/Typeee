import Foundation

public enum ProviderCLI: String, Sendable {
    case codex, claude

    public var name: String { self == .codex ? "Codex CLI" : "Claude Code" }
    public var loginCommand: String { self == .codex ? "codex login" : "claude auth login" }

    /// Runs the login shell the first time and after a miss, so never call this for other providers.
    public func locate() async -> URL? { await CLILocator.shared.find(self)?.executable }

    // The defaults cover a shell that fails to start, and installs reached through an alias
    // instead of PATH, such as ~/.claude/local.
    static func searchPaths(path: String, home: String) -> [String] {
        let listed = path.split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
        let personal = ["/.local/bin", "/.claude/local", "/.npm-global/bin", "/.bun/bin", "/.volta/bin"]
        let defaults = personal.map { home + $0 } + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        var seen = Set<String>()
        return (listed + defaults).filter { seen.insert($0).inserted }
    }

    func find(in paths: [String]) -> URL? {
        for directory in paths {
            let url = URL(filePath: directory, directoryHint: .isDirectory).appending(component: rawValue)
            if FileManager.default.isExecutableFile(atPath: url.path),
               (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return url
            }
        }
        return nil
    }

    static func validModel(_ id: String) -> Bool {
        id.utf8.count <= 256 && id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._:\/\[\]-]*/) != nil
    }

    // These suggestions are local. Only the provider test establishes access to a model.
    public func suggestedModels() async -> [String] {
        if self == .claude { return ["haiku", "sonnet", "opus", "fable"] }
        guard let result = try? await CLIProcess.run(self, arguments: ["debug", "models", "--bundled"],
                                                     timeout: .seconds(3)), result.status == 0 else { return [] }
        return Self.modelIDs(in: result.output)
    }

    static func modelIDs(in catalog: Data) -> [String] {
        struct Catalog: Decodable {
            struct Model: Decodable { let slug: String; let visibility: String }
            let models: [Model]
        }
        guard let list = try? JSONDecoder().decode(Catalog.self, from: catalog) else { return [] }
        var seen = Set<String>()
        return list.models.compactMap {
            guard $0.visibility == "list", validModel($0.slug), seen.insert($0.slug).inserted else { return nil }
            return $0.slug
        }
    }

    func arguments(model: String) -> [String] {
        let selection = model.isEmpty ? [] : ["--model", model]
        switch self {
        case .codex:
            return [
                "exec", "--json", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only",
                "--ignore-user-config", "--ignore-rules", "--disable", "shell_tool", "--disable", "hooks",
                "--disable", "plugins", "--disable", "apps", "--disable", "multi_agent_v2",
                "--disable", "image_generation", "--disable", "view_image",
                "--disable", "browser_use", "--disable", "computer_use",
                "-c", "web_search=\"disabled\"", "-c", "project_doc_max_bytes=0",
                "-c", "skills.include_instructions=false",
            ] + selection + ["-"]
        case .claude:
            return [
                "--print", "--output-format", "json", "--no-session-persistence", "--safe-mode",
                "--disable-slash-commands", "--strict-mcp-config", "--disallowedTools", "mcp__*",
                "--tools", "", "--permission-mode", "dontAsk",
                "--system-prompt", "Proofread the supplied passage only. Follow the proofreading rules before it.",
            ] + selection
        }
    }

    func completion(_ result: CLIProcess.Result) throws -> String {
        guard result.status == 0 else { throw failure(result) }
        switch self {
        case .codex:
            var answer: String?
            var completed = false
            for line in result.output.split(separator: 10) {
                guard !completed, let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let type = event["type"] as? String else { throw ProviderError.unusableReply }
                switch type {
                case "thread.started", "turn.started": break
                case "item.started", "item.completed":
                    guard let item = event["item"] as? [String: Any],
                          let kind = item["type"] as? String,
                          kind == "agent_message" || kind == "reasoning" else { throw ProviderError.unusableReply }
                    if type == "item.completed", kind == "agent_message" {
                        guard answer == nil, let text = item["text"] as? String else { throw ProviderError.unusableReply }
                        answer = text
                    }
                case "turn.completed": completed = true
                case "error", "turn.failed": throw failure(result)
                default: throw ProviderError.unusableReply
                }
            }
            guard completed, let answer else { throw ProviderError.unusableReply }
            return answer
        case .claude:
            guard let body = try? JSONSerialization.jsonObject(with: result.output) as? [String: Any],
                  body["type"] as? String == "result", body["subtype"] as? String == "success",
                  body["is_error"] as? Bool == false else { throw failure(result) }
            guard body["stop_reason"] as? String == "end_turn", let answer = body["result"] as? String else {
                throw ProviderError.unusableReply
            }
            return answer
        }
    }

    private func failure(_ result: CLIProcess.Result) -> ProviderError {
        // Both streams can include the original passage and credentials. Never display or log them.
        let message = String(decoding: result.errors + result.output, as: UTF8.self).lowercased()
        if ["not logged in", "sign in", "unauthorized", "authentication_error", "please log in",
            "codex login", "/login", "401 unauthorized", "login expired"].contains(where: message.contains) {
            return .cliSignIn(self)
        }
        if message.contains("rate_limit") || message.contains("usage limit") { return .rateLimited }
        return .cliFailed(self)
    }
}

struct CLIProofreader: Sendable {
    var paths: [String]?
    var timeout = ProviderKind.claudeCode.replyTimeout

    func correct(_ input: ProofreadingInput, with cli: ProviderCLI, model: String) async throws -> String {
        let prompt = input.rules + "\n\n" + input.content
        let result = try await CLIProcess.run(cli, paths: paths, arguments: cli.arguments(model: model),
                                              input: Data(prompt.utf8), timeout: timeout)
        return try cli.completion(result)
    }
}
