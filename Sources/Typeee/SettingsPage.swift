import AppKit
import SwiftUI
import TypeeeCore

struct SettingsPage: View {
    @Bindable var model: AppModel
    @State private var detail: Detail?

    private enum Detail: String, Identifiable {
        case provider, style, dictionary, about
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        case debugLog
        #endif
        var id: Self { self }
    }

    static func height(for access: AccessStatus) -> CGFloat {
        let height: CGFloat = access == .working ? 396 : 516
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        return height + 42
        #else
        return height
        #endif
    }

    static var version: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0"
        #if TYPEEE_DISTRIBUTION
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let channel = UpdateChannel(Bundle.main.object(forInfoDictionaryKey: "TypeeeUpdateChannel") as? String)
        return channel.appName(version: version, build: build)
        #else
        // The checked-in build number is only a release floor, so it would mislead here.
        return "Typeee \(version) Local Build"
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Typeee Settings").bold()
                .padding(.leading, 87)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
                .settingsDivider(inset: 0)
            VStack(spacing: 14) {
                if model.access != .working { accessHelp }
                VStack(spacing: 0) {
                    row("Double-tap to fix") {
                        SettingsMenu(title: "Double-tap to fix", value: model.trigger.rawValue) {
                            Picker("Double-tap to fix", selection: $model.trigger) {
                                ForEach(TriggerKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.labelsHidden().pickerStyle(.inline)
                        }
                    }.settingsDivider()
                    let statusTitle = "Show fix status only in menu bar"
                    row(statusTitle) {
                        Toggle(statusTitle, isOn: $model.menuBarOnly)
                            .toggleStyle(.switch).labelsHidden().controlSize(.mini)
                    }.settingsDivider()
                    row("Open at login") {
                        if let error = model.loginError {
                            Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.trailing)
                        }
                        Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: model.changeLogin))
                            .toggleStyle(.switch).labelsHidden().controlSize(.mini)
                    }
                }.settingsWell()
                VStack(spacing: 0) {
                    navigation("AI provider", providerSummary, .provider)
                        .settingsDivider()
                    navigation("Writing style", model.provider.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                               ? "Default" : "Custom", .style)
                        .settingsDivider()
                    let dictionary = navigation("Personal dictionary", dictionarySummary, .dictionary)
                    #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                    dictionary.settingsDivider()
                    navigation("Debug Log", ReplacementLog.shared.isEnabled ? "On" : "Off", .debugLog)
                    #else
                    dictionary
                    #endif
                }.settingsWell()
            }
            .padding(.horizontal, 20).padding(.top, 20)
            HStack(spacing: 12) {
                Tile()
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.version).bold()
                    Text(accessStatus).font(.system(size: 11, design: .rounded)).foregroundStyle(.settingsSecondary)
                }
                Spacer()
                Button("About & Updates…") { detail = .about }.settingsButton()
            }.padding(.horizontal, 24).frame(height: 60).padding(.top, 8)
        }
        .padding(.bottom, 10)
        .task(id: model.provider.identity) { model.refreshDictionaryCount() }
        .sheet(item: $detail) { detail in
            switch detail {
            case .provider: ProviderForm(model: model, setup: false)
            case .style: WritingStyleSheet(model: model)
            case .dictionary: WordsSheet(model: model)
            #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
            case .debugLog: DebugLogSheet(log: .shared)
            #endif
            case .about: AboutSheet(model: model)
            }
        }
    }

    static func providerSummary(for model: AppModel) -> String {
        switch model.localDownload {
        case .downloading(let progress): return progress.summary
        case .verifying: return "Checking download…"
        case .preparing: return "Preparing local model…"
        default: break
        }
        switch model.preset {
        case .custom: return "Other"
        case .local: return "Local · \(model.localModel.name)"
        default: return model.preset.rawValue
        }
    }

    private var providerSummary: String { Self.providerSummary(for: model) }

    private var dictionarySummary: String {
        guard model.dictionaryEnabled else { return "Off" }
        return model.dictionaryCount.map(wordCount) ?? "Unavailable"
    }

    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(title).fixedSize()
            Spacer(minLength: 0)
            content()
        }
        .padding(.horizontal, 14).frame(height: 42)
        .contentShape(Rectangle())
    }

    private func navigation(_ title: String, _ value: String, _ destination: Detail) -> some View {
        Button {
            if destination == .dictionary { model.onDictionaryChange?() }
            detail = destination
        } label: {
            row(title) {
                Text(value).monospacedDigit().foregroundStyle(.settingsSecondary)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var accessStatus: String {
        switch model.access {
        case .working: "Can edit text in other apps"
        case .shortcutUnavailable: "Can’t detect your shortcut"
        case .broken, .missing: "Can’t edit text in other apps"
        }
    }

    private var accessHelp: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor).font(.system(size: 23)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(model.access == .shortcutUnavailable ? "Typeee can’t detect your shortcut" : "Typeee can’t read your text")
                    .bold()
                Text(model.access == .broken && !model.relaunchFailed
                     ? "Turn Typeee’s access off and back on in System Settings. If that fails, relaunch Typeee, then restart your Mac."
                     : model.accessHelp)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Open System Settings", action: model.requestAccess).settingsButton()
                    Button("Relaunch Typeee") { model.relaunch?() }.settingsButton()
                    if model.waitingForAccess {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }.labelStyle(.iconOnly).settingsButton().help("Show Typeee in Finder")
                    }
                }.padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 106)
        .settingsWell()
    }
}

