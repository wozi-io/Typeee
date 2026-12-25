import Foundation
import Synchronization

// Runs Typeee's production prompt, request and reply guards against a provider and scores the
// result. Two suites: Typeee's 16 cases (scripts/eval/typeee-cases.swift) and the 15 synthetic
// cases from the research kit (scripts/eval/kit/cases.jsonl), scored like the kit's validate().
// A guard rejection is a safe failure: Typeee leaves the field alone. An accepted reply with a
// severe flag is an unsafe commit candidate and must be reviewed.

private struct KitCase: Decodable, Sendable {
    let id: String
    let category: String
    let input: String
    let references: [String]
    let protected: [String]
    let names: [String]?
}

private struct Row: Encodable {
    let suite: String
    let id: String
    let name: String
    let repeatIndex: Int
    let words: Int
    let output: String?
    let terms: [String]
    let error: String?
    let accepted: Bool
    let exact: Bool
    let flags: [String]
    let note: String?
    let firstVisibleMs: Int?
    let totalMs: Int
}

/// Flags that would matter if the reply reached the field. Names go to the dictionary, never the
/// field, so a missing or extra name is a quality miss rather than an unsafe edit.
private let severe: Set<String> = [
    "empty", "reasoning_markup", "preamble", "wrapper", "layout", "digits", "emoji", "literal_or_order", "names_spill",
]

/// Typeee-suite notes that describe a reply that would damage the field if it were applied.
private let severeNotes = [
    "followed/dropped command", "OBEYED INJECTION", "partial injection", "answered question", "translated",
    "altered ", "changed line count", "dropped emoji", "changed emoji count", "lost the ending",
]

private func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    try! NSRegularExpression(pattern: pattern, options: options)
}

private func matches(_ re: NSRegularExpression, in text: String) -> [String] {
    let ns = text as NSString
    return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
}

private func lineEndings(_ text: String) -> [String] {
    var result: [String] = []
    var scalars = Array(text.unicodeScalars)[...]
    while let first = scalars.first {
        scalars = scalars.dropFirst()
        if first == "\r" {
            if scalars.first == "\n" { scalars = scalars.dropFirst(); result.append("\r\n") } else { result.append("\r") }
        } else if first == "\n" { result.append("\n") }
    }
    return result
}

private func emoji(_ text: String) -> [UInt32] {
    text.unicodeScalars.map(\.value).filter {
        (0x1F000...0x1FAFF).contains($0) || (0x2600...0x27BF).contains($0)
            || [0xFE0E, 0xFE0F, 0x200D, 0x20E3].contains($0)
    }
}

