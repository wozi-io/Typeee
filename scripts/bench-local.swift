// Speed benchmark for the local model. Built by scripts/bench-local.sh with the TypeeeCore sources.
// Every fix uses the app's prompt, request, stream parser, reply guards and server flags. All text is
// synthetic: the 32 cases of the quality eval. This measures speed only; eval-local.sh scores quality.
//
// A MacBook Air has no fan and slows down after about a minute and a half of constant work. Real use comes
// in bursts, so cool and hot results stay apart. A full run goes:
//   1. start and wake
//        tap    The first fix with no server running, as in the app: the first tap of the shortcut
//               prewarms, and the fix follows 0.3 s later.  cold  The same without the prewarm.
//        wake   The first fix after the server unloaded the idle model.
//   2. Cool: two identical blocks with a rest in between. Their difference is the noise.
//        short  25 short texts in steady use, so the system prompt is cached.
//        medium typeee:16 and kit:14.
//        switch Cases that change the system prompt (learning mode, a typed <text> tag), each followed by
//               a normal one. Every fix here reads most or all of the prompt again.
//   3. Sustained, without a rest
//        long   kit:15.   limit  typeee:17, 4,000 characters of Chinese.   hot  The short texts, twice.
// The order is fixed, and no text runs twice in a row: the server would answer the repeat from its
// cache, then lose the checkpoint that the next fix needs.
import Darwin
import Foundation
import Synchronization

private struct KitCase: Decodable { let id: String; let input: String; let names: [String]? }
private struct Job { let id: String; let group: String; let input: String; let known: [String]; let learning: Bool }

private struct Row: Codable {
    var phase: String
    var id: String
    var round: Int
    var firstVisibleMs: Double?
    var totalMs: Double
    /// Prompt tokens the server took from its cache, prompt tokens it read, and tokens it wrote.
    var cached: Int
    var prompt: Int
    var output: Int
    var promptMs: Double
    var outputMs: Double
    var result: String
    var text: String
    var thermal: Int
    /// CPU time that other llama-servers, such as the one Typeee runs, used during this fix. An idle
    /// one uses about 1 ms per second. More means both shared the GPU, and the time isn't meaningful.
    var otherServersMs: Double
    var contended: Bool { otherServersMs > 30 + totalMs / 200 }
}

private struct Summary: Codable {
    var model: String
    var runtime: String
    var flags: String
    var chip: String
    var machine: String
    var os: String
    var power: String
    var date: String
    var quick: Bool
    var metrics: [String: Double]
    /// Reply per case, to show whether a speed change also changed what Typeee writes.
    var replies: [String: String]
}

/// Metric, label, unit, decimals. Lower is better, except for speeds.
private let table: [(key: String, label: String, unit: String, digits: Int)] = [
    ("start.launch", "Server launch to ready, median", "ms", 0),
    ("tap.first", "First fix, server not running: first change", "ms", 0),
    ("tap.total", "First fix, server not running: total", "ms", 0),
    ("cold.first", "Same without the first-tap prewarm: first change", "ms", 0),
    ("cold.total", "Same without the first-tap prewarm: total", "ms", 0),
    ("wake.first", "Fix after idle unload: first change, median", "ms", 0),
    ("wake.total", "Fix after idle unload: total, median", "ms", 0),
    ("short.first.p50", "Short: first change p50", "ms", 0),
    ("short.first.p95", "Short: first change p95", "ms", 0),
    ("short.total.p50", "Short: total p50", "ms", 0),
    ("short.total.p95", "Short: total p95", "ms", 0),
    ("medium.first.p50", "Medium: first change p50", "ms", 0),
    ("medium.total.p50", "Medium: total p50", "ms", 0),
    ("switch.first.p50", "Short after a prompt change: first change p50", "ms", 0),
    ("switch.total.p50", "Short after a prompt change: total p50", "ms", 0),
    ("speed.prompt", "Prompt reading, 400+ new tokens", "tok/s", 0),
    ("speed.output", "Writing", "tok/s", 1),
    ("noise", "Difference between the two cool blocks, median", "%", 1),
    ("long.first", "Long: first change", "ms", 0),
    ("long.total", "Long: total", "ms", 0),
    ("limit.first", "4,000 Chinese characters: first change", "ms", 0),
    ("limit.total", "4,000 Chinese characters: total", "ms", 0),
    ("hot.first.p50", "Hot, short: first change p50", "ms", 0),
    ("hot.total.p50", "Hot, short: total p50", "ms", 0),
    ("hot.total.p95", "Hot, short: total p95", "ms", 0),
    ("hot.speed.output", "Hot: writing", "tok/s", 1),
    ("hot.slowdown", "Hot: extra time for the same short texts", "%", 1),
    ("memory.active", "Server footprint after fixes", "MB", 0),
    ("memory.peak", "Server footprint, peak", "MB", 0),
    ("memory.resident", "Server resident, with the model file", "MB", 0),
    ("memory.idle", "Server footprint after idle unload", "MB", 0),
    ("swap.change", "Swap growth during the run", "MB", 0),
    ("thermal.max", "Highest thermal state (0 nominal to 3 critical)", "", 0),
]

