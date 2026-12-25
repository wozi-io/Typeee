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
    @State private var problem: Problem?
    @State private var result: ProviderTestResult?
    @State private var advanced = false
    @State private var showAppleHelp = false
    @State private var keyIdentity = ""
    @State private var choosingFile = false
    @State private var savedDrafts = ProviderDrafts()
    @FocusState private var focus: Field?

    private enum Field { case server, key }

    private struct Problem: Equatable {
        let message: String
        var needsNewKey = false

        init(_ message: String) { self.message = message }

        init(_ error: Error) {
            message = error.localizedDescription
            switch error as? ProviderError {
            case .unauthorized, .invalidKey, .keyExpired: needsNewKey = true
            default: break
            }
        }
    }

    init(model: AppModel, setup: Bool) {
        self.model = model
        self.setup = setup
        _preset = State(initialValue: model.preset)
        _draft = State(initialValue: model.provider)
        _advanced = State(initialValue: !setup && !model.provider.extraJSON.isEmpty)
    }

    var body: some View {
        if setup {
            // Two separate views, so the button can stay put while the fields slide.
            respondingToChanges(setupForm).setupStep(model)
            MainButton(label: buttonLabel) { submit() }.disabled(!canTest).setupButton()
        } else {
            respondingToChanges(settingsForm)
        }
    }

    private func respondingToChanges(_ form: some View) -> some View {
        form
        .font(.system(size: 13, design: .rounded))
        .onAppear {
            if preset == .local {
                model.selectLocalModel(LocalModel.selected(for: draft.model, fallback: model.defaultLocalModel))
            } else {
                model.refreshLocalModel()
            }
            focusFirstField()
            // A first setup has no key yet. Coming back from practice does.
            guard !setup || model.connected, model.provider.kind.usesServerSettings,
                  model.provider.keyFile == nil else { return }
            keyIdentity = model.provider.identity
            if !keyIdentity.isEmpty {
                do { apiKey = try model.credentials.read(keyIdentity) }
                catch { problem = Problem(error) }
            }
        }
        .onDisappear {
            loading?.cancel()
            apiKey = ""
            keyIdentity = ""
            savedDrafts.clear()
            result = nil
            if !model.localDownload.busy, model.provider.kind == .local {
                model.selectLocalModel(LocalModel.selected(for: model.provider.model, fallback: model.defaultLocalModel))
            }
        }
        .onChange(of: apiKey) { result = nil }
        .onChange(of: draft) { result = nil }
        .onChange(of: preset) { oldPreset, newPreset in
            savedDrafts.save(
                ProviderDrafts.Entry(settings: draft, apiKey: apiKey, keyIdentity: keyIdentity, advanced: advanced),
                for: oldPreset
            )
            showAppleHelp = false
            result = nil
            problem = nil
            if let cached = savedDrafts.entry(for: newPreset) {
                draft = cached.settings
                apiKey = cached.apiKey
                keyIdentity = cached.keyIdentity
                advanced = cached.advanced
            } else if newPreset == model.preset, !setup || model.connected {
                draft = model.provider
                advanced = !setup && !model.provider.extraJSON.isEmpty
                if model.provider.kind.usesServerSettings, model.provider.keyFile == nil {
                    let identity = model.provider.identity
                    keyIdentity = identity
                    if !identity.isEmpty {
                        do { apiKey = try model.credentials.read(identity) }
                        catch { apiKey = ""; problem = Problem(error) }
                    } else {
                        apiKey = ""
                    }
                } else {
                    apiKey = ""
                    keyIdentity = ""
                }
            } else {
                var fresh = newPreset.defaults
                fresh.instructions = model.provider.instructions
                draft = fresh
                apiKey = ""
                keyIdentity = ""
                advanced = false
            }
            if newPreset == .local {
                model.selectLocalModel(LocalModel.selected(for: draft.model, fallback: model.defaultLocalModel))
            }
            focusFirstField()
        }
        .onChange(of: model.localDownload) { previous, current in
            if current != .installed, preset == .local { result = nil }
            // Test as soon as the download is ready, so setup goes straight to Continue.
            if previous.busy, current == .installed, preset == .local, loading == nil, result == nil { submit() }
        }
        .onChange(of: appleIssue) {
            if appleIssue != nil {
                loading?.cancel()
                result = nil
            }
            problem = nil
        }
        .onChange(of: draft.identity) {
            // A key typed for one endpoint must never follow an edit to the URL or region.
            if keyIdentity != draft.identity {
                apiKey = ""
                keyIdentity = ""
            }
            problem = nil
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { choice in
            guard case .success(let file) = choice else { return }
            apiKey = ""
            problem = nil
            draft.keyFile = file.path
        }
        // Tools usually keep keys in hidden folders, such as ~/.config.
        .fileDialogBrowserOptions(.includeHiddenFiles)
        .fileDialogDefaultDirectory(keyFolder)
    }

    /// Setup has one thing to fill in next, so put the cursor there.
    private func focusFirstField() {
        guard setup, draft.kind.usesServerSettings else { return }
        focus = preset == .custom ? .server : .key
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

    private var setupSubtitle: String {
        switch preset {
        case .local:
            if model.localBlocker == nil {
                return "This AI corrects your text.\nRuns on your Mac — free, with no account or API key."
            }
            return "This AI corrects your text.\nNo API key? Choose Apple Foundation Models."
        case .foundationModels:
            return "This AI corrects your text.\nBuilt into macOS — no account or API key needed."
        case .codex, .claudeCode:
            return "This AI corrects your text.\nUses your local \(preset.rawValue) sign-in."
        case .bedrock:
            return "This AI corrects your text.\nEnter your AWS region, API key and model ID."
        case .custom:
            return "This AI corrects your text.\nEnter your server address and model."
        case .openAI, .openRouter:
            return "This AI corrects your text.\nEnter your \(preset.rawValue) API key to connect."
        }
    }

    private var setupForm: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupHeader(title: SetupHeader.title(for: .provider), subtitle: setupSubtitle)
                .frame(maxWidth: .infinity)
            VStack(spacing: 0) {
                Row("Provider") { providerMenu }
                fieldDivider
                if preset == .local {
                    LocalModelPanel(model: model, selectedModelID: $draft.model, setup: true)
                } else if preset == .foundationModels {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "lock.shield").accessibilityHidden(true)
                        Text("Built into macOS. Your text stays on this Mac, and\nonce the model is ready, it works offline.")
                            .fixedSize()
                        Spacer(minLength: 0)
                        HelpLink { showAppleHelp = true }
                            .accessibilityLabel("Setup Help").help("Setup Help")
                            .popover(isPresented: $showAppleHelp) { AppleModelHelp(finish: "Continue") }
                    }
                    .font(.system(size: 12, design: .rounded)).foregroundStyle(.secondary).padding(10)
                } else if let cli = draft.kind.cli {
                    CLIFields(cli: cli, model: $draft.model).id(cli)
                } else {
                    serverFields
                }
            }
            .settingsWell()
            .disabled(loading != nil).opacity(loading == nil ? 1 : 0.45)
            .padding(.top, 14)
            setupNotes.font(.system(size: 11, design: .rounded)).padding(.horizontal, 10).padding(.top, 8)
        }
        .frame(width: 380).padding(.top, 94)
    }

    /// The line beside Advanced says what to do or how the test went. The line below says where text goes.
    private var setupNotes: some View {
        VStack(alignment: .leading, spacing: 6.5) {
            if let issue = appleIssue {
                HStack(spacing: 10) {
                    let message = issue == .notReady
                        ? (problem == nil
                            ? "Model not ready. Match Siri’s language and variant to your Mac’s."
                            : "Still unavailable. If the languages match, allow time for the download on Wi-Fi and power.")
                        : issue.rawValue
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if issue == .disabled || issue == .notReady {
                        Link("Siri Settings…", destination: AppleModelHelp.siriSettings).fixedSize()
                    } else if issue == .unsupported {
                        Link("Requirements ↗", destination: URL(string: "https://support.apple.com/121115")!).fixedSize()
                    }
                }.frame(minHeight: 24)
            } else if let cli = draft.kind.cli, problem == nil, loading == nil, result == nil {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(destination) No API key needed.\nIf signed out, run \(cli.loginCommand) in Terminal.")
                        .foregroundStyle(.secondary).lineSpacing(1).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    cliTimingHint
                }
            } else if preset == .local, model.localDownload.busy {
                Text("You can close this window. The download keeps going.")
                    .foregroundStyle(.secondary).frame(minHeight: 24, alignment: .leading)
            } else if (preset != .foundationModels && preset != .local) || problem != nil || loading != nil || result != nil {
                HStack(spacing: 10) {
                    setupStatus
                    Spacer(minLength: 0)
                    if draft.kind.usesServerSettings {
                        Button("Advanced…") { advanced = true }
                            .settingsButton().font(.system(size: 13, design: .rounded))
                            .disabled(loading != nil).opacity(loading == nil ? 1 : 0.45)
                            .popover(isPresented: $advanced) { options }
                    }
                }.frame(minHeight: 24)
                if let problem, problem.needsNewKey, let link = preset.keyPage, let url = URL(string: link) {
                    Link("Get a new key from \(preset.rawValue) ↗", destination: url).padding(.leading, 18)
                } else if preset.keyPage != nil || problem != nil || loading != nil || result != nil {
                    let reply = result.map { "It replied “\($0.sample)”" }
                    // A second line would touch the main button, so a long name gives way to the reply.
                    ViewThatFits(in: .horizontal) {
                        Text([destination, reply].compactMap { $0 }.joined(separator: " "))
                        Text(reply ?? destination)
                    }.foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder private var setupStatus: some View {
        if let problem {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.circle.fill")
                Text(problem.message).lineLimit(2).fixedSize(horizontal: false, vertical: true).help(problem.message)
            }.foregroundStyle(.red).accessibilityElement(children: .combine)
        } else if loading != nil || result != nil {
            testStatus
        } else if let link = preset.keyPage, let url = URL(string: link) {
            Link("Get a key from \(preset.rawValue) ↗", destination: url)
        } else {
            Text(destination).foregroundStyle(.secondary)
        }
    }

    private var destination: String {
        switch preset {
        case .foundationModels, .local: "Your text stays on this Mac."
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
            if preset == .local {
                VStack(spacing: 0) { LocalModelPanel(model: model, selectedModelID: $draft.model, setup: false) }
                    .settingsWell().disabled(loading != nil).padding(.top, 17)
                if model.localDownload.busy {
                    Text("You can close this window. The download keeps going.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                }
            } else if preset == .foundationModels {
                Text("Built into macOS. No API key needed.").foregroundStyle(.secondary).padding(.top, 4)
                if let issue = appleIssue {
                    HStack {
                        Text(issue.rawValue).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Setup Help") { showAppleHelp = true }
                            .buttonStyle(.link)
                            .popover(isPresented: $showAppleHelp) { AppleModelHelp(finish: "Connect") }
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
            if let problem {
                Text(problem.message).foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
            }
            HStack(spacing: 8) {
                if problem == nil {
                    testStatus
                }
                Spacer(minLength: 0)
                Button(preset == .local && model.localDownload.busy ? "Close" : "Cancel") {
                    loading?.cancel()
                    dismiss()
                }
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
            ProviderTestIndicator(result: result, setup: setup) {
                submit(retest: true)
            }
        } else if let loading {
            ProviderTestTimer()
            if setup {
                Button("Stop") { loading.cancel() }.settingsButton()
                    .font(.system(size: 13, design: .rounded)).keyboardShortcut(.cancelAction)
            }
        } else if draft.kind.cli != nil {
            cliTimingHint
        }
    }

    static func actionTitle(
        loading: Bool, preset: Preset, download: LocalDownload, localInstalled: Bool,
        downloadBytes: Int64, downloadSize: String, appleIssue: AppleModelIssue?, hasResult: Bool, setup: Bool
    ) -> String {
        if loading { return "Testing…" }
        if preset == .local, download != .installed {
            switch download {
            case .downloading: return "Downloading…"
            case .verifying, .preparing: return "Preparing…"
            case .failed where localInstalled: return "Try Again"
            default:
                return downloadBytes > 0 ? "Download \(downloadSize)" : "Verify Download"
            }
        }
        if appleIssue != nil { return "Check Again" }
        return !hasResult ? "Test" : setup ? "Continue" : "Connect"
    }

    private var buttonLabel: String {
        Self.actionTitle(
            loading: loading != nil, preset: preset, download: model.localDownload,
            localInstalled: model.localInstalled, downloadBytes: model.localDownloadBytes,
            downloadSize: model.localDownloadSize, appleIssue: appleIssue,
            hasResult: result != nil, setup: setup
        )
    }

    private var canTest: Bool {
        guard loading == nil, preset.matches(draft) else { return false }
        if preset == .local { return model.localBlocker == nil && !model.localDownload.busy }
        if !draft.kind.usesServerSettings { return true }
        if preset == .custom && draft.identity.isEmpty { return false }
        return !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (preset == .custom || !apiKey.isEmpty || draft.keyFile != nil)
    }

    @ViewBuilder private var serverFields: some View {
        if preset == .custom {
            field("Server address", "https://", $draft.baseURL).focused($focus, equals: .server)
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
                    .focused($focus, equals: .key).accessibilityLabel("API key")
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
                Button("Paste a Key") { draft.keyFile = nil; problem = nil }
            }
        } label: { MenuChevron(symbol: "chevron.down").contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Choose where the API key comes from")
            .accessibilityValue(draft.keyFile == nil ? "Pasted key" : "File")
            .help("Paste a key, or read one that another tool keeps renewed in a file.")
    }

    private var fieldDivider: some View { FieldDivider() }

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
        if preset == .local, model.localDownload != .installed {
            problem = nil
            model.downloadLocalModel()
            return
        }
        var settings = draft
        settings.model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.baseURL = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.baseURL.hasSuffix("/chat/completions") { settings.baseURL.removeLast("/chat/completions".count) }
        problem = nil
        let key: String
        do {
            key = settings.keyFile == nil ? apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                : try model.key(for: settings)
        } catch {
            result = nil
            problem = Problem(error)
            return
        }
        guard settings.keyFile != nil || key.isEmpty || (!settings.identity.isEmpty && keyIdentity == settings.identity) else {
            apiKey = ""
            problem = Problem("Enter the key for this server.")
            return
        }
        if !retest, result != nil, appleIssue == nil {
            do {
                try model.connect(settings, preset: preset, key: key)
                if !setup { dismiss() }
            } catch {
                problem = Problem(error)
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
                if !Task.isCancelled { problem = Problem(error) }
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
    let setup: Bool
    let retest: () -> Void

    private var color: Color {
        switch result.speed {
        case .fast: .green
        case .moderate: .secondary
        case .slow: .orange
        }
    }

    @ViewBuilder private var retestButton: some View {
        if setup {
            Button("Test Again", action: retest).settingsButton().font(.system(size: 13, design: .rounded))
        } else {
            Button("Test Again", action: retest).buttonStyle(.link)
        }
    }

    var body: some View {
        HStack(spacing: setup ? 10 : 8) {
            HStack(spacing: setup ? 7 : 5) {
                Image(systemName: result.speed == .slow ? "clock.badge.exclamationmark" : "checkmark.circle.fill")
                    .foregroundStyle(color)
                Text("\(result.time) · \(result.speed.rawValue)").monospacedDigit().fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Test passed. \(result.sample) \(result.time). \(result.speed.rawValue).")
            .help("Test passed. \(result.sample)\nFull sample response time. Fast up to 1.5 seconds, moderate up to 3 seconds. For slow results, try another model or provider.")
            retestButton.fixedSize().help("Send the same sample again and replace this timing.")
        }
    }
}

struct FieldDivider: View {
    var body: some View { Color.clear.frame(height: 1).settingsDivider(inset: 10) }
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
        FieldDivider()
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
    /// The main button after a successful test.
    let finish: String
    static let siriSettings = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("If the model isn’t ready").font(.headline)
            Text("In **System Settings → General → Language & Region**, check the first preferred language. Leave Region unchanged.")
            Text("In **Siri Settings → Language**, choose the same variant. For example, if your Mac uses English (US), choose English (United States) for Siri.")
            if #unavailable(macOS 27) {
                Text("On macOS 26, turn on Apple Intelligence in **Apple Intelligence & Siri**.")
            }
            Text("Keep your Mac on Wi-Fi and power while the model downloads. Click **Check Again** or **Test**, then **\(finish)** when the sample succeeds.")
            Link("Siri Settings…", destination: Self.siriSettings)
        }
        .font(.system(size: 13, design: .rounded))
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 340)
    }
}

/// Holds unsaved per-provider edits while the user switches providers inside one form session.
struct ProviderDrafts {
    struct Entry: Equatable {
        let settings: ProviderSettings
        let apiKey: String
        let keyIdentity: String
        let advanced: Bool
    }

    private var storage: [Preset: Entry] = [:]

    mutating func save(_ entry: Entry, for preset: Preset) {
        storage[preset] = entry
    }

    func entry(for preset: Preset) -> Entry? {
        storage[preset]
    }

    mutating func clear() {
        storage.removeAll()
    }
}