extension ShapeStyle where Self == Color {
    static var settingsSecondary: Color { .primary.opacity(0.74) }
}

struct SettingsMenu<Content: View>: View {
    let title: String
    let value: String
    @ViewBuilder let content: Content

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 12) {
                Text(value)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .background(.primary.opacity(0.085), in: Circle())
            }
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(title).accessibilityValue(value)
    }
}

struct SettingsSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }.frame(height: 16)
    }
}

extension View {
    func settingsSheet() -> some View {
        // macOS keeps the opening height with .presentationSizing(.fitted), even as the form grows.
        font(.system(size: 13, design: .rounded))
            .padding(20).frame(width: 440)
            .background(Color(nsColor: .textBackgroundColor))
    }

    func settingsWell(radius: CGFloat = 12) -> some View {
        background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: radius))
    }

    func settingsDivider(inset: CGFloat = 14) -> some View {
        overlay(alignment: .bottom) {
            Rectangle().fill(.primary.opacity(0.055)).frame(height: 1).padding(.horizontal, inset)
        }
    }

    func settingsButton() -> some View {
        buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 6))
    }

    func sheetAction() -> some View {
        buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
    }
}

struct WritingStyleSheet: View {
    static let characterLimit = 2_000
    static let warningThreshold = 1_800

    let model: AppModel
    @State private var draft: String
    @State private var showPrompt = false
    @State private var editor = StyleEditor.Control()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    init(model: AppModel) {
        self.model = model
        _draft = State(initialValue: model.provider.instructions)
    }

    private var dirty: Bool { draft != model.provider.instructions }
    private var overLimit: Bool { draft.count > Self.characterLimit }
    private var nearLimit: Bool { draft.count >= Self.warningThreshold }

    private var counterColor: Color {
        if overLimit { return .red }
        if nearLimit { return colorScheme == .dark ? .orange : Color(red: 0.72, green: 0.32, blue: 0) }
        return .settingsSecondary
    }

    private var previewPrompt: String {
        var preview = model.provider
        preview.instructions = draft
        return model.learning ? preview.learningPrompt : preview.prompt
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Writing style").bold()
                Spacer()
                Button("Reset") {
                    if !editor.clear() { draft = "" }
                }
                .buttonStyle(.link).disabled(draft.isEmpty)
            }
            .frame(height: 16).padding(.bottom, 16)
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("Use British spelling. Keep my lowercase “i” in casual messages.")
                        .foregroundStyle(.secondary).padding(12).allowsHitTesting(false)
                }
                StyleEditor(text: $draft, control: editor)
            }.frame(height: 118).settingsWell()
            HStack {
                if overLimit {
                    Text("Keep instructions under 2,001 characters.")
                        .foregroundStyle(.red)
                }
                Spacer(minLength: 0)
                Text("\(draft.count.formatted()) / \(Self.characterLimit.formatted())")
                    .monospacedDigit().foregroundStyle(counterColor)
            }
            .font(.system(size: 11, design: .rounded))
            .frame(height: 14).padding(.top, 8)
            HStack(spacing: 8) {
                Button("View Full Prompt") { showPrompt = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $showPrompt) {
                        ScrollView {
                            Text(previewPrompt)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(width: 380, height: 320).padding(16)
                    }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .controlSize(.large).keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.provider.instructions = draft
                    dismiss()
                }
                .sheetAction().keyboardShortcut(.return, modifiers: .command)
                .disabled(overLimit)
            }.frame(height: 28).padding(.top, 16)
        }
        .settingsSheet()
        .interactiveDismissDisabled(dirty)
    }
}

/// Plain wrapped text editor whose programmatic Reset goes through NSTextView’s undo stack
/// so ⌘Z restores the previous text instead of crashing on a stale undo range.
struct StyleEditor: NSViewRepresentable {
    @Binding var text: String
    var control: Control?

    @MainActor
    final class Control {
        fileprivate(set) weak var view: NSTextView?