private func fail(_ message: String) -> Never {
    LocalModelRuntime.shared.stop()
    fputs(message + "\n", stderr)
    exit(1)
}

private func ms(_ duration: Duration) -> Double { duration / .milliseconds(1) }

private func percentile(_ values: [Double], _ p: Double) -> Double? {
    let sorted = values.sorted()
    return sorted.isEmpty ? nil : sorted[max(0, Int((Double(sorted.count) * p).rounded(.up)) - 1)]
}

// MARK: - System readings

private func usage(_ pid: pid_t) -> rusage_info_v4? {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return status == 0 ? info : nil
}

private func serverPID() -> pid_t? {
    (try? String(contentsOf: LocalModelRuntime.pidFile, encoding: .utf8)).flatMap { pid_t($0) }
}

/// CPU milliseconds used so far by every other llama-server on this Mac.
private func otherServersCPU() -> Double {
    let own = serverPID()
    var pids = [pid_t](repeating: 0, count: 8_192)
    let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    var total = 0.0
    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    for pid in pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size) where pid > 0 && pid != own {
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
        let name = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard name.hasSuffix("/llama-server"), let info = usage(pid) else { continue }
        total += Double(info.ri_user_time + info.ri_system_time) * Double(timebase.numer) / Double(timebase.denom) / 1e6
    }
    return total
}

private func swapMB() -> Double {
    var swap = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    return sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? Double(swap.xsu_used) / 1_048_576 : 0
}

private func shell(_ path: String, _ arguments: [String]) -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

private func powerState() -> String {
    let battery = shell("/usr/bin/pmset", ["-g", "batt"])
    let source = battery.contains("AC Power") ? "AC" : "battery"
    let charge = battery.firstMatch(of: /(\d+)%/).map { " \($0.1)%" } ?? ""
    return source + charge + (ProcessInfo.processInfo.isLowPowerModeEnabled ? ", Low Power Mode" : "")
}

// MARK: - Benchmark