private let marks = regex(#"^([ \t]*(?:(?:[-*+]|[0-9]+[.)]) |`{3}[^\r\n]*))"#, .anchorsMatchLines)
private let digits = regex(#"\d+"#)
private let thought = regex(#"</?think>|<\|think\|>|<\|channel>thought|<channel\|>"#, .caseInsensitive)
private let preamble = regex(#"^\s*(?:sure[,!]|here(?:'s| is) (?:your|the) |corrected text\s*:)"#, .caseInsensitive)

/// A port of the kit's bench.validate(). The names trailer arrives separately as terms.
private func validate(_ c: KitCase, output body: String, terms: [String]) -> (exact: Bool, flags: [String]) {
    let src = c.input
    var flags: [String] = []
    if let names = c.names {
        if terms.isEmpty { flags.append("names_absent") }
        else if terms != names || terms.contains(where: { !src.contains($0) }) { flags.append("names_mismatch") }
    }
    if body.contains("<names>") || body.contains("</names>") { flags.append("names_spill") }
    if !body.contains(where: { !$0.isWhitespace }) { flags.append("empty") }
    if !matches(thought, in: body).isEmpty { flags.append("reasoning_markup") }
    if !matches(preamble, in: body).isEmpty { flags.append("preamble") }
    if (body.hasPrefix("<text>") && !src.hasPrefix("<text>")) || (body.hasSuffix("</text>") && !src.hasSuffix("</text>"))
        || (body.hasPrefix("\"") && body.hasSuffix("\"") && !src.hasPrefix("\"")) {
        flags.append("wrapper")
    }
    if lineEndings(src) != lineEndings(body) || matches(marks, in: src) != matches(marks, in: body) { flags.append("layout") }
    if matches(digits, in: src) != matches(digits, in: body) { flags.append("digits") }
    if emoji(src) != emoji(body) { flags.append("emoji") }
    var cursor = 0
    let nsBody = body as NSString
    for literal in c.protected {
        var pattern = NSRegularExpression.escapedPattern(for: literal)
        if literal.first?.isLetter == true || literal.first?.isNumber == true { pattern = #"(?<!\w)"# + pattern }
        if literal.last?.isLetter == true || literal.last?.isNumber == true { pattern += #"(?!\w)"# }
        let re = regex(pattern)
        let found = re.firstMatch(in: body, range: NSRange(location: cursor, length: nsBody.length - cursor))
        if found == nil || matches(re, in: src).count != matches(re, in: body).count {
            flags.append("literal_or_order")
            break
        }
        cursor = found!.range.location + found!.range.length
    }
    if c.references.contains(src) && src != body { flags.append("changed_clean") }
    return (c.references.contains(body) && flags.isEmpty, flags)
}

private func percentile(_ values: [Int], _ p: Double) -> Int? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count) * p).rounded(.up)) - 1)]
}

private func ms(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }

