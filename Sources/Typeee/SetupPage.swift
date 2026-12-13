import AppKit
import SwiftUI
import TypeeeCore

/// Three steps in one window. The icon, the main button and the practice text keep their
/// place, so only what changes moves. Positions are points from the top of the window.
struct SetupPage: View {
    let model: AppModel

    var body: some View {
        ZStack(alignment: .top) {
            StepTracker(stage: model.stage).padding(.leading, 122).padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            SetupIcon(stage: model.stage)
            switch model.stage {
            // Pass the status in, so the step doesn’t change again while it leaves.
            case .permission: AccessStep(model: model, access: model.access, waiting: model.waitingForAccess)
            case .provider: ProviderForm(model: model, setup: true)
            case .practice, .finished: PracticeStep(model: model)
            case .settings: EmptyView()
            }
        }
        .frame(width: 480, height: 460, alignment: .top)
        // Each part sets its own timing. Without this, the fades run but nothing slides.
        .animation(.setup(0.32), value: model.stage)
        .onChange(of: SetupHeader.title(for: model.stage, access: model.access)) { _, title in
            // Setup can move on by itself while VoiceOver is reading something else.
            if !title.isEmpty { AccessibilityNotification.Announcement(title).post() }
        }
    }
}

extension Animation {
    /// Setup uses one ease-out curve everywhere. Only the last icon bounces.
    static func setup(_ duration: Double, delay: Double = 0) -> Animation {
        .timingCurve(0.33, 1, 0.68, 1, duration: duration).delay(delay)
    }
}

/// The old step leaves 16 points to one side, then the next arrives from the other.
/// Going back reverses both. The end of practice fades in place.
private struct StepMotion: Transition {
    let model: AppModel
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase.isIdentity ? 1 : 0).offset(x: offset(phase))
    }

    private func offset(_ phase: TransitionPhase) -> CGFloat {
        guard !reduceMotion, phase != .identity, model.stage != .finished else { return 0 }
        return (phase == .willAppear) == model.movedBack ? -16 : 16
    }
}

private struct StepContent: ViewModifier {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let motion = StepMotion(model: model, reduceMotion: reduceMotion)
        content.transition(AsymmetricTransition(
            insertion: motion.animation(reduceMotion ? .setup(0.15) : .setup(0.22, delay: 0.1)),
            removal: motion.animation(.setup(reduceMotion ? 0.15 : 0.14))
        ))
    }
}

private struct SetupFade: ViewModifier {
    let duration: Double
    let delay: Double
    let rise: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(
            .offset(y: reduceMotion ? 0 : rise).combined(with: .opacity)
                .animation(reduceMotion ? .setup(0.15) : .setup(duration, delay: delay))
        )
    }
}

extension View {
    func setupStep(_ model: AppModel) -> some View { modifier(StepContent(model: model)) }

    func setupFade(_ duration: Double, delay: Double = 0, rise: CGFloat = 0) -> some View {
        modifier(SetupFade(duration: duration, delay: delay, rise: rise))
    }

    /// The main button stays where it is. Its label and colour cross-fade.
    func setupButton() -> some View { padding(.top, 396).setupFade(0.14) }
}

struct SetupHeader: View {
    let title: String
    var subtitle: String?

    static func title(for stage: Stage, access: AccessStatus = .missing) -> String {
        switch stage {
        case .permission where access.needsRelaunch: "Relaunch to finish"
        case .permission where access == .shortcutUnavailable: "Allow Input Monitoring"
        case .permission: "Welcome to Typeee"
        case .provider: "Choose your AI provider"
        case .practice: "Fix your first sentence"
        case .finished: "You’re all set"
        case .settings: ""
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 26, weight: .bold, design: .rounded)).frame(height: 31)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).multilineTextAlignment(.center).lineSpacing(2)
                    .frame(width: 340, height: 36, alignment: .top)
            }
        }
    }
}

private struct StepTracker: View {
    let stage: Stage
    private let steps: [(stage: Stage, name: String, x: CGFloat)] = [
        (.permission, "Access", 0), (.provider, "Provider", 92), (.practice, "Try it", 190),
    ]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach([68, 166], id: \.self) { x in
                Rectangle().fill(.primary.opacity(0.125)).frame(width: 16, height: 1).offset(x: CGFloat(x), y: 7.5)
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                StepLabel(number: index + 1, name: step.name,
                          done: stage.rawValue > step.stage.rawValue, current: stage == step.stage)
                    .offset(x: step.x)
            }
        }
        .frame(width: 239, height: 16, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Setup steps")
        .accessibilityValue(steps.map { step in
            let state = stage == step.stage ? "current" : stage.rawValue > step.stage.rawValue ? "done" : "not started"
            return "\(step.name), \(state)"
        }.joined(separator: "; "))
    }
}

private struct StepLabel: View {
    let number: Int
    let name: String
    let done: Bool
    let current: Bool

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                Circle().fill(current ? Color.accentColor : .primary.opacity(0.125)).opacity(done ? 0 : 1)
                Text("\(number)").font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(current ? .white : .primary.opacity(0.74)).opacity(done ? 0 : 1)
                // The tick is cut out, so it takes the window colour in light and dark.
                Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.monochrome)
                    .font(.system(size: 14)).foregroundStyle(.green).frame(width: 14, height: 14)
                    .opacity(done ? 1 : 0)
            }.frame(width: 14, height: 14)
            Text(name).font(.system(size: 11, weight: current ? .semibold : .regular, design: .rounded))
                .foregroundStyle(current ? .primary : .secondary).fixedSize()
        }
        .frame(height: 16)
        .animation(.setup(0.2), value: done)
        .animation(.setup(0.2), value: current)
    }
}

