import AppKit
import Synchronization
import SwiftUI
import TypeeeCore
import UserNotifications

/// Progress of an active local-model download, including an estimate once transfer speed settles.
struct DownloadProgress: Equatable, Sendable {
    let written: Int64
    let total: Int64
    let secondsLeft: Int?

    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(written) / Double(total), 0), 1)
    }

    var percent: Int { Int((fraction * 100).rounded()) }

    var detail: String {
        let size = Self.sizeProgress(written: written, total: total)
        guard let eta = Self.etaText(secondsLeft) else { return size }
        return "\(size) · \(eta)"
    }

    var summary: String {
        let base = "Downloading \(percent)%"
        guard let eta = Self.compactETA(secondsLeft) else { return base }
        return "\(base) · \(eta)"
    }

    static func sizeProgress(written: Int64, total: Int64) -> String {
        let clamped = min(max(written, 0), max(total, 0))
        let totalText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        if total >= 1_000_000_000 {
            let doneGB = Double(clamped) / 1_000_000_000
            return "\(doneGB.formatted(.number.precision(.fractionLength(1)))) of \(totalText)"
        }
        let doneText = ByteCountFormatter.string(fromByteCount: clamped, countStyle: .file)
        return "\(doneText) of \(totalText)"
    }

    static func etaText(_ seconds: Int?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        if seconds < 60 { return "less than a minute left" }
        if seconds < 3_600 {
            let minutes = Int((Double(seconds) / 60).rounded())
            return minutes == 1 ? "about 1 min left" : "about \(minutes) min left"
        }
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        return minutes == 0 ? "about \(hours) hr left" : "about \(hours) hr \(minutes) min left"
    }

    static func compactETA(_ seconds: Int?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        if seconds < 60 { return "<1 min left" }
        if seconds < 3_600 {
            let minutes = Int((Double(seconds) / 60).rounded())
            return "\(minutes) min left"
        }
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        return minutes == 0 ? "\(hours) hr left" : "\(hours) hr \(minutes) min left"
    }
}