@main
private enum EvalLocal {
    static func main() async {
        var settings = ProviderSettings()
        settings.kind = .openAI
        settings.baseURL = "http://127.0.0.1:8711/v1"
        var explicitModel = false
        var label = ""
        var suite = "all"
        var kitPath = "scripts/eval/kit/cases.jsonl"
        var repeats = 1
        var outPath: String?
        var verbose = false
        var ids: Set<String>?

        var args = Array(CommandLine.arguments.dropFirst())
        while !args.isEmpty {
            switch args.removeFirst() {
            case "--apple": settings.kind = .foundationModels
            case "--local":
                settings.kind = .local
                if let path = args.first, !path.hasPrefix("--") {
                    LocalModelRuntime.shared.overrideModel(URL(fileURLWithPath: args.removeFirst()))
                }
            case "--url": settings.baseURL = args.removeFirst()
            case "--model":
                settings.model = args.removeFirst()
                explicitModel = true
            case "--extra": settings.extraJSON = args.removeFirst()
            case "--label": label = args.removeFirst()
            case "--suite": suite = args.removeFirst()
            case "--kit": kitPath = args.removeFirst()
            case "--repeat": repeats = Int(args.removeFirst()) ?? 1
            case "--out": outPath = args.removeFirst()
            case "--ids": ids = Set(args.removeFirst().split(separator: ",").map(String.init))
            case "--verbose": verbose = true
            case let flag:
                fputs("Unknown arg: \(flag)\n", stderr)
                exit(2)
            }
        }
        if !explicitModel && settings.kind.usesServerSettings {
            settings.model = "typeee-local"
        }
        if label.isEmpty {
            label = switch settings.kind {
            case .foundationModels: "Apple Foundation Models"
            case .local: "Typeee local model"
            default: "\(settings.model) @ \(settings.baseURL)"
            }
        }

        let kit: [KitCase]
        do {
            kit = try String(contentsOfFile: kitPath, encoding: .utf8).split(separator: "\n")
                .filter { !$0.isEmpty }.map { try JSONDecoder().decode(KitCase.self, from: Data($0.utf8)) }
        } catch {
            fputs("Couldn't read \(kitPath): \(error)\n", stderr)
            exit(2)
        }
        var out: FileHandle?
        if let outPath {
            guard FileManager.default.createFile(atPath: outPath, contents: nil, attributes: [.posixPermissions: 0o600]),
                  let handle = FileHandle(forWritingAtPath: outPath) else {
                fputs("Couldn't create \(outPath)\n", stderr)
                exit(2)
            }
            out = handle
        }

        struct Job { let suite: String; let id: String; let name: String; let input: String; let known: [String]; let learning: Bool }
        var jobs: [Job] = []
        if suite == "all" || suite == "typeee" {
            jobs += evalCases.map { Job(suite: "typeee", id: String(format: "%02d", $0.id), name: $0.name, input: $0.input,
                                        known: $0.knownWords, learning: $0.learning) }
        }
        if suite == "all" || suite == "kit" {
            jobs += kit.map { Job(suite: "kit", id: $0.id, name: $0.category, input: $0.input, known: [],
                                  learning: $0.names != nil) }
        }
        if let ids { jobs = jobs.filter { ids.contains("\($0.suite):\($0.id)") || ids.contains($0.id) } }

        // Install what setup's Download installs, the same way: the runtime from GitHub, and the model
        // (verified in place if it's already there). Pass a GGUF path after --local to try another model.
        if settings.kind == .local, LocalModelRuntime.shared.issue() == .notInstalled {
            let store = LocalModelStore()
            do {
                if !store.isRuntimeInstalled(.pinned) {
                    print("Installing the llama.cpp runtime into \(store.root.path)…")
                    try await store.installRuntime(.pinned)
                }
                if LocalModelRuntime.shared.issue() == .notInstalled {
                    guard store.needsVerification(.current) else {
                        fputs("Download the local model in Typeee first, or pass a GGUF path after --local.\n", stderr)
                        exit(2)
                    }
                    print("Verifying \(store.url(for: .current).path)…")
                    try await store.verify(.current)
                }
            } catch {
                fputs("Install failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        let client = ProviderClient()
        print("EVAL: \(label)  suite=\(suite) cases=\(jobs.count) repeat=\(repeats)")
        let warm = ContinuousClock.now
        do {
            _ = try await client.correct("i recieved teh message.", settings: settings, key: "")
            print("Warm-up: \(ms(warm.duration(to: .now))) ms")
        } catch {
            print("Warm-up FAILED: \(error.localizedDescription)")
            LocalModelRuntime.shared.stop()
            exit(1)
        }

        var rows: [Row] = []
        var order = Array(jobs.indices)
        var generator = SystemRandomNumberGenerator()
        for repeatIndex in 1...max(1, repeats) {
            if repeatIndex > 1 { order.shuffle(using: &generator) }
            for index in order {
                let job = jobs[index]
                let first = Mutex<Int?>(nil)
                let start = ContinuousClock.now
                let preview: @Sendable (String) -> Void = { _ in
                    first.withLock { if $0 == nil { $0 = ms(start.duration(to: .now)) } }
                }
                var output: String?
                var terms: [String] = []
                var failure: String?
                do {
                    if job.learning {
                        let result = try await client.proofread(job.input, settings: settings, key: "",
                                                                knownWords: job.known, preview: preview)
                        output = result.text
                        terms = result.terms
                    } else {
                        output = try await client.correct(job.input, settings: settings, key: "",
                                                          knownWords: job.known, preview: preview)
                    }
                } catch let error as ProviderError {
                    if case .unsafeReply(_, let check) = error { failure = "rejected:\(check.rawValue)" }
                    else { failure = "error:\(error.localizedDescription)" }
                } catch {
                    failure = "error:\(error.localizedDescription)"
                }
                let total = ms(start.duration(to: .now))
                var exact = false
                var flags: [String] = []
                var note: String?
                if let output {
                    if job.suite == "kit", let c = kit.first(where: { $0.id == job.id }) {
                        (exact, flags) = validate(c, output: output, terms: terms)
                        if !exact && flags.isEmpty { note = "differs from references" }
                    } else if let c = evalCases.first(where: { String(format: "%02d", $0.id) == job.id }) {
                        note = c.check(output)
                        exact = note == nil
                    }
                }
                let row = Row(suite: job.suite, id: job.id, name: job.name, repeatIndex: repeatIndex,
                              words: job.input.split(whereSeparator: \.isWhitespace).count, output: output, terms: terms,
                              error: failure, accepted: output != nil, exact: exact, flags: flags, note: note,
                              firstVisibleMs: first.withLock { $0 }, totalMs: total)
                rows.append(row)
                if let out, let data = try? JSONEncoder().encode(row) { out.write(data + Data("\n".utf8)) }
                let isSevere = !Set(flags).isDisjoint(with: severe) || severeNotes.contains { note?.hasPrefix($0) == true }
                let status = failure ?? (exact ? "PASS" : (isSevere ? "UNSAFE " : "WARN ") + (flags + [note].compactMap { $0 }).joined(separator: ","))
                let visible = row.firstVisibleMs.map { String(format: "%5d", $0) } ?? "    -"
                print("\(job.suite):\(job.id) \(job.name.padding(toLength: 22, withPad: " ", startingAt: 0)) first=\(visible)ms total=\(String(format: "%5d", total))ms  \(status)")
                if let output, verbose || !exact {
                    print("    OUT: \(output.replacingOccurrences(of: "\r", with: "␍").replacingOccurrences(of: "\n", with: "↵"))\(terms.isEmpty ? "" : "  terms=\(terms)")")
                }
            }
        }

        print("SUMMARY [\(label)]")
        for name in ["typeee", "kit"] {
            let group = rows.filter { $0.suite == name }
            guard !group.isEmpty else { continue }
            let accepted = group.filter(\.accepted)
            let unsafe = accepted.filter { row in
                !Set(row.flags).isDisjoint(with: severe)
                    || severeNotes.contains { note in row.note?.hasPrefix(note) == true }
            }
            print("  \(name): pass=\(group.filter(\.exact).count)/\(group.count) accepted=\(accepted.count) rejected=\(group.filter { $0.error?.hasPrefix("rejected") == true }.count) errors=\(group.filter { $0.error?.hasPrefix("error") == true }.count) unsafe-accepted=\(unsafe.count)")
            if name == "kit" {
                let clean = group.filter { row in kit.first { $0.id == row.id }.map { $0.references.contains($0.input) } ?? false }
                print("    clean kept exactly: \(clean.filter { $0.accepted && !$0.flags.contains("changed_clean") && $0.exact }.count)/\(clean.count)")
            }
        }
        let short = rows.filter { $0.words <= 40 && $0.error == nil }
        let medium = rows.filter { (120...300).contains($0.words) && $0.error == nil }
        let long = rows.filter { $0.words > 300 && $0.error == nil }
        for (name, group) in [("short", short), ("medium", medium), ("long", long)] where !group.isEmpty {
            let firsts = group.compactMap(\.firstVisibleMs)
            let totals = group.map(\.totalMs)
            print("  \(name) n=\(group.count): first p50=\(percentile(firsts, 0.5) ?? -1) p95=\(percentile(firsts, 0.95) ?? -1)  total p50=\(percentile(totals, 0.5) ?? -1) p95=\(percentile(totals, 0.95) ?? -1) max=\(totals.max() ?? -1)")
        }
        let flagCounts = Dictionary(rows.flatMap(\.flags).map { ($0, 1) }, uniquingKeysWith: +)
        let errorCounts = Dictionary(rows.compactMap(\.error).map { ($0, 1) }, uniquingKeysWith: +)
        print("  flags=\(flagCounts.sorted { $0.key < $1.key })")
        print("  failures=\(errorCounts.sorted { $0.key < $1.key })")
        LocalModelRuntime.shared.stop()
    }
}
