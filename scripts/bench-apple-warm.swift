// Prototype benchmark: how should Typeee keep Apple's on-device model warm?
// Built by scripts/bench-apple-warm.sh together with the TypeeeCore provider sources, so every
// request uses the shipping prompt. All text is synthetic. Nothing leaves this Mac.
//
// Phases:
//   probe       Watch the inference service's memory to time how long macOS keeps the model
//               loaded after a fix and after a bare prewarm(). No timing guesswork.
//   decay       Warm fix, wait G seconds, then a plain fix. Latency as a function of idle time.
//   strategies  From a cold model, compare the shipping first-tap prewarm with option 1
//               (keep-alive while typing), option 2 (reuse the prewarmed session), both, and holding
//               a session without further prewarms.
//   cost        CPU spent by the system's model processes per prewarm() on an already loaded model,
//               and the memory a warm model holds.
import Foundation
import FoundationModels

@Generable
private struct BenchCorrection {
    @Guide(description: "The corrected text without the input delimiters. Keep every emoji and blank line.")
    let correctedText: String
}

private let samples = [
    "teh meeting is moved to thursday, can you let evryone know",
    "i dont think we shoud ship this befor the review is done",
    "Thanks for you're help yesterday, the demo went realy well and the client was happy.",
    "We recieved the files this morning. Ill go thru them tonite and send notes tommorow.",
]

// MARK: - Configuration

private struct Config {
    var phases: [String] = ["probe", "decay", "strategies", "cost"]
    var rounds = 3
    var tapGap = 0.3
    var idleBeforeTap = 1.0
    var keepIntervals: [Double] = [2, 4, 8]
    var keepSpan = 20.0
    var gaps: [Double] = [1, 2, 4, 6, 8, 12, 20, 40]
    var coldIdle = 30.0
    var waitQuiet = 0.0
    var maxProbe = 180.0
    var pauseWhile: [String] = ["Typeee.app/Contents/MacOS/Typeee"]
    var csv = FileManager.default.temporaryDirectory
        .appendingPathComponent("typeee-warm-\(Int(Date().timeIntervalSince1970)).csv").path
    var seed: UInt64 = UInt64(Date().timeIntervalSince1970)
    var learning = false
    var only: [String] = []

    static func parse(_ args: [String]) -> Config {
        var c = Config()
        var i = 0
        func next() -> String {
            i += 1
            guard i < args.count else { fail("Missing value for \(args[i - 1])") }
            return args[i]
        }
        func list(_ s: String) -> [Double] { s.split(separator: ",").compactMap { Double($0) } }
        while i < args.count {
            switch args[i] {
            case "--quick":
                c.rounds = 2; c.keepIntervals = [4]; c.keepSpan = 15; c.gaps = [2, 5, 8, 20]
            case "--phases": c.phases = next().split(separator: ",").map(String.init)
            case "--rounds": c.rounds = Int(next()) ?? c.rounds
            case "--tap-gap": c.tapGap = Double(next()) ?? c.tapGap
            case "--idle": c.idleBeforeTap = Double(next()) ?? c.idleBeforeTap
            case "--keep": c.keepIntervals = list(next())
            case "--keep-span": c.keepSpan = Double(next()) ?? c.keepSpan
            case "--gaps": c.gaps = list(next())
            case "--cold": c.coldIdle = Double(next()) ?? c.coldIdle
            case "--wait-quiet": c.waitQuiet = Double(next()) ?? c.waitQuiet
            case "--pause-while": c.pauseWhile.append(next())
            case "--csv": c.csv = next()
            case "--seed": c.seed = UInt64(next()) ?? c.seed
            case "--learning": c.learning = true
            case "--only": c.only = next().split(separator: ",").map(String.init)
            case "-h", "--help":
                print("""
                bench-apple-warm.sh [--quick] [--phases probe,decay,strategies,cost] [--rounds N]
                  [--keep 2,4,8] [--keep-span S] [--tap-gap S] [--idle S] [--gaps 1,3,5,...]
                  [--cold IDLE-SECONDS] [--wait-quiet SECONDS] [--pause-while PATH-SUBSTRING]... [--csv PATH] [--seed N]
                  [--only "cold,tap (shipping),tap+reuse,keep 2s+reuse,..."]
                """)
                exit(0)
            default: fail("Unknown argument \(args[i])")
            }
            i += 1
        }
        return c
    }
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

// MARK: - System model processes

/// One `ps` sample of the processes that serve Foundation Models.
private struct ServiceSample {
    var rssMB = 0.0        // Largest inference service process. Drops when macOS unloads the model.
    var cpu = 0.0          // Total CPU seconds of every tracked model process.
    var busy = false       // A process from --pause-while is running.

