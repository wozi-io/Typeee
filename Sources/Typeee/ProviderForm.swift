import SwiftUI
import TypeeeCore

struct ProviderForm: View {
    let model: AppModel
    let setup: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var preset: Preset
    @State private var draft: ProviderSettings
    @State private var apiKey = ""
    @State private var loading: Task<Void, Never>?
    @State private var alert: String?
    @State private var result: ProviderTestResult?
    @State private var advanced = false
    @State private var showAppleHelp = false
    @State private var keyIdentity = ""
    @State private var choosingFile = false

    init(model: AppModel, setup: Bool) {
        self.model = model
        self.setup = setup
        _preset = State(initialValue: model.preset)
        _draft = State(initialValue: model.provider)
        _advanced = State(initialValue: !setup && !model.provider.extraJSON.isEmpty)
    }

    var body: some View {
        Group {
            if setup { setupForm } else { settingsForm }
        }
        .font(.system(size: 13, design: .rounded))
        .onAppear {
            guard !setup, model.provider.kind.usesServerSettings, model.provider.keyFile == nil else { return }
            keyIdentity = model.provider.identity
            if !keyIdentity.isEmpty {
                do { apiKey = try model.credentials.read(keyIdentity) }
                catch { alert = error.localizedDescription }
            }
        }
        .onDisappear { loading?.cancel(); apiKey = ""; result = nil }
        .onChange(of: apiKey) { result = nil }
        .onChange(of: draft) { result = nil }
        .onChange(of: preset) {
            apiKey = ""
            keyIdentity = ""
            advanced = false
            showAppleHelp = false
            result = nil
            alert = nil
            draft = preset.defaults
            draft.instructions = model.provider.instructions
        }
        .onChange(of: appleIssue) {
            if appleIssue != nil {
                loading?.cancel()
                result = nil
            }
            alert = nil
        }
        .onChange(of: draft.identity) {
            // A key typed for one endpoint must never follow an edit to the URL or region.
            apiKey = ""
            alert = nil
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { choice in
            guard case .success(let file) = choice else { return }
            apiKey = ""
            alert = nil
            draft.keyFile = file.path
        }
        // Tools usually keep keys in hidden folders, such as ~/.config.
        .fileDialogBrowserOptions(.includeHiddenFiles)
        .fileDialogDefaultDirectory(keyFolder)
    }

    private var keyFolder: URL {
        if let file = draft.keyFile { return URL(filePath: file).deletingLastPathComponent() }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let raycast = home.appending(path: ".config/raycast/ai")
        return FileManager.default.fileExists(atPath: raycast.path) ? raycast : home
    }

    private var picker: some View {
        Picker("Provider", selection: $preset) {
            ForEach(Preset.allCases) { choice in
                if choice == .codex || choice == .custom { Divider() }
                Text(choice.rawValue).tag(choice)
            }
        }.labelsHidden().fixedSize()
    }

    private var providerMenu: some View {
        SettingsMenu(title: "AI provider", value: preset == .custom ? "Other" : preset.rawValue) {
            picker.pickerStyle(.inline)
        }
    }

    private var setupForm: some View {
        VStack(spacing: 0) {
            Well {
                Row("Provider") {
                    providerMenu
                }
                if preset == .foundationModels {
                    Divider().padding(.horizontal, 10)
                    Label {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Your text stays on this Mac. Once the model is ready, you can proofread offline without an API key.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Setup Help") { showAppleHelp = true }
                                .buttonStyle(.link)
                                .popover(isPresented: $showAppleHelp) { AppleModelHelp() }
                        }
                    } icon: { Image(systemName: "lock.shield").foregroundStyle(.secondary) }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                } else if let cli = draft.kind.cli {
                    fieldDivider
                    CLIFields(cli: cli, model: $draft.model).id(cli)
                } else {
                    serverFields
                }
            }
            .disabled(loading != nil)
            HStack(spacing: 6) {
                if let issue = appleIssue {
                    let message = issue == .notReady
                        ? (alert == nil
                            ? "Model not ready. Match Siri’s language and variant to your Mac’s."
                            : "Still unavailable. If the languages match, allow time for the download on Wi-Fi and power.")
                        : issue.rawValue
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if let alert {
                    Label(alert, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                        .lineLimit(2).help(alert)
                } else if loading != nil || result != nil {
                    testStatus
                } else if let cli = draft.kind.cli {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(destination) No API key needed.\nIf signed out, run \(cli.loginCommand) in Terminal.")
                            .textSelection(.enabled)
                        cliTimingHint
                    }
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if let link = preset.keyPage, let url = URL(string: link) {
                    Link("Get a key from " + preset.rawValue, destination: url)
                }
                Spacer(minLength: 0)
                if appleIssue == .disabled || appleIssue == .notReady {
                    Link("Siri Settings…", destination: AppleModelHelp.siriSettings)
                        .fixedSize()
                } else if appleIssue == .unsupported {
                    Link("Requirements ↗", destination: URL(string: "https://support.apple.com/121115")!)
                        .fixedSize()
                } else if draft.kind.usesServerSettings {
                    Button("Advanced…") { advanced = true }
                        .buttonStyle(.link).disabled(loading != nil)
                        .popover(isPresented: $advanced) { options }
                }
            }
            .font(.system(size: 11, design: .rounded))
            .frame(height: draft.kind.cli != nil ? 58 : draft.kind.usesServerSettings ? 24 : 40)
            .padding(.horizontal, 8)
            Spacer(minLength: 1)
            MainButton(label: buttonLabel) { submit() }
                .disabled(!canTest).padding(.bottom, 28)
        }
    }

    private var destination: String {
        switch preset {
        case .foundationModels: "Your text stays on this Mac."
        case .codex: "Codex CLI sends your text to OpenAI."
        case .claudeCode: "Claude Code sends your text to its provider."
        case .custom: "Your text goes directly to this server."
        default: "\(preset.rawValue) receives the text you fix."
        }
    }

    private var settingsForm: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("AI provider").bold()
                Spacer()
                providerMenu.disabled(loading != nil)
            }.frame(height: 20)
            Text(destination).foregroundStyle(.settingsSecondary).padding(.top, 3)
            if preset == .foundationModels {
                Text("No API key needed.").foregroundStyle(.secondary).padding(.top, 4)
                if let issue = appleIssue {
                    HStack {
                        Text(issue.rawValue).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Setup Help") { showAppleHelp = true }
                            .buttonStyle(.link).popover(isPresented: $showAppleHelp) { AppleModelHelp() }
                    }.padding(.top, 12)
                }
            } else if let cli = draft.kind.cli {
                VStack(spacing: 0) {
                    CLIFields(cli: cli, model: $draft.model).id(cli)
                }
                .settingsWell().disabled(loading != nil).padding(.top, 17)
                Text("No API key needed. If signed out, run \(cli.loginCommand) in Terminal.")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            } else {
                VStack(spacing: 0) { serverFields }
                    .settingsWell().disabled(loading != nil).padding(.top, 17)
                HStack {
                    if let link = preset.keyPage, let url = URL(string: link) {
                        Link("Get an API key ↗", destination: url)
                    }
                    Spacer()
                    Button { advanced.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: advanced ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            Text("Advanced").bold()
                        }
                    }.buttonStyle(.plain).disabled(loading != nil)
                        .accessibilityValue(advanced ? "Expanded" : "Collapsed")
                }.frame(height: 18).padding(.top, 11)
                if advanced {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Extra request options (JSON)").padding(.horizontal, 12)
                        ZStack(alignment: .topLeading) {
                            if draft.extraJSON.isEmpty {
                                Text("{}").foregroundStyle(.secondary).padding(.leading, 5).allowsHitTesting(false)
                            }
                            TextEditor(text: $draft.extraJSON)
                                .scrollContentBackground(.hidden)
                                .autocorrectionDisabled()
                                .accessibilityLabel("Extra request options (JSON)")
                                .accessibilityHint("Enter a JSON object. Keep credentials in the API key field.")
                        }.font(.system(.body, design: .monospaced)).padding(.horizontal, 7)
                    }
                    .padding(.vertical, 12).frame(height: 98).settingsWell()
                    .disabled(loading != nil).padding(.top, 13)
                }
                if preset == .bedrock {
                    Text(draft.keyFile == nil
                         ? "Long-term keys expire on the date you choose in AWS. Give them only the permissions they need."
                         : "Typeee reads the newest short-term key for this region from the file each time. Another tool must renew it.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                }
            }
            Spacer(minLength: 20)
            if let alert {
                Text(alert).foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
            }
            HStack(spacing: 8) {
                if alert == nil {
                    testStatus
                }
                Spacer(minLength: 0)
                Button("Cancel") { loading?.cancel(); dismiss() }
                    .controlSize(.large).keyboardShortcut(.cancelAction)
                Button(buttonLabel) { submit() }
                    .sheetAction().keyboardShortcut(.defaultAction).disabled(!canTest)
            }.frame(height: 28)
        }
        .fixedSize(horizontal: false, vertical: true)
        .settingsSheet()
    }

    private var appleIssue: AppleModelIssue? {
        preset == .foundationModels ? ProviderClient.appleModelIssue : nil
    }

    private var cliTimingHint: some View {
        Label("CLI startup adds time to each fix.", systemImage: "clock")
            .font(.callout).foregroundStyle(.secondary)
            .help("Each fix starts the command and waits for the full reply. Test to measure a short sample.")
    }

    @ViewBuilder private var testStatus: some View {
        if let result {
            ProviderTestIndicator(result: result, showSample: setup) {
                submit(retest: true)
            }
        } else if let loading {
            ProviderTestTimer()
            if setup {
                Button("Stop") { loading.cancel() }.buttonStyle(.link).keyboardShortcut(.cancelAction)
            }
        } else if draft.kind.cli != nil {
            cliTimingHint
        }
    }

    private var buttonLabel: String {
        if loading != nil { return "Testing…" }
        if appleIssue != nil { return "Check Again" }
        return result == nil ? "Test" : "Connect"
    }

    private var canTest: Bool {
        guard loading == nil, preset.matches(draft) else { return false }
        if !draft.kind.usesServerSettings { return true }
        if preset == .custom && draft.identity.isEmpty { return false }
        return !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (preset == .custom || !apiKey.isEmpty || draft.keyFile != nil)
    }

    @ViewBuilder private var serverFields: some View {
        if setup { fieldDivider }
        if preset == .custom {
            field("Server address", "https://", $draft.baseURL)
            fieldDivider
            if !setup {
                field("Model", "Required", $draft.model)
                fieldDivider
            }
        } else if preset == .bedrock {
            field("Region", "us-east-1", $draft.region)
            fieldDivider
        }
        Row("API key") {
            if let file = draft.keyFile {
                Text((file as NSString).abbreviatingWithTildeInPath)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(file)
            } else {
                SecureField(preset == .custom ? "If it needs one" : "Paste your key", text: Binding(
                    get: { apiKey }, set: { keyIdentity = draft.identity; apiKey = $0 }
                ))
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                    .accessibilityLabel("API key")
            }
            if preset == .bedrock { keySource }
        }
        if setup || preset != .custom {
            fieldDivider
            field(preset == .bedrock ? "Model ID" : "Model", "Required", $draft.model)
        }
    }

    private var keySource: some View {
        Menu {
            Button(draft.keyFile == nil ? "Read from a File…" : "Choose Another File…") { choosingFile = true }
            if draft.keyFile != nil {
                Button("Paste a Key") { draft.keyFile = nil; alert = nil }
            }
        } label: { MenuChevron(symbol: "chevron.down").contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Choose where the API key comes from")
            .accessibilityValue(draft.keyFile == nil ? "Pasted key" : "File")
            .help("Paste a key, or read one that another tool keeps renewed in a file.")
    }

    private var fieldDivider: some View { Divider().padding(.horizontal, 10) }

    private func field(_ title: String, _ hint: String, _ value: Binding<String>) -> some View {
        Row(title) {
            TextField(hint, text: value).textFieldStyle(.plain).multilineTextAlignment(.trailing).accessibilityLabel(title)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Extra request options").font(.headline)
            Text("Enter a JSON object. Keep credentials in the API key field.").font(.footnote)
            TextEditor(text: $draft.extraJSON).font(.system(.body, design: .monospaced))
                .frame(height: 110).padding(6).background(.background, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Extra request options (JSON)")
            HStack { Spacer(); Button("Done") { advanced = false } }
        }
        .padding(16).frame(width: 320)
    }

    private func submit(retest: Bool = false) {
        guard canTest else { return }
        var settings = draft
        settings.model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.baseURL = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.baseURL.hasSuffix("/chat/completions") { settings.baseURL.removeLast("/chat/completions".count) }
        alert = nil
        let key: String
        do {
            key = settings.keyFile == nil ? apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                : try model.key(for: settings)
        } catch {
            result = nil
            alert = error.localizedDescription
            return
        }
        guard settings.keyFile != nil || key.isEmpty || (!settings.identity.isEmpty && keyIdentity == settings.identity) else {
            apiKey = ""
            alert = "Enter the key for this server."
            return
        }
        if !retest, result != nil, appleIssue == nil {
            do {
                try model.connect(settings, preset: preset, key: key)
                if !setup { dismiss() }
            } catch {
                alert = error.localizedDescription
            }
            return
        }
        result = nil
        loading = Task {
            defer { loading = nil }
            do {
                try settings.validate(key: key)
                let sample = try await model.test(settings, preset: preset, key: key)
                guard appleIssue == nil else { return }
                result = sample
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { alert = error.localizedDescription }
            }
        }
    }
}

private struct ProviderTestTimer: View {
    @State private var start = ContinuousClock.now

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let elapsed = start.duration(to: .now)
            let time = elapsed.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)))
            Label(elapsed > .seconds(3) ? "Still waiting · \(time)" : "\(time) elapsed", systemImage: "clock")
                .foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