        /// Clears the text through NSTextView’s editing pipeline so ⌘Z cleanly undoes Reset.
        @discardableResult
        func clear() -> Bool {
            guard let view else { return false }
            let full = NSRange(location: 0, length: view.string.utf16.count)
            guard full.length > 0 else { return true }
            view.breakUndoCoalescing()
            guard view.shouldChangeText(in: full, replacementString: "") else { return false }
            view.replaceCharacters(in: full, with: "")
            view.didChangeText()
            view.breakUndoCoalescing()
            return true
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        weak var view: NSTextView?
        init(_ text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) { sync() }

        @objc func undoStateChanged(_ notification: Notification) {
            guard let view, notification.object as AnyObject? === view.undoManager else { return }
            sync()
        }

        private func sync() {
            guard let view, text.wrappedValue != view.string else { return }
            text.wrappedValue = view.string
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = NSTextView(frame: scroll.contentView.bounds)
        view.isRichText = false
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 7, height: 10)
        view.allowsUndo = true
        let font = NSFont.systemFont(ofSize: 13)
        view.font = NSFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 13)
        view.textColor = .labelColor
        view.string = text
        view.delegate = context.coordinator
        context.coordinator.view = view
        let center = NotificationCenter.default
        center.addObserver(context.coordinator, selector: #selector(Coordinator.undoStateChanged(_:)),
                           name: .NSUndoManagerDidUndoChange, object: nil)
        center.addObserver(context.coordinator, selector: #selector(Coordinator.undoStateChanged(_:)),
                           name: .NSUndoManagerDidRedoChange, object: nil)
        view.setAccessibilityLabel("Writing style")
        scroll.documentView = view
        control?.view = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.text = $text
        view.isEditable = context.environment.isEnabled
        if view.string != text {
            view.undoManager?.removeAllActions(withTarget: view)
            view.string = text
        }
    }
}

struct AboutSheet: View {
    @State private var showPrivacy = false
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var privacy: String {
        let destination = model.preset == .foundationModels || model.preset == .local
            ? "Your text, instructions and matching spellings stay on this Mac."
            : "\(model.preset == .custom ? "Your server" : model.preset.rawValue) receives the text you fix, your instructions and matching spellings."
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        let logging = ReplacementLog.shared.isEnabled
            ? "Debug Log saves original and corrected text on this Mac."
            : "Debug Log is off. You can delete any saved log in Settings."
        return destination + " Typeee saves settings, keys and your dictionary on this Mac. " + logging
        #else
        return destination + " Typeee saves settings, keys and your dictionary on this Mac. It keeps no correction history."
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(SettingsPage.version).bold()
                Spacer()
                Link("MIT license on GitHub ↗", destination: URL(string: "https://github.com/wozi-io/Typeee/blob/main/LICENSE")!)
            }
            HStack(alignment: .bottom, spacing: 6) {
                Text(privacy).foregroundStyle(.settingsSecondary).fixedSize(horizontal: false, vertical: true)
                Button("Privacy details", systemImage: "info.circle") { showPrivacy.toggle() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Privacy details")
                    .popover(isPresented: $showPrivacy) {
                        VStack(alignment: .leading, spacing: 8) {
                            if model.preset == .local {
                                Text("Hugging Face serves the one-time model download and can see your IP address. It never receives your text.")
                            } else if model.preset != .foundationModels {
                                Text("Your provider’s data policy applies to the text it receives.")
                            }
                            if let cli = model.provider.kind.cli {
                                Text("\(cli.name) handles sign-in and sends your text to its provider. CLI usage limits and logging settings apply.")
                            }
                            Text("Typeee stores keys in Keychain and encrypts your personal dictionary on this Mac.")
                            Text("GitHub hosts releases and can see your IP address and app version when checking for updates. Typeee sends no writing or system profile with update checks.")
                            Text("macOS may create diagnostics independently. Typeee doesn’t collect them.")
                        }
                        .fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 300)
                    }
            }.padding(.top, 13)
            Spacer(minLength: 16)
            #if TYPEEE_DISTRIBUTION
            SettingsSwitch(title: "Check for updates automatically", isOn: Binding(
                get: { model.updates.automatic }, set: model.updates.setAutomatic
            ))
            .disabled(model.working || model.updates.unavailable)
            #else
            Text("This local build uses GitHub Releases for manual updates.")
                .foregroundStyle(.secondary).font(.callout)
            #endif
            HStack {
                #if TYPEEE_DISTRIBUTION
                if model.updates.unavailable {
                    Text("Updates unavailable").foregroundStyle(.secondary)
                }
                #endif
                Spacer()
                Button("Done") { dismiss() }.sheetAction().keyboardShortcut(.defaultAction)
            }.frame(height: 28).padding(.top, 24)
        }
        .frame(minHeight: 176)
        .fixedSize(horizontal: false, vertical: true)
        .settingsSheet()
    }
}