    static let tracked = ["TGOnDeviceInferenceProviderService", "aned", "modelmanagerd"]

    static func take(pauseWhile: [String]) -> ServiceSample {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-A", "-o", "rss=,time=,comm="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        do { try ps.run() } catch { return ServiceSample() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        var sample = ServiceSample()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let rss = Double(parts[0]) else { continue }
            let path = String(parts[2])
            if pauseWhile.contains(where: { path.contains($0) }) { sample.busy = true }
            let name = path.split(separator: "/").last.map(String.init) ?? path
            guard tracked.contains(name) else { continue }
            sample.cpu += cpuSeconds(String(parts[1]))
            if name == "TGOnDeviceInferenceProviderService" { sample.rssMB = max(sample.rssMB, rss / 1024) }
        }
        return sample
    }

    private static func cpuSeconds(_ text: String) -> Double {
        // ps prints [[hh:]mm:]ss.ss, or dd-hh:mm:ss for long running processes.
        var total = 0.0
        var days = 0.0
        var rest = Substring(text)
        if let dash = rest.firstIndex(of: "-") {
            days = Double(rest[..<dash]) ?? 0
            rest = rest[rest.index(after: dash)...]
        }
        for part in rest.split(separator: ":") { total = total * 60 + (Double(part) ?? 0) }
        return days * 86_400 + total
    }
}

// MARK: - Bench