private struct ProviderTestIndicator: View {
    let result: ProviderTestResult
    let showSample: Bool
    let retest: () -> Void

    private var color: Color {
        switch result.speed {
        case .fast: .green
        case .moderate: .secondary
        case .slow: .orange
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: result.speed == .slow ? "clock.badge.exclamationmark" : "checkmark.circle.fill")
                    .foregroundStyle(color)
                if showSample {
                    Text(result.sample).lineLimit(1).foregroundStyle(.secondary)
                }
                Text("\(result.time) · \(result.speed.rawValue)").monospacedDigit().fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Test passed. \(result.sample) \(result.time). \(result.speed.rawValue).")
            .help("Test passed. \(result.sample)\nFull sample response time. Fast up to 1.5 seconds, moderate up to 3 seconds. For slow results, try another model or provider.")
            Button("Test Again", action: retest)
                .buttonStyle(.link).fixedSize()
                .help("Send the same sample again and replace this timing.")
        }
    }
}

private struct MenuChevron: View {
    // Up and down arrows pick a value. A single down arrow opens a menu of actions.
    var symbol = "chevron.up.chevron.down"
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 20)
            .background(.primary.opacity(0.085), in: Circle())
    }
}

private struct CLIFields: View {
    let cli: ProviderCLI
    @Binding var model: String
    @State private var executable: URL?
    @State private var searched = false
    @State private var suggestions: [String] = []
    @State private var enteringID = false
    @FocusState private var editingModel: Bool