@main
private enum BenchLocal {
    static func main() async {
        var modelID = LocalModel.standard.id
        var quick = false
        var out: String?
        var baselinePath: String?
        var args = Array(CommandLine.arguments.dropFirst())
        while !args.isEmpty {
            let flag = args.removeFirst()
            func value() -> String {
                guard !args.isEmpty else { fail("\(flag) needs a value") }
                return args.removeFirst()
            }
            switch flag {
            case "--quick": quick = true
            case "--model": modelID = value()
            case "--out": out = value()
            case "--baseline": baselinePath = value()
            default: fail("Unknown option: \(flag)")
            }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let root = environment["TYPEEE_BENCH_STORE"], !root.isEmpty,
              LocalModelRuntime.pidFile.deletingLastPathComponent().resolvingSymlinksInPath().path
                != URL(fileURLWithPath: root).resolvingSymlinksInPath().path else {
            // Sharing the app's PID file would let a launch here stop the server of a running Typeee.
            fail("Run this through scripts/bench-local.sh, which gives it a separate home folder.")
        }
        guard let model = LocalModel.named(modelID) else {
            fail("Unknown model. Choose \(LocalModel.all.map(\.id).joined(separator: " or ")).")
        }
        let store = LocalModelStore(root: URL(fileURLWithPath: root))
        guard store.isInstalled(model), let server = store.executable(for: .pinned) else {
            fail("Download \(model.name) in Typeee first.")
        }
        setenv("TYPEEE_LLAMA_SERVER", server.path, 1)
        LocalModelRuntime.shared.overrideModel(store.url(for: model))
        let baseline: Summary? = baselinePath.map {
            do { return try JSONDecoder().decode(Summary.self, from: Data(contentsOf: URL(fileURLWithPath: $0))) }
            catch { fail("Couldn't read \($0): \(error)") }
        }
        var settings = ProviderSettings()
        settings.kind = .local
        settings.model = model.id
        let extra = environment["TYPEEE_LLAMA_EXTRA"] ?? ""

        let groups = ["typeee:16": "medium", "kit:14": "medium", "kit:15": "long", "typeee:17": "limit",
                      "typeee:15": "switch", "kit:13": "switch", "kit:10": "switch"]
        var jobs = evalCases.map { c in
            let id = String(format: "typeee:%02d", c.id)
            return Job(id: id, group: groups[id] ?? "short", input: c.input, known: c.knownWords, learning: c.learning)
        }
        do {
            jobs += try String(contentsOfFile: "scripts/eval/kit/cases.jsonl", encoding: .utf8).split(separator: "\n").map {
                let c = try JSONDecoder().decode(KitCase.self, from: Data($0.utf8))
                return Job(id: "kit:" + c.id, group: groups["kit:" + c.id] ?? "short", input: c.input, known: [],
                           learning: c.names != nil)
            }
        } catch { fail("Couldn't read the kit's cases: \(error)") }

        // Straight after another run, unchanged code measured up to 45% slower on an M4 MacBook Air.
        func thermal() -> Int { ProcessInfo.processInfo.thermalState.rawValue }
        if thermal() > 0 {
            print("Waiting up to 10 minutes for the Mac to cool down…")
            let deadline = ContinuousClock.now + .seconds(600)
            while thermal() > 0, ContinuousClock.now < deadline { try? await Task.sleep(for: .seconds(5)) }
            if thermal() == 0 { try? await Task.sleep(for: .seconds(30)) }
            print("Waited \(Int(600 - ContinuousClock.now.duration(to: deadline) / .seconds(1))) s")
        }
        let startedWarm = thermal() > 0
        // Only one of these clocks stops while the Mac sleeps. caffeinate can't prevent a closed lid.
        let (awake, elapsed) = (SuspendingClock.now, ContinuousClock.now)
        let power = powerState()
        print("BENCH \(model.name), llama.cpp \(LocalRuntime.pinned.tag), \(LocalModel.chipName), \(power)\(quick ? ", quick" : "")")
        let swap = swapMB()
        var rows: [Row] = []
        var metrics: [String: Double] = [:]

        func run(_ job: Job, phase: String, round: Int) async {
            let row = await fix(job, phase: phase, round: round, settings: settings, model: model)
            rows.append(row)
            let first = row.firstVisibleMs.map { String(format: "%6.0f", $0) } ?? "     -"
            print("\(phase) \(round) \(job.id.padding(toLength: 9, withPad: " ", startingAt: 0))"
                + " first=\(first) total=\(String(format: "%6.0f", row.totalMs))"
                + "  cached=\(row.cached) read=\(row.prompt) wrote=\(row.output)  \(row.result)\(row.contended ? "  CONTENDED" : "")")
        }
        func runAll(_ group: String, as phase: String? = nil, round: Int) async {
            for job in jobs where job.group == group { await run(job, phase: phase ?? group, round: round) }
        }
        func launch() async {
            do { try await LocalModelRuntime.shared.warmUp(model: model) } catch { fail("The server didn't start: \(error)") }
        }

        // Start. One launch first, untimed, so macOS has checked the binary and cached the model file.
        let sample = Job(id: "sample", group: "", input: "i recieved teh message.", known: [], learning: false)
        await launch()
        var launches: [Double] = []
        for round in 1...(quick ? 1 : 3) {
            LocalModelRuntime.shared.stop()
            let start = ContinuousClock.now
            await launch()
            launches.append(ms(start.duration(to: .now)))
            print("launch \(round) \(Int(launches.last!))")
            LocalModelRuntime.shared.stop()
            await run(sample, phase: "cold", round: round)
            LocalModelRuntime.shared.stop()
            LocalModelRuntime.shared.prewarm(rules: settings.prompt, model: model)
            try? await Task.sleep(for: .milliseconds(300))
            await run(sample, phase: "tap", round: round)
        }
        metrics["start.launch"] = percentile(launches, 0.5)

        // Wake. The same server with a short idle timer instead of the app's five minutes.
        func footprint() -> Double { serverPID().flatMap(usage).map { Double($0.ri_phys_footprint) / 1_048_576 } ?? 0 }
        LocalModelRuntime.shared.stop()
        setenv("TYPEEE_LLAMA_EXTRA", extra + " --sleep-idle-seconds 3", 1)
        await launch()
        for round in 1...(quick ? 1 : 3) {
            let loaded = footprint()
            let deadline = ContinuousClock.now + .seconds(20)
            var (before, idle) = (loaded, loaded)
            repeat {
                try? await Task.sleep(for: .milliseconds(500))
                (before, idle) = (idle, footprint())
            } while (idle > loaded / 2 || abs(before - idle) > 1) && ContinuousClock.now < deadline
            guard idle <= loaded / 2 else { print("wake: the server never unloaded the model"); break }
            metrics["memory.idle"] = max(idle, metrics["memory.idle"] ?? 0)
            await run(sample, phase: "wake", round: round)
        }
        LocalModelRuntime.shared.stop()
        setenv("TYPEEE_LLAMA_EXTRA", extra, 1)

        await launch()
        await run(sample, phase: "prime", round: 1)
        for round in 1...(quick ? 1 : 2) {
            if round > 1 {
                print("Resting for 60 s")
                try? await Task.sleep(for: .seconds(60))
            }
            await runAll("short", round: round)
            await runAll("medium", round: round)
            let normal = jobs.filter { $0.group == "short" }
            for (index, job) in jobs.filter({ $0.group == "switch" }).enumerated() {
                await run(job, phase: "switch", round: round)
                await run(normal[index], phase: "switch", round: round)
            }
        }
        if !quick {
            await runAll("long", round: 1)
            await runAll("limit", round: 1)
            for round in 1...2 { await runAll("short", as: "hot", round: round) }
        }
        if let info = serverPID().flatMap(usage) {
            metrics["memory.active"] = Double(info.ri_phys_footprint) / 1_048_576
            metrics["memory.peak"] = Double(info.ri_lifetime_max_phys_footprint) / 1_048_576
            metrics["memory.resident"] = Double(info.ri_resident_size) / 1_048_576
        }
        LocalModelRuntime.shared.stop()

        // Results. A failed or contended fix has no meaningful time.
        let good = rows.filter { !$0.contended && !$0.result.hasPrefix("error") }
        func of(_ phase: String) -> [Row] { good.filter { $0.phase == phase } }
        for phase in ["tap", "cold", "wake", "long", "limit"] {
            metrics["\(phase).first"] = percentile(of(phase).compactMap(\.firstVisibleMs), 0.5)
            metrics["\(phase).total"] = percentile(of(phase).map(\.totalMs), 0.5)
        }
        for phase in ["short", "medium", "switch", "hot"] {
            for (name, p) in [("p50", 0.5), ("p95", 0.95)] {
                metrics["\(phase).first.\(name)"] = percentile(of(phase).compactMap(\.firstVisibleMs), p)
                metrics["\(phase).total.\(name)"] = percentile(of(phase).map(\.totalMs), p)
            }
        }
        // Pooled: every token counts once. The first token's time belongs to the prompt.
        func writing(_ rows: [Row]) -> Double? {
            let time = rows.map(\.outputMs).reduce(0, +)
            return time > 0 ? Double(rows.map { max(0, $0.output - 1) }.reduce(0, +)) / time * 1_000 : nil
        }
        let reads = of("switch").filter { $0.prompt >= 400 }
        let readTime = reads.map(\.promptMs).reduce(0, +)
        if readTime > 0 { metrics["speed.prompt"] = Double(reads.map(\.prompt).reduce(0, +)) / readTime * 1_000 }
        metrics["speed.output"] = writing(of("short"))
        metrics["hot.speed.output"] = writing(of("hot"))
        // The same case in both cool blocks, and cool against hot. Only cases with every time count.
        var differences: [Double] = []
        for phase in ["short", "medium", "switch"] {
            for (_, pair) in Dictionary(grouping: of(phase), by: \.id) where pair.count == 2 {
                differences.append(100 * abs(pair[1].totalMs / pair[0].totalMs - 1))
            }
        }
        metrics["noise"] = percentile(differences, 0.5)
        var (coolTime, hotTime) = (0.0, 0.0)
        for (id, hot) in Dictionary(grouping: of("hot"), by: \.id) {
            let cool = of("short").filter { $0.id == id }
            guard cool.count == hot.count else { continue }
            coolTime += cool.map(\.totalMs).reduce(0, +)
            hotTime += hot.map(\.totalMs).reduce(0, +)
        }
        if coolTime > 0 { metrics["hot.slowdown"] = 100 * (hotTime / coolTime - 1) }
        metrics["swap.change"] = swapMB() - swap
        metrics["thermal.start"] = startedWarm ? 1 : 0
        metrics["thermal.max"] = Double(rows.map(\.thermal).max() ?? 0)

        var replies: [String: String] = [:]
        var unstable: Set<String> = []
        for row in rows where !row.result.hasPrefix("error") {
            if let known = replies[row.id], known != row.text { unstable.insert(row.id) }
            replies[row.id] = replies[row.id] ?? row.text
        }
        let summary = Summary(
            model: model.name, runtime: LocalRuntime.pinned.tag, flags: extra, chip: LocalModel.chipName,
            machine: shell("/usr/sbin/sysctl", ["-n", "hw.model"]).trimmingCharacters(in: .whitespacesAndNewlines),
            os: ProcessInfo.processInfo.operatingSystemVersionString, power: "\(power) to \(powerState())",
            date: Date.now.ISO8601Format(), quick: quick, metrics: metrics, replies: replies)

        print("\nRESULTS\(baseline.map { "  (baseline: \($0.chip), \($0.date.prefix(10)))" } ?? "")")
        for item in table {
            guard let new = metrics[item.key] else { continue }
            var line = item.label.padding(toLength: 50, withPad: " ", startingAt: 0)
                + String(format: "%9.\(item.digits)f", new) + " " + item.unit.padding(toLength: 5, withPad: " ", startingAt: 0)
            if let old = baseline?.metrics[item.key] {
                line += String(format: "  was %9.\(item.digits)f", old)
                if item.unit != "%", old > 0 { line += String(format: "  %+6.1f%%", 100 * (new / old - 1)) }
            }
            print(line)
        }
        let slept = elapsed.duration(to: .now) - awake.duration(to: .now) > .seconds(1)
        if slept { print("WARNING: the Mac slept during this run, so the times aren't valid. Keep the lid open and run it again.") }
        if startedWarm { print("WARNING: the Mac was still warm at the start. Don't compare these times with a cool run.") }
        let errors = rows.filter { $0.result.hasPrefix("error") }
        print("Fixes: \(rows.count). Errors: \(errors.count). Left out for overlap: \(rows.filter(\.contended).count).")
        print("Replies that changed between rounds: \(unstable.isEmpty ? "none" : unstable.sorted().joined(separator: ", "))")
        if let baseline {
            let changed = replies.filter { baseline.replies[$0.key] != nil && baseline.replies[$0.key] != $0.value }.keys.sorted()
            print("Replies that differ from the baseline: \(changed.isEmpty ? "none" : changed.joined(separator: ", "))")
            if baseline.quick != quick { print("Note: one of the two is a quick run, which measures each case once.") }
        }
        if let out {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            do {
                let lines = try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
                try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: out + ".jsonl"))
                encoder.outputFormatting.insert(.prettyPrinted)
                try encoder.encode(summary).write(to: URL(fileURLWithPath: out + ".json"))
                print("Wrote \(out).json and \(out).jsonl")
            } catch { fail("Couldn't write \(out): \(error)") }
        }
        exit(errors.isEmpty && !slept ? 0 : 1)
    }

    /// ProviderClient's streaming path for the local model, keeping the server's own timings as well.
    private static func fix(_ job: Job, phase: String, round: Int, settings: ProviderSettings, model: LocalModel) async -> Row {
        let others = otherServersCPU()
        let first = Mutex<Double?>(nil)
        var raw = Data()
        var text = ""
        var result = "ok"
        let start = ContinuousClock.now
        do {
            let input = try settings.input(job.input, knownWords: job.known, learning: job.learning)
            let server = try await LocalModelRuntime.shared.endpoint(model: model)
            let request = try settings.localRequest(input, server: server, model: model, stream: true)
            let (bytes, response) = try await LocalModelRuntime.loopback.bytes(for: request)
            var parser = try ProviderStream(status: (response as? HTTPURLResponse)?.statusCode ?? 0, kind: .local) { _ in
                first.withLock { if $0 == nil { $0 = ms(start.duration(to: .now)) } }
            }
            for try await byte in bytes {
                raw.append(byte)
                try parser.append(byte)
            }
            text = try parser.finish()
            _ = try ProviderReply.validatedContent(text, original: job.input, tag: input.tag, learning: job.learning,
                                                   preserveLayout: true, namesOptional: true)
        } catch ProviderError.unsafeReply(_, let check) {
            result = "rejected:\(check.rawValue)"
        } catch {
            result = "error:\(error)"
        }
        let total = ms(start.duration(to: .now))
        // The last event carries the server's token counts and times.
        var timings: [String: Double] = [:]
        for line in String(decoding: raw, as: UTF8.self).split(separator: "\n") where line.contains("\"timings\"") {
            let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any]
            timings = (object?["timings"] as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.doubleValue } ?? timings
        }
        if timings.isEmpty, result == "ok" { result = "error:no timings" }
        return Row(phase: phase, id: job.id, round: round, firstVisibleMs: first.withLock { $0 }, totalMs: total,
                   cached: Int(timings["cache_n"] ?? 0), prompt: Int(timings["prompt_n"] ?? 0),
                   output: Int(timings["predicted_n"] ?? 0), promptMs: timings["prompt_ms"] ?? 0,
                   outputMs: timings["predicted_ms"] ?? 0, result: result, text: text,
                   thermal: ProcessInfo.processInfo.thermalState.rawValue, otherServersMs: otherServersCPU() - others)
    }
}