private func seconds(_ d: Duration) -> Double {
    Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

private func sleep(_ s: Double) async {
    try? await Task.sleep(for: .milliseconds(Int(s * 1000)))
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private struct Row {
    var phase: String
    var round: Int
    var strategy: String
    var param = ""
    var textID = 0
    var ttftMS: Double?
    var totalMS: Double?
    var rssStart: Double?
    var rssBeforeFix: Double?
    var coldWait: Double?
    var contaminated = false
    var ok = true
    var error = ""
    var value: Double?     // probe and cost phases

    static let header = "phase,round,strategy,param,text_id,ttft_ms,total_ms,rss_start_mb,rss_before_fix_mb,cold_wait_s,contaminated,ok,value,error"
    var csv: String {
        func f(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "" }
        return [phase, String(round), strategy, param, String(textID), f(ttftMS), f(totalMS), f(rssStart),
                f(rssBeforeFix), f(coldWait), String(contaminated), String(ok), f(value),
                error.replacingOccurrences(of: ",", with: ";")].joined(separator: ",")
    }
}

private enum Strategy: CustomStringConvertible {
    case cold                 // No prewarm at all.
    case tap                  // Shipping: throwaway session prewarms on the first tap, fix uses a new session.
    case tapReuse             // Option 2: the fix uses the session that prewarmed on the first tap.
    case tapReusePrefix       // Option 2b: as above, also prewarming the fixed start of the prompt.
    case keep(Double)         // Option 1: throwaway prewarms every K s while typing, plus the first tap.
    case keepReuse(Double)    // Options 1 + 2: one held session prewarmed every K s, then used for the fix.
    case hold                 // One prewarm, then hold the session for the typing span and use it.

    var description: String {
        switch self {
        case .cold: "cold"
        case .tap: "tap (shipping)"
        case .tapReuse: "tap+reuse"
        case .tapReusePrefix: "tap+reuse+prefix"
        case .keep(let k): "keep \(Int(k))s"
        case .keepReuse(let k): "keep \(Int(k))s+reuse"
        case .hold: "hold"
        }
    }
}

private final class Bench {
    let config: Config
    let settings: ProviderSettings
    var rows: [Row] = []
    var rng: SplitMix
    /// Last time this process asked the model for anything. Cold trials start this long after it.
    var lastActivity = ContinuousClock.now
    let out: FileHandle

    init(config: Config) throws {
        self.config = config
        var settings = ProviderSettings()
        settings.kind = .foundationModels
        self.settings = settings
        rng = SplitMix(state: config.seed)
        FileManager.default.createFile(atPath: config.csv, contents: Data((Row.header + "\n").utf8))
        guard let out = FileHandle(forWritingAtPath: config.csv) else { fail("Can't write \(config.csv)") }
        out.seekToEndOfFile()
        self.out = out
    }

    func sample() -> ServiceSample { ServiceSample.take(pauseWhile: config.pauseWhile) }

    func record(_ row: Row) {
        rows.append(row)
        out.write(Data((row.csv + "\n").utf8))
        var line = "  \(row.phase) r\(row.round) \(row.strategy)"
        if !row.param.isEmpty { line += " [\(row.param)]" }
        if let t = row.ttftMS { line += String(format: "  first %5.0f ms", t) }
        if let t = row.totalMS { line += String(format: "  done %5.0f ms", t) }
        if let v = row.value { line += String(format: "  value %.2f", v) }
        if let r = row.rssBeforeFix { line += String(format: "  rss %4.0f MB", r) }
        if row.contaminated { line += "  CONTAMINATED" }
        if !row.ok { line += "  ERROR \(row.error)" }
        print(line)
    }

    func input(_ id: Int) throws -> ProofreadingInput {
        try settings.input(samples[id % samples.count], knownWords: [], learning: config.learning)
    }

    func session(_ input: ProofreadingInput) -> LanguageModelSession {
        LanguageModelSession(model: SystemLanguageModel.default, instructions: input.rules)
    }

    func prewarm(_ session: LanguageModelSession, prefix: Prompt? = nil) {
        lastActivity = .now
        session.prewarm(promptPrefix: prefix)
    }

    /// Times one fix the way ProviderApple streams it. Pass a session to reuse it; otherwise creating
    /// the session is part of the measured time, as it is in the app.
    func fix(_ input: ProofreadingInput, using existing: LanguageModelSession? = nil)
        async -> (ttft: Double?, total: Double?, error: String?) {
        let start = ContinuousClock.now
        defer { lastActivity = .now }
        let session = existing ?? session(input)
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        var first: Double?
        do {
            let stream = session.streamResponse(to: input.content, generating: BenchCorrection.self, options: options)
            for try await snapshot in stream where first == nil {
                if let text = snapshot.content.correctedText, !text.isEmpty {
                    first = seconds(ContinuousClock.now - start) * 1000
                }
            }
            let result = try await stream.collect().content
            guard !result.correctedText.isEmpty else { return (first, nil, "empty") }
            return (first, seconds(ContinuousClock.now - start) * 1000, nil)
        } catch {
            return (first, nil, String(describing: type(of: error)))
        }
    }

    // MARK: Waiting

    func waitWhileBusy() async {
        var announced = false
        while sample().busy {
            if !announced { print("  … paused while another model user runs"); announced = true }
            await sleep(2)
        }
        if announced { await sleep(3) }
    }

    /// The first request in a process also sets up the framework. The app pays that once per launch.
    func warmUp() async throws {
        await waitWhileBusy()
        _ = await fix(try input(0))
    }

    /// Waits until neither this process nor a --pause-while process has used the model for `seconds`.
    func waitIdle(_ idle: Double, announce: Bool = false) async -> Double {
        let start = ContinuousClock.now
        var announced = false
        while true {
            if sample().busy {
                lastActivity = .now
                if announce && !announced { print("  … waiting for other model users to go quiet"); announced = true }
            }
            let remaining = idle - seconds(ContinuousClock.now - lastActivity)
            if remaining <= 0 { return seconds(ContinuousClock.now - start) }
            await sleep(min(1, remaining))
        }
    }

    func waitUntilCold() async -> Double { await waitIdle(config.coldIdle) }

    /// Repeats a trial that overlapped another model user, up to three times.
    func retrying(_ body: () async throws -> Row) async throws {
        for attempt in 1...3 {
            let row = try await body()
            record(row)
            if !row.contaminated { return }
            if attempt < 3 { print("  repeating contaminated trial") }
        }
    }

    /// Notes whether a --pause-while process ran at any point during `body`.
    func watched<T>(_ body: () async -> T) async -> (T, Bool) {
        let patterns = config.pauseWhile
        let watcher = Task.detached { () -> Bool in
            while !Task.isCancelled {
                if ServiceSample.take(pauseWhile: patterns).busy { return true }
                try? await Task.sleep(for: .milliseconds(500))
            }
            return false
        }
        let value = await body()
        watcher.cancel()
        return (value, await watcher.value)
    }

    // MARK: Phases

    /// Times the unload from the inference service's memory: it rises when the model loads and falls by
    /// a quarter or more when macOS unloads it. Absolute levels drift, so only relative changes count.
    func probe() async throws {
        print("\n== probe: how long does the model stay loaded? ==")
        guard sample().rssMB > 0 else { print("  Skipped: can't see the inference service."); return }
        for round in 1...config.rounds {
            for kind in ["after fix", "after prewarm"] { try await retrying {
                let wait = await waitUntilCold()
                let input = try input(round)
                let idleRSS = sample().rssMB
                let ((loadedAt, droppedAt), busy) = await watched { () -> (Double?, Double?) in
                    var held: LanguageModelSession?
                    if kind == "after fix" {
                        _ = await self.fix(input)
                    } else {
                        held = self.session(input)
                        self.prewarm(held!)
                    }
                    let base = ContinuousClock.now
                    var loadedAt: Double? = kind == "after fix" ? 0 : nil
                    var peak = 0.0
                    while seconds(ContinuousClock.now - base) < self.config.maxProbe {
                        let rss = self.sample().rssMB
                        let t = seconds(ContinuousClock.now - base)
                        peak = max(peak, rss)
                        if loadedAt == nil, rss > idleRSS * 1.25 { loadedAt = t }
                        if loadedAt != nil, rss < peak * 0.75 { return (loadedAt, t) }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    withExtendedLifetime(held) {}
                    return (loadedAt, nil)
                }
                var row = Row(phase: "probe", round: round, strategy: kind)
                row.coldWait = wait
                row.rssStart = idleRSS
                row.contaminated = busy
                row.param = loadedAt.map { String(format: "loaded at %.1fs", $0) } ?? "never loaded"
                if let droppedAt, let loadedAt { row.value = droppedAt - loadedAt } else { row.ok = false; row.error = "no unload seen" }
                return row
            } }
        }
    }

    func decay() async throws {
        print("\n== decay: plain fix after G seconds idle ==")
        for round in 1...config.rounds {
            var gaps = config.gaps
            gaps.shuffle(using: &rng)
            for gap in gaps {
                try await retrying {
                    await waitWhileBusy()
                    let input = try input(round)
                    let (result, busy) = await watched { () -> (Double?, Double?, String?, Double) in
                        _ = await self.fix(input)
                        await sleep(gap)
                        let rss = self.sample().rssMB
                        let r = await self.fix(input)
                        return (r.ttft, r.total, r.error, rss)
                    }
                    var row = Row(phase: "decay", round: round, strategy: "idle", param: String(format: "%g", gap))
                    row.textID = round % samples.count
                    (row.ttftMS, row.totalMS, row.rssBeforeFix) = (result.0, result.1, result.3)
                    row.contaminated = busy
                    if let e = result.2 { row.ok = false; row.error = e }
                    return row
                }
            }
        }
    }

    func strategies() async throws {
        print("\n== strategies: from a cold model ==")
        var all: [Strategy] = [.cold, .tap, .tapReuse, .tapReusePrefix, .hold]
        for k in config.keepIntervals { all += [.keep(k), .keepReuse(k)] }
        if !config.only.isEmpty { all = all.filter { config.only.contains($0.description) } }
        for round in 1...config.rounds {
            var order = all
            order.shuffle(using: &rng)
            for strategy in order {
                try await retrying { try await trial(strategy, round: round) }
            }
        }
    }

    func trial(_ strategy: Strategy, round: Int) async throws -> Row {
        let wait = await waitUntilCold()
        let input = try input(round)
        let rssStart = sample().rssMB
        let gap = config.tapGap
        let span = config.keepSpan
        let idle = config.idleBeforeTap
        let (result, busy) = await watched { () -> (Double?, Double?, String?, Double) in
            var reuse: LanguageModelSession?
            switch strategy {
            case .cold:
                break
            case .tap:
                self.prewarm(self.session(input))
                await sleep(gap)
            case .tapReuse:
                reuse = self.session(input)
                self.prewarm(reuse!)
                await sleep(gap)
            case .tapReusePrefix:
                reuse = self.session(input)
                self.prewarm(reuse!, prefix: Prompt("<\(input.tag)>"))
                await sleep(gap)
            case .keep(let k), .keepReuse(let k):
                if case .keepReuse = strategy { reuse = self.session(input) }
                let count = max(1, Int((span / k).rounded(.up)))
                for i in 0..<count {
                    self.prewarm(reuse ?? self.session(input))
                    // Worst case: typing stops just before the next keep-alive would fire.
                    await sleep(i == count - 1 ? k + idle : k)
                }
                self.prewarm(reuse ?? self.session(input))
                await sleep(gap)
            case .hold:
                reuse = self.session(input)
                self.prewarm(reuse!)
                let k = self.config.keepIntervals.max() ?? 10
                await sleep(Double(max(1, Int((span / k).rounded(.up)))) * k + idle + gap)
            }
            let rss = self.sample().rssMB
            let r = await self.fix(input, using: reuse)
            return (r.ttft, r.total, r.error, rss)
        }
        var row = Row(phase: "strategies", round: round, strategy: strategy.description)
        row.textID = round % samples.count
        (row.ttftMS, row.totalMS, row.rssBeforeFix) = (result.0, result.1, result.3)
        row.rssStart = rssStart
        row.coldWait = wait
        row.contaminated = busy
        if let e = result.2 { row.ok = false; row.error = e }
        return row
    }

    func cost() async throws {
        print("\n== cost: prewarm() on a loaded model ==")
        await waitWhileBusy()
        let input = try input(0)
        let ((callUS, withCPU, sameCPU, idleCPU, warmRSS), busy) = await watched {
            () -> ([Double], [Double], [Double], [Double], [Double]) in
            _ = await self.fix(input)
            let held = self.session(input)
            self.prewarm(held)
            var callUS: [Double] = [], withCPU: [Double] = [], sameCPU: [Double] = []
            var idleCPU: [Double] = [], warmRSS: [Double] = []
            // Alternate a new session's prewarm, an idle window and the held session's prewarm.
            // Each window is shorter than the unload delay, so the model stays loaded throughout.
            for _ in 0..<(self.config.rounds * 6) {
                var a = self.sample()
                let t = ContinuousClock.now
                self.prewarm(self.session(input))
                callUS.append(seconds(ContinuousClock.now - t) * 1e6)
                await sleep(0.75)
                var b = self.sample()
                withCPU.append((b.cpu - a.cpu) * 1000)
                warmRSS.append(b.rssMB)
                a = b
                await sleep(0.75)
                b = self.sample()
                idleCPU.append((b.cpu - a.cpu) * 1000)
                a = b
                self.prewarm(held)
                await sleep(0.75)
                b = self.sample()
                sameCPU.append((b.cpu - a.cpu) * 1000)
            }
            return (callUS, withCPU, sameCPU, idleCPU, warmRSS)
        }
        func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
        var rows = [
            Row(phase: "cost", round: 0, strategy: "prewarm() call", param: "µs on caller", value: median(callUS)),
            Row(phase: "cost", round: 0, strategy: "model CPU new-session prewarm", param: "ms per 0.75 s", value: mean(withCPU)),
            Row(phase: "cost", round: 0, strategy: "model CPU held-session prewarm", param: "ms per 0.75 s", value: mean(sameCPU)),
            Row(phase: "cost", round: 0, strategy: "model CPU idle", param: "ms per 0.75 s", value: mean(idleCPU)),
            Row(phase: "cost", round: 0, strategy: "service RSS warm", param: "MB", value: median(warmRSS)),
        ]
        await sleep(config.coldIdle)
        rows.append(Row(phase: "cost", round: 0, strategy: "service RSS cold", param: "MB", value: sample().rssMB))
        for var row in rows { row.contaminated = busy; record(row) }
    }

    // MARK: Report

    func report() {
        print("\n== summary (medians; contaminated and failed trials excluded) ==")
        let valid = rows.filter { !$0.contaminated && $0.ok }
        let excluded = rows.count - valid.count
        func line(_ label: String, _ group: [Row], reference: Double?) {
            let first = group.compactMap(\.ttftMS), total = group.compactMap(\.totalMS)
            let rss = group.compactMap(\.rssBeforeFix)
            var s = label.padding(toLength: 22, withPad: " ", startingAt: 0)
            s += String(format: "n=%-2d first %5.0f ms (%4.0f–%4.0f)  done %5.0f ms (%4.0f–%4.0f)",
                        group.count, median(first), first.min() ?? 0, first.max() ?? 0,
                        median(total), total.min() ?? 0, total.max() ?? 0)
            if let reference, reference > 0 { s += String(format: "  %+5.0f%% vs cold", (median(total) / reference - 1) * 100) }
            if !rss.isEmpty { s += String(format: "  service %4.0f MB at fix", median(rss)) }
            print(s)
        }
        let decay = valid.filter { $0.phase == "decay" }
        if !decay.isEmpty {
            print("decay (idle seconds → plain fix):")
            for gap in config.gaps {
                let group = decay.filter { $0.param == String(format: "%g", gap) }
                if !group.isEmpty { line(String(format: "  idle %gs", gap), group, reference: nil) }
            }
        }
        let trials = valid.filter { $0.phase == "strategies" }
        if !trials.isEmpty {
            print("strategies (from \(Int(config.coldIdle)) s idle):")
            let cold = median(trials.filter { $0.strategy == "cold" }.compactMap(\.totalMS))
            var names: [String] = []
            for row in trials where !names.contains(row.strategy) { names.append(row.strategy) }
            func typical(_ name: String) -> Double { median(trials.filter { $0.strategy == name }.compactMap(\.totalMS)) }
            names.sort { typical($0) < typical($1) }
            for name in names { line("  " + name, trials.filter { $0.strategy == name }, reference: cold) }
        }
        let probes = valid.filter { $0.phase == "probe" }
        for kind in ["after fix", "after prewarm"] {
            let v = probes.filter { $0.strategy == kind }.compactMap(\.value)
            if !v.isEmpty {
                print(String(format: "probe %@: stays loaded %.1f s median (%.1f–%.1f), n=%d",
                             kind, median(v), v.min()!, v.max()!, v.count))
            }
        }
        for row in valid where row.phase == "cost" {
            print(String(format: "cost %@: %.1f %@", row.strategy, row.value ?? 0, row.param))
        }
        if excluded > 0 { print("\(excluded) row(s) excluded. See the CSV.") }
        print("CSV: \(config.csv)")
    }
}

private func median(_ v: [Double]) -> Double {
    guard !v.isEmpty else { return 0 }
    let s = v.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

@main
private enum WarmBench {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)  // Show progress when piped to a file.
        let config = Config.parse(Array(CommandLine.arguments.dropFirst()))
        guard case .available = SystemLanguageModel.default.availability else {
            fail("Apple's on-device model isn't available: \(SystemLanguageModel.default.availability)")
        }
        do {
            let bench = try Bench(config: config)
            print("seed \(config.seed), rounds \(config.rounds), cold = \(Int(config.coldIdle)) s idle, tap gap \(config.tapGap) s, keep \(config.keepIntervals) over \(config.keepSpan) s")
            if config.waitQuiet > 0 {
                print("Waiting until other model users have been quiet for \(Int(config.waitQuiet)) s.")
                _ = await bench.waitIdle(config.waitQuiet, announce: true)
            }
            try await bench.warmUp()
            for phase in config.phases {
                switch phase {
                case "probe": try await bench.probe()
                case "decay": try await bench.decay()
                case "strategies": try await bench.strategies()
                case "cost": try await bench.cost()
                default: fail("Unknown phase \(phase)")
                }
            }
            bench.report()
        } catch {
            fail("Bench failed: \(error)")
        }
    }
}
