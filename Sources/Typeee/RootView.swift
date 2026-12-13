import AppKit
import SwiftUI
import TypeeeCore

@MainActor
func artwork(_ name: String, size: CGFloat) -> NSImage {
    let image = typeeeImage(name)
    image.size = NSSize(width: size, height: size)
    return image
}

struct Tile: View {
    var size: CGFloat = 80
    var fixed = false
    var body: some View {
        Image(nsImage: artwork("AppIcon" + String(Int(size)) + (fixed ? "Fixed" : ""), size: size))
            .resizable().frame(width: size, height: size)
            .shadow(color: .black.opacity(0.18), radius: 0.8, y: 0.6)
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1.5)
            .accessibilityHidden(true)
    }
}

struct Well<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Row<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        HStack(spacing: 8) {
            Text(title).fixedSize()
            Spacer(minLength: 5)
            content
        }.padding(.horizontal, 10).frame(height: 37)
    }
}

struct RefreshAccessButton: View {
    let model: AppModel

    var body: some View {
        Button { model.refreshAccess?() } label: {
            ZStack {
                if model.checkingAccess {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            .frame(width: 26, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(model.checkingAccess)
        .help("Check access again")
        .accessibilityLabel(model.checkingAccess ? "Checking access" : "Check access again")
    }
}

struct RecoveryLinks: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 16) {
            Button("Relaunch Typeee") { model.relaunch?() }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }.help("Show the running copy of Typeee so you can add it in System Settings")
        }
        .buttonStyle(.link)
        .font(.system(size: 12, weight: .medium, design: .rounded))
    }
}

extension View {
    @ViewBuilder func primaryActionStyle() -> some View {
        if #available(macOS 27, *) {
            buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder func secondaryActionStyle() -> some View {
        if #available(macOS 27, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            self
        }
    }
}

struct MainButton: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 14, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity, minHeight: 24)
        }
        .primaryActionStyle()
        .controlSize(.large).frame(width: 260).keyboardShortcut(.defaultAction)
    }
}

struct RootView: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.stage == .settings { SettingsPage(model: model) }
            else { SetupPage(model: model) }
        }
        .font(.system(size: 13, design: .rounded))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .ignoresSafeArea()
    }
}

private struct SetupPage: View {
    let model: AppModel
    private var title: String {
        switch model.stage {
        case .permission: "Welcome to Typeee"
        case .provider: "Choose your AI provider"
        case .practice: "Try it"
        case .finished: "You’re all set"
        case .settings: ""
        }
    }
    private var subtitle: String {
        switch model.stage {
        case .permission: "Double-tap \(model.trigger.rawValue) and Typeee fixes what you just wrote. First, it needs access to your other apps."
        case .provider: "Proofread on this Mac with Apple Foundation Models or connect to another provider."
        case .practice: "Click in the text, then double-tap \(model.trigger.rawValue)."
        case .finished: "Typeee lives in your menu bar. Double-tap again while you see “Fixed” to undo."
        case .settings: ""
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            Tile(fixed: model.stage == .finished).padding(.top, 36)
            Text(title).font(.system(size: 26, weight: .bold, design: .rounded)).padding(.top, 13)
            Text(subtitle).multilineTextAlignment(.center).lineSpacing(2).frame(width: 340, height: 36, alignment: .top)
                .padding(.top, 7)
            Spacer().frame(height: 12)
            switch model.stage {
            case .permission: permission
            case .provider: ProviderForm(model: model, setup: true)
            case .practice, .finished: practice
            case .settings: EmptyView()
            }
        }
        .frame(width: 380, height: 460, alignment: .top)
    }

    private var permission: some View {
        VStack(spacing: 0) {
            Well {
                Row("Access to other apps") {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                    Text(model.checkingAccess ? "Checking…" : model.access.label).foregroundStyle(.secondary)
                    RefreshAccessButton(model: model)
                }
            }
            Text(model.accessHelp)
                .font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 7).padding(.top, 7)
            if model.showRecovery {
                RecoveryLinks(model: model).padding(.top, 9)
            } else if #available(macOS 27.3, *) {
                Text("Allow each app you write in. Asking every time interrupts each fix.")
                    .font(.system(size: 11, design: .rounded)).multilineTextAlignment(.center)
                    .foregroundStyle(.secondary).padding(.top, 5)
            }
            Spacer()
            Group {
                #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
                Text(ReplacementLog.shared.isEnabled
                     ? "Debug Log saves original and corrected text on this Mac."
                     : "Typeee skips secure fields and doesn’t save keystrokes.")
                #else
                Text("Typeee skips secure fields and doesn’t save keystrokes.")
                #endif
            }
            .font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary).padding(.bottom, 11)
            MainButton(label: "Open System Settings", action: model.requestAccess).padding(.bottom, 28)
        }
    }

    private var practice: some View {
        VStack(spacing: 0) {
            Well {
                PracticeBox(model: model).padding(12).frame(height: 65)
            }
            Spacer()
            if model.stage == .finished {
                MainButton(label: "Done") { model.close?() }.padding(.bottom, 28)
            } else {
                HStack(spacing: 10) {
                    ForEach(0..<2, id: \.self) { _ in
                        Text(model.trigger.glyph + "  " + model.trigger.rawValue.split(separator: " ").last!.lowercased())
                            .font(.system(size: 15, weight: .medium, design: .rounded))
                            .frame(width: 104, height: 44)
                            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(.tertiary, lineWidth: 1))
                    }
                }.padding(.bottom, 30)
            }
        }
    }
}

private struct PracticeBox: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView()
        view.isRichText = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.drawsBackground = false
        view.textColor = .labelColor
        let font = NSFont.systemFont(ofSize: 14)
        view.font = NSFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 14)
        view.string = AppModel.sample
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.setAccessibilityLabel("Practice text")
        model.practiceView = view
        return view
    }
    func updateNSView(_ view: NSTextView, context: Context) { model.practiceView = view }
}