    private var installURL: URL {
        cli == .codex ? URL(string: "https://developers.openai.com/codex/cli/")!
            : URL(string: "https://code.claude.com/docs/en/setup")!
    }

    private var selection: Binding<String> {
        Binding(get: { model }, set: { model = $0; enteringID = false })
    }

    private func locate() async {
        executable = await cli.locate()
        searched = true
    }

    private func label(_ id: String) -> String {
        if id.isEmpty { return "CLI default" }
        return cli == .claude && suggestions.contains(id) ? id.capitalized : id
    }

    var body: some View {
        Row("Command") {
            if let executable {
                Text((executable.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(executable.path).textSelection(.enabled)
            } else if searched {
                Link("Install \(cli.name) ↗", destination: installURL)
                    .help("Typeee couldn’t find \(cli.rawValue) on your shell’s PATH or in the usual install folders.")
            } else {
                Text("Looking…").foregroundStyle(.secondary)
            }
        }
        .task { await locate() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await locate() }
        }
        .task(id: executable) {
            suggestions = []
            guard executable != nil else { return }
            let models = await cli.suggestedModels()
            if !Task.isCancelled { suggestions = models }
        }
        Divider().padding(.horizontal, 10)
        Row("Model") {
            if enteringID {
                TextField("CLI default", text: $model)
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).autocorrectionDisabled()
                    .focused($editingModel).accessibilityLabel("Model ID")
                    .onAppear { editingModel = true }
            }
            Menu {
                Picker("Model", selection: selection) {
                    Text("CLI default").tag("")
                    if !model.isEmpty && !suggestions.contains(model) {
                        Text(model).tag(model)
                    }
                    ForEach(suggestions, id: \.self) { id in
                        Text(label(id)).tag(id)
                    }
                }.pickerStyle(.inline)
                Divider()
                Button("Enter model ID…") {
                    enteringID = true
                    editingModel = true
                }
            } label: {
                HStack(spacing: 10) {
                    if !enteringID {
                        Text(label(model)).lineLimit(1).truncationMode(.middle)
                    }
                    MenuChevron()
                }.contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Choose a model").accessibilityValue(label(model))
            .help("Choose a model or enter an ID. Test checks access using your CLI account.")
        }
    }
}

struct AppleModelHelp: View {
    static let siriSettings = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("If the model isn’t ready").font(.headline)
            Text("In **System Settings → General → Language & Region**, check the first preferred language. Leave Region unchanged.")
            Text("In **Siri Settings → Language**, choose the same variant. For example, if your Mac uses English (US), choose English (United States) for Siri.")
            if #unavailable(macOS 27) {
                Text("On macOS 26, turn on Apple Intelligence in **Apple Intelligence & Siri**.")
            }
            Text("Keep your Mac on Wi-Fi and power while the model downloads. Click **Check Again** or **Test**, then **Connect** when the sample succeeds.")
            Link("Siri Settings…", destination: Self.siriSettings)
        }
        .font(.system(size: 13, design: .rounded))
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 340)
    }
}

