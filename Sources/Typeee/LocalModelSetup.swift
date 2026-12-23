import Synchronization
import SwiftUI
import TypeeeCore

/// Where the local model's one-time download stands.
enum LocalDownload: Equatable {
    case missing
    /// Fraction of the file received, from 0 to 1.
    case downloading(Double)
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

    /// What Download fetches now: the 11 MB runtime and the model, minus whatever is already here.
    var localDownloadSize: String {
        var bytes: Int64 = 0
        if !localStore.isRuntimeInstalled(localRuntime) { bytes += localRuntime.bytes }
        if !localStore.isInstalled(localModel) && !localStore.needsVerification(localModel) { bytes += localModel.bytes }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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

    /// Fetches the llama.cpp runtime from GitHub and the chosen Qwen3.5 model from Hugging Face,
    /// checks both against their pinned SHA-256 and installs them. A model file that is already
    /// there is only verified.
    func downloadLocalModel() {
        guard localDownloadTask == nil, localBlocker == nil else { return }
        let store = localStore, model = localModel, runtime = localRuntime, configuration = localDownloads
        let needsRuntime = !store.isRuntimeInstalled(runtime)
        let needsModel = !store.isInstalled(model) && !store.needsVerification(model)
        let total = (needsRuntime ? runtime.bytes : 0) + (needsModel ? model.bytes : 0)
        localDownload = total == 0 ? .verifying : .downloading(0)
        let lastStep = Atomic<Int>(-1)
        // Publish at most every half percent of the whole download, not on every network read.
        let report: @Sendable (Int64) -> Void = { done in
            guard total > 0 else { return }
            let step = Int(Double(min(done, total)) / Double(total) * 200)
            guard lastStep.exchange(step, ordering: .relaxed) != step else { return }
            Task { @MainActor in
                guard self.localDownload.busy else { return }
                self.localDownload = done >= total ? .verifying : .downloading(Double(step) / 200)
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
            } catch is CancellationError {
                localDownload = .missing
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

/// The local model's controls in Setup and Settings: model choice, attribution and download state.
struct LocalModelPanel: View {
    let model: AppModel
    @Binding var selectedModelID: String
    let setup: Bool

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
                    Text("Runs open-weight \(model.localModel.name) (Apache 2.0) via llama.cpp on this Mac. Not built into Typeee — downloads once, then works offline.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                status
            }
            .font(.system(size: 12, design: .rounded))
            .padding(10)
        }
    }

    @ViewBuilder private var status: some View {
        if let blocker = model.localBlocker {
            Label(blocker.rawValue, systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            switch model.localDownload {
            case .missing:
                Text("\(model.localDownloadSize) download from GitHub and Hugging Face. Typeee verifies every file before running it.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .downloading(let fraction):
                HStack(spacing: 8) {
                    ProgressView(value: fraction).progressViewStyle(.linear)
                        .accessibilityLabel("Downloading the local model")
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                        .foregroundStyle(.secondary).frame(minWidth: 34, alignment: .trailing)
                    Button("Cancel") { model.cancelLocalDownload() }
                        .buttonStyle(.link).font(.system(size: 12, design: .rounded))
                }
            case .verifying:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking the download…").foregroundStyle(.secondary)
                }
            case .preparing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Getting the model ready. The first start takes a little longer.").foregroundStyle(.secondary)
                }
            case .installed:
                Label("\(model.localModel.name) downloaded. No API key needed.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