/// Posts a macOS notification when a background local-model download finishes.
/// Safe to call in unbundled command-line tests, where `UNUserNotificationCenter` is unavailable.
@MainActor
enum LocalModelNotification {
    private static var available: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static func requestIfNeeded() {
        guard available else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    static func postReady(for model: LocalModel) {
        guard available, !NSApp.isActive else { return }
        let name = model.name
        Task {
            let content = UNMutableNotificationContent()
            content.title = "Local Model ready"
            content.body = "\(name) is downloaded and ready to use in Typeee."
            content.sound = .default
            let request = UNNotificationRequest(identifier: "typeee.local-model.ready", content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
}

/// Where the local model's one-time download stands.
enum LocalDownload: Equatable {
    case missing
    /// Bytes received, total bytes and estimated remaining time.
    case downloading(DownloadProgress)
    /// Hashing the files against their pinned SHA-256.
    case verifying
    /// Starting the server for the first time. macOS checks the new runtime and Metal compiles its
    /// shaders once: 17 seconds on an M5 Max, against under a second on later starts.
    case preparing
    case installed
    case failed(String)

    var busy: Bool {
        switch self {
        case .downloading, .verifying, .preparing: true
        default: false
        }
    }
}

extension AppModel {
    /// Apple silicon with 16 GB or more, such as the base 2026 MacBook Air. Setup downloads the
    /// runtime and the model, so the app itself stays small.
    static var canRunLocalModel: Bool { LocalModel.hardwareIssue() == nil }

    var localInstalled: Bool { localStore.isRuntimeInstalled(localRuntime) && localStore.isInstalled(localModel) }

    /// Exact bytes Download fetches now: the 11 MB runtime and the model, minus whatever is already here.
    var localDownloadBytes: Int64 {
        var bytes: Int64 = 0
        if !localStore.isRuntimeInstalled(localRuntime) { bytes += localRuntime.bytes }
        if !localStore.isInstalled(localModel) && !localStore.needsVerification(localModel) { bytes += localModel.bytes }
        return bytes
    }

    /// What Download fetches now: the 11 MB runtime and the model, minus whatever is already here.
    var localDownloadSize: String {
        ByteCountFormatter.string(fromByteCount: localDownloadBytes, countStyle: .file)
    }

    func selectLocalModel(_ chosen: LocalModel) {
        guard !localDownload.busy else { return }
        localModel = chosen
        refreshLocalModel()
    }

    func refreshLocalModel() {
        guard !localDownload.busy else { return }
        localDownload = localInstalled ? .installed : .missing
    }

    func deleteLocalModel() {
        guard !localDownload.busy else { return }
        LocalModelRuntime.shared.stop()
        do {
            try localStore.remove(localModel)
            refreshLocalModel()
            onChange?()
        } catch {
            localDownload = .failed("Couldn’t delete the local model.")
        }
    }

    /// Fetches the llama.cpp runtime from GitHub and the chosen Qwen3.5 model from Hugging Face,
    /// checks both against their pinned SHA-256 and installs them. A model file that is already
    /// there is only verified.
    func downloadLocalModel() {
        guard localDownloadTask == nil, localBlocker == nil else { return }
        let store = localStore, model = localModel, runtime = localRuntime, configuration = localDownloads
        let needsRuntime = !store.isRuntimeInstalled(runtime)
        let needsModel = !store.isInstalled(model) && !store.needsVerification(model)
        let total = (needsRuntime ? runtime.bytes : 0) + (needsModel ? model.bytes : 0)
        if configuration == nil { LocalModelNotification.requestIfNeeded() }
        localDownload = total == 0 ? .verifying : .downloading(DownloadProgress(written: 0, total: total, secondsLeft: nil))
        let started = ContinuousClock.now
        let tracker = Mutex<(step: Int, reportedAt: ContinuousClock.Instant?)>((-1, nil))
        // Publish at most every half percent or once per second, not on every network read.
        let report: @Sendable (Int64) -> Void = { done in
            guard total > 0 else { return }
            let now = ContinuousClock.now
            let clamped = min(max(done, 0), total)
            let step = Int(Double(clamped) / Double(total) * 200)
            let shouldPublish = tracker.withLock { state -> Bool in
                let stale = state.reportedAt.map { $0.duration(to: now) >= .seconds(1) } ?? true
                guard state.step != step || stale || clamped >= total else { return false }
                state.step = step
                state.reportedAt = now
                return true
            }
            guard shouldPublish else { return }
            let elapsed = started.duration(to: now)
            let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let secondsLeft: Int?
            if elapsedSeconds >= 2, clamped > 0, clamped < total {
                let rate = Double(clamped) / elapsedSeconds
                let eta = Double(total - clamped) / rate
                secondsLeft = eta.isFinite && eta > 0 ? max(1, Int(eta.rounded())) : nil
            } else {
                secondsLeft = nil
            }
            let progress = DownloadProgress(written: clamped, total: total, secondsLeft: secondsLeft)
            Task { @MainActor in
                guard self.localDownload.busy else { return }
                self.localDownload = clamped >= total ? .verifying : .downloading(progress)
            }
        }
        // The model lives as long as the app, so the download can hold on to it.
        localDownloadTask = Task {
            do {
                if needsRuntime {
                    try await store.installRuntime(runtime, configuration: configuration) { written, _ in report(written) }
                }
                let offset = needsRuntime ? runtime.bytes : 0
                try await store.install(model, configuration: configuration) { written, _ in report(offset + written) }
                // Pay the one-time first start here, so the test and the first fix don't.
                localDownload = .preparing
                try await warmLocalModel(LocalModel.named(model.id))
                localDownload = .installed
                notifyLocalReady(model)
            } catch is CancellationError {
                localDownload = localInstalled ? .installed : .missing
            } catch {
                localDownload = .failed(error.localizedDescription)
            }
            localDownloadTask = nil
        }
    }

    func cancelLocalDownload() {
        localDownloadTask?.cancel()
    }
}

/// The local model's controls in Setup and Settings: model choice, plain summary and download state.
struct LocalModelPanel: View {
    let model: AppModel
    @Binding var selectedModelID: String
    let setup: Bool
    @State private var showDetails = false
    @State private var confirmDelete = false

    private var selection: Binding<String> {
        Binding(
            get: { selectedModelID.isEmpty ? model.localModel.id : selectedModelID },
            set: { newID in
                selectedModelID = newID
                if let chosen = LocalModel.named(newID) {
                    model.selectLocalModel(chosen)
                }
            }
        )
    }

    private func optionLabel(_ option: LocalModel) -> String {
        let trait = option == .standard ? "Higher quality" : "Faster"
        let suffix = option == LocalModel.current ? " (Recommended)" : ""
        return "\(option.name) — \(trait), \(option.size)\(suffix)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Row("Model") {
                SettingsMenu(title: "Model", value: model.localModel.name) {
                    Picker("Model", selection: selection) {
                        ForEach(LocalModel.all) { option in
                            Text(optionLabel(option)).tag(option.id)
                        }
                    }.labelsHidden().pickerStyle(.inline)
                }
                .disabled(model.localDownload.busy)
            }
            FieldDivider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "lock.shield").accessibilityHidden(true)
                    Text("This one runs on your Mac. It’s free, and your text stays here.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    HelpLink { showDetails = true }
                        .accessibilityLabel("Local model details").help("Local model details")
                        .popover(isPresented: $showDetails) { detailsPopover }
                }
                .foregroundStyle(.settingsSecondary)
                status
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .topLeading)
            }
            .font(.system(size: 12, design: .rounded))
            .padding(10)
        }
        .confirmationDialog("Delete \(model.localModel.name)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.deleteLocalModel() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This frees \(model.localModel.size) on your Mac. You can download it again anytime.")
        }
    }

    private var detailsPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("About Local Model").font(.headline)
            Text("Runs open-weight \(model.localModel.name) (Apache 2.0) via llama.cpp on this Mac.")
            Text("Downloaded once from GitHub and Hugging Face. Typeee verifies every file’s SHA-256 checksum before running it.")
            Text("Once downloaded, fixing works offline with no account or API key.")
        }
        .font(.system(size: 13, design: .rounded))
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 320)
    }

    @ViewBuilder private var status: some View {
        if let blocker = model.localBlocker {
            Label(blocker.rawValue, systemImage: "exclamationmark.circle")
                .foregroundStyle(.settingsSecondary).lineLimit(2).help(blocker.rawValue)
        } else {
            switch model.localDownload {
            case .missing:
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.localDownloadSize), downloaded once. Then it works offline.")
                        .foregroundStyle(.settingsSecondary)
                    Text("No account or API key needed.")
                        .foregroundStyle(.secondary)
                }
            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        ProgressView(value: progress.fraction).progressViewStyle(.linear)
                            .accessibilityLabel("Downloading the local model")
                        Button("Stop") { model.cancelLocalDownload() }
                            .buttonStyle(.link).font(.system(size: 12, design: .rounded))
                    }
                    Text(progress.detail).monospacedDigit().foregroundStyle(.settingsSecondary)
                }
            case .verifying:
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking the download…").foregroundStyle(.settingsSecondary)
                    }
                    Text("Verifying files before running them.").foregroundStyle(.secondary)
                }
            case .preparing:
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Getting the model ready…").foregroundStyle(.settingsSecondary)
                    }
                    Text("We’ll notify you when it’s ready.").foregroundStyle(.secondary)
                }
            case .installed:
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Label("\(model.localModel.name) downloaded", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.settingsSecondary).lineLimit(1)
                        Spacer(minLength: 0)
                        if !setup {
                            Button("Delete Download…") { confirmDelete = true }
                                .buttonStyle(.link).font(.system(size: 12, design: .rounded))
                                .foregroundStyle(.red).fixedSize()
                        }
                    }
                    Text("Works offline. No API key needed.").foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red).lineLimit(2).help(message)
            }
        }
    }
}