/// One icon stays through every step. It shrinks to make room for a form and grows again at the end.
private struct SetupIcon: View {
    let stage: Stage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let finished = stage == .finished
        let size: CGFloat = finished || stage == .permission ? 80 : 40
        // The face draws its shadow into a margin of 6 points for every 32.
        SetupFace(name: finished ? "AppIcon80Fixed" : "AppIcon80", animated: !reduceMotion)
            .frame(width: size * 44 / 32, height: size * 44 / 32)
            .background {
                RoundedRectangle(cornerRadius: size * 17 / 64).fill(.black.opacity(0.06))
                    .frame(width: size * 33 / 32, height: size * 33 / 32)
            }
            .padding(.top, 44 - size * 6 / 32)
            .animation(reduceMotion ? nil : finished ? .spring(duration: 0.34, bounce: 0.3) : .setup(0.32), value: size)
            .id(reduceMotion ? size : 0)
            .transition(.opacity.animation(.setup(0.15)))
            .accessibilityHidden(true)
    }
}

private struct SetupFace: NSViewRepresentable {
    let name: String
    let animated: Bool

    func makeNSView(context: Context) -> HUDFace {
        let face = HUDFace()
        face.name = name
        return face
    }

    func updateNSView(_ face: HUDFace, context: Context) {
        guard face.name != name else { return }
        if animated { face.open(name) } else { face.name = name }
    }
}

private struct AccessStep: View {
    let model: AppModel
    let access: AccessStatus
    let waiting: Bool
    @State private var showHelp = false

    private var subtitle: String {
        switch access {
        case .broken: "Access is on, but Typeee can’t use it yet.\nRelaunch it to pick up the change."
        case .shortcutUnavailable: "Typeee needs it to notice when you\ndouble-tap \(model.trigger.rawValue) in other apps."
        case .missing, .working:
            "Double-tap \(model.trigger.rawValue) and Typeee fixes what you just wrote. First, it needs access to your other apps."
        }
    }

    private var instructions: String {
        if model.relaunchFailed { return model.accessHelp }
        if access == .broken { return "Still stuck? In System Settings, remove Typeee from the list, then add this copy again." }
        if access == .shortcutUnavailable {
            return "Turn on Typeee under Input Monitoring.\nIf macOS asks, choose Quit & Reopen."
        }
        if #available(macOS 27.3, *) {
            return Access.guidance + "\nAllow each app you write in. Asking every time\ninterrupts each fix."
        }
        return Access.guidance + "\nSetup continues by itself."
    }

    private var privacy: String {
        #if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
        if ReplacementLog.shared.isEnabled { return "Debug Log saves original and corrected text on this Mac." }
        #endif
        return "Typeee skips secure fields and doesn’t save keystrokes."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupHeader(title: SetupHeader.title(for: .permission, access: access), subtitle: subtitle).frame(maxWidth: .infinity)
            VStack(spacing: 0) {
                Row(access == .shortcutUnavailable ? "Input Monitoring" : "Access to other apps") { status }.padding(.bottom, 1).settingsDivider(inset: 10)
                    .accessibilityElement(children: .combine)
                VStack(alignment: .leading, spacing: 11.5) {
                    Text(instructions).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    if access.needsRelaunch {
                        HStack(spacing: 8) {
                            Button(action: model.requestAccess) {
                                Text("Open System Settings").frame(maxWidth: .infinity)
                            }
                            Button(action: showInFinder) { Text("Show in Finder").frame(maxWidth: .infinity) }
                                .help("Show the running copy of Typeee so you can add it in System Settings")
                        }.settingsButton()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.top, 11.5).padding(.bottom, access.needsRelaunch ? 10 : 11.5)
            }
            .settingsWell().padding(.top, 13)
            if waiting {
                HStack(spacing: 8) {
                    Text("Already on, but nothing happens?")
                        .font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                    HelpLink { showHelp = true }
                        .accessibilityLabel("See what to try").help("See what to try")
                        .popover(isPresented: $showHelp) { help }
                }.padding(.leading, 10).padding(.top, 8)
            }
        }
        .frame(width: 380).padding(.top, 135)
        .setupStep(model)
        if !access.needsRelaunch {
            Text(privacy).font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                .padding(.top, 372).setupStep(model)
        }
        MainButton(label: access.needsRelaunch ? "Relaunch Typeee" : "Open System Settings") {
            if access.needsRelaunch { model.relaunch?() } else { model.requestAccess() }
        }.setupButton()
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: waiting ? 6 : 7.5) {
            if waiting {
                ProgressView().controlSize(.small).scaleEffect(0.875).frame(width: 14, height: 14)
                    .accessibilityHidden(true)
                Text("Waiting…")
            } else {
                Circle().fill(.orange).frame(width: 7, height: 7)
                Text(access.label)
            }
        }.foregroundStyle(.secondary)
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.accessHelp).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Relaunch Typeee") { model.relaunch?() }
                Button("Show in Finder", action: showInFinder)
            }.settingsButton()
        }
        .font(.system(size: 13, design: .rounded))
        .padding(16).frame(width: 300)
    }

    private func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}
