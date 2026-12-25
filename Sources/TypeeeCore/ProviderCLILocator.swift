import Darwin
import Foundation

/// Finds command-line tools where the user's Terminal would. Apps opened from Finder inherit a
/// minimal PATH, so the login shell is the only reliable source for nvm, npm prefixes and so on.
actor CLILocator {
    static let shared = CLILocator()

    private let shell: URL
    private let inherited: String
    private let home: String
    private let timeout: Duration
    private var paths: [String]?
    private var lookup: Task<[String], Never>?

    init(shell: URL = CLILocator.loginShell,
         inherited: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
         home: String = FileManager.default.homeDirectoryForCurrentUser.path,
         timeout: Duration = .seconds(5)) {
        self.shell = shell
        self.inherited = inherited
        self.home = home
        self.timeout = timeout
    }

    /// The returned paths also let a script-based CLI find its runtime, such as Node.
    func find(_ cli: ProviderCLI) async -> (executable: URL, paths: [String])? {
        if let paths, let executable = cli.find(in: paths) { return (executable, paths) }
        // The CLI may have been installed since the last lookup, so a miss always asks again.
        let paths = await refresh()
        return cli.find(in: paths).map { ($0, paths) }
    }

    func warm() async {
        if paths == nil { _ = await refresh() }
    }

    private func refresh() async -> [String] {
        if let lookup { return await lookup.value }
        let task = Task { [shell, inherited, home, timeout] in
            let path = await Self.shellPath(shell, inherited: inherited, timeout: timeout) ?? ""
            return ProviderCLI.searchPaths(path: path + ":" + inherited, home: home)
        }
        lookup = task
        let found = await task.value
        paths = found
        lookup = nil
        return found
    }

    private static var loginShell: URL {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell, shell.pointee != 0 else {
            return URL(filePath: "/bin/zsh")
        }
        return URL(filePath: String(cString: shell))
    }

    /// Startup files can print anything, so only the text between the markers counts.
    static func shellPath(_ shell: URL, inherited: String, timeout: Duration) async -> String? {
        let start = "__TYPEEE_PATH__\n", end = "\n__TYPEEE_END__"
        // printenv gives the same colon-separated value in every shell, including fish.
        let command = "/bin/echo __TYPEEE_PATH__; /usr/bin/printenv PATH; /bin/echo __TYPEEE_END__"
        // Many installers only edit the interactive startup file. csh and tcsh reject -l with -c.
        let flags = ["csh", "tcsh"].contains(shell.lastPathComponent) ? ["-i", "-c"] : ["-i", "-l", "-c"]
        var environment = CLIProcess.baseEnvironment
        environment["PATH"] = inherited.isEmpty ? "/usr/bin:/bin:/usr/sbin:/sbin" : inherited
        environment["SHELL"] = shell.path
        environment["TERM"] = "xterm-256color"
        // Stop at the marker. A helper started by the shell can hold its output open indefinitely.
        let result = try? await CLIProcess.launch(
            shell, arguments: flags + [command], environment: environment, deadline: .now + timeout,
            failure: .network, finished: { $0.range(of: Data(end.utf8)) != nil }
        )
        guard let result else { return nil }
        let output = String(decoding: result.output, as: UTF8.self)
        guard let opening = output.range(of: start),
              let closing = output.range(of: end, range: opening.upperBound..<output.endIndex) else { return nil }
        return String(output[opening.upperBound..<closing.lowerBound])
    }
}
