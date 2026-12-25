import AppKit
import SwiftUI
import TypeeeCore

/// The sentence never moves. The words change first, then everything around them.
struct PracticeStep: View {
    let model: AppModel

    var body: some View {
        let finished = model.stage == .finished
        if finished {
            SetupHeader(title: SetupHeader.title(for: .finished)).padding(.top, 135).setupFade(0.2, delay: 0.1)
        } else {
            SetupHeader(title: SetupHeader.title(for: .practice),
                        subtitle: "Double-tap \(model.trigger.rawValue) to correct\nthe three underlined words.")
                .padding(.top, 94).setupStep(model)
        }
        PracticeCard(model: model).padding(.top, 181).setupStep(model)
        if finished {
            tips.padding(.top, 258).setupFade(0.2, delay: 0.18, rise: 8)
            MainButton(label: "Done") { model.close?() }
                .padding(.top, 396).setupFade(0.2, delay: 0.18, rise: 8)
        } else {
            PracticeKeyboard(model: model).padding(.top, 282).setupStep(model)
            HStack(spacing: 10) {
                Menu {
                    Picker("Double-tap to fix", selection: Binding(
                        get: { model.trigger },
                        set: { chosen in
                            model.trigger = chosen
                            if let view = model.practiceView {
                                view.window?.makeFirstResponder(view)
                            }
                        }
                    )) {
                        ForEach(TriggerKey.allCases, id: \.self) { key in
                            Text("\(key.glyph)  \(key.rawValue)").tag(key)
                        }
                    }.labelsHidden().pickerStyle(.inline)
                } label: {
                    Text("Change Key")
                }
                .menuStyle(.button).settingsButton().fixedSize()
                .accessibilityLabel("Change Key").accessibilityValue(model.trigger.rawValue)
                Button("Change Provider", action: model.changeProvider).settingsButton()
            }
            .padding(.top, 408).setupStep(model)
        }
    }

    private var tips: some View {
        VStack(spacing: 0) {
            Row("Undo a fix") {
                Text("Double-tap again while you see “Fixed”").foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine).padding(.bottom, 1).settingsDivider(inset: 10)
            Row("Find Typeee") {
                Image(nsImage: typeeeImage("MenuBarIconReady")).accessibilityHidden(true)
                Text("In the menu bar").foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine)
        }
        .settingsWell().frame(width: 380)
    }
}

/// The keys around the trigger, its two taps and a hint. The trigger follows every real press.
private struct PracticeKeyboard: View {
    let model: AppModel
    @State private var demonstrating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var active
    @Environment(\.colorScheme) private var colorScheme

    private var feedback: KeyFeedback { model.practiceKey }
    private var hintColor: Color {
        colorScheme == .dark ? .orange : Color(red: 0.72, green: 0.32, blue: 0)
    }

    var body: some View {
        VStack(spacing: 16) {
            ZStack(alignment: .topLeading) {
                neighbours
                key
            }
            .frame(width: 224, height: 78, alignment: .topLeading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(model.trigger.rawValue) key")
            // The left side fades out, so centre what people see.
            .offset(x: -20)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ForEach(1..<3) { tap in
                        ZStack {
                            Circle().strokeBorder(.primary.opacity(0.28), lineWidth: 1.5)
                            Circle().fill(Color.accentColor).opacity(feedback.taps >= tap ? 1 : 0)
                        }.frame(width: 8, height: 8)
                    }
                }
                .animation(.setup(feedback.taps == 0 ? 0.15 : 0.06), value: feedback.taps)
                .accessibilityHidden(true)
                if feedback.misses >= 3 {
                    Text("Tap twice at your Mac’s double-click pace, or choose another key.")
                        .font(.system(size: 11, design: .rounded)).foregroundStyle(hintColor)
                        .fixedSize()
                } else {
                    Text("Two quick taps on the same key")
                        .font(.system(size: 11, design: .rounded)).foregroundStyle(.settingsSecondary)
                }
            }.frame(height: 14)
        }
        .onChange(of: model.working) { _, working in
            if working { model.practiceKey.misses = 0 }
        }
        .task(id: Attempt(down: feedback.down, taps: feedback.taps, misses: feedback.misses, working: model.working)) {
            // Too slow, or the fix failed. Empty both dots, ready for another try.
            guard feedback.taps > 0, !feedback.down, !model.working else { return }
            let timedOutTap = feedback.taps == 1
            do { try await Task.sleep(for: .nanoseconds(Int64(model.practiceTapGap()))) } catch { return }
            model.practiceKey.taps = 0
            if timedOutTap { model.practiceKey.misses += 1 }
        }
        .task(id: active && !reduceMotion && !feedback.used) {
            demonstrating = false
            guard active, !reduceMotion, !feedback.used else { return }
            do {
                try await Task.sleep(for: .milliseconds(2500))
                while true {
                    for _ in 0..<2 {
                        demonstrating = true
                        try await Task.sleep(for: .milliseconds(120))
                        demonstrating = false
                        try await Task.sleep(for: .milliseconds(160))
                    }
                    try await Task.sleep(for: .seconds(6))
                }
            } catch { demonstrating = false }
        }
    }

    private struct Attempt: Equatable { let down: Bool; let taps: Int; let misses: Int; let working: Bool }

    private var neighbours: some View {
        ZStack(alignment: .topLeading) {
            ForEach([CGPoint(x: 20, y: 0), CGPoint(x: 60, y: 0), CGPoint(x: 100, y: 0),
                     CGPoint(x: 0, y: 42), CGPoint(x: 40, y: 42), CGPoint(x: 80, y: 42)], id: \.self) { place in
                plainKey.frame(width: 34, height: 36).offset(x: place.x, y: place.y)
            }
            plainKey.overlay { Text("return").foregroundStyle(.secondary) }
                .frame(width: 84, height: 36).offset(x: 140)
        }
        .frame(width: 224, height: 78, alignment: .topLeading)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.55)],
                             startPoint: .leading, endPoint: .trailing))
    }

    private var plainKey: some View {
        RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.035))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.125), lineWidth: 1) }
    }

    private var key: some View {
        let down = feedback.down || demonstrating
        return ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor))
            RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 1.5)
            RoundedRectangle(cornerRadius: 8).fill(Color.accentColor).opacity(down ? 1 : 0)
            Text(model.trigger.glyph + "  " + model.trigger.rawValue.split(separator: " ").last!.lowercased())
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(down ? .white : .primary)
        }
        .frame(width: 104, height: down ? 34 : 36).offset(x: 120, y: down ? 44 : 42)
        .animation(.setup(down ? 0.06 : 0.12), value: down)
    }
}

private struct PracticeCard: View {
    let model: AppModel
    @State private var corrected: [CGRect] = []

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(corrected.enumerated()), id: \.offset) { _, word in
                RoundedRectangle(cornerRadius: 4).fill(.green.opacity(0.25))
                    .frame(width: word.width + 6, height: word.height)
                    .offset(x: word.minX - 3, y: word.minY)
                    .transition(.opacity)
            }
            PracticeBox(model: model, corrected: $corrected)
        }
        .animation(.setup(corrected.isEmpty ? 0.3 : 0.14), value: corrected.count)
        .padding(.horizontal, 12).padding(.top, 16)
        .frame(width: 380, height: 65, alignment: .topLeading)
        .settingsWell()
        .task(id: corrected) {
            guard !corrected.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            corrected = []
        }
    }
}

private struct PracticeBox: NSViewRepresentable {
    let model: AppModel
    @Binding var corrected: [CGRect]

    func makeNSView(context: Context) -> PracticeTextView {
        let view = PracticeTextView()
        view.isRichText = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.drawsBackground = false
        // Keep the sentence at the top of its card instead of shrinking the view to fit.
        view.isVerticallyResizable = false
        view.textColor = .labelColor
        let font = NSFont.systemFont(ofSize: 14)
        view.font = NSFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 14)
        view.string = AppModel.sample
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.setAccessibilityLabel("Practice text")
        view.isFixing = { [weak model] in model.map { $0.working && $0.stage == .practice } ?? false }
        view.onCorrected = { corrected = $0 }
        view.onReturn = { [weak model] in
            guard let model, model.stage == .finished else { return false }
            model.close?()
            return true
        }
        model.practiceView = view
        return view
    }

    func updateNSView(_ view: PracticeTextView, context: Context) { model.practiceView = view }
}

/// Takes the keyboard as soon as it appears, underlines the mistakes that are left
/// and reports where a running fix has changed a word.
final class PracticeTextView: NSTextView {
    var isFixing: () -> Bool = { false }
    var onCorrected: (([CGRect]) -> Void)?
    /// True when Return was used, such as for Done.
    var onReturn: () -> Bool = { false }
    private var before = ""

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        before = string
        underlineMistakes()
        window.makeFirstResponder(self)
    }

    override func didChangeText() {
        super.didChangeText()
        underlineMistakes()
        if !isFixing() { before = string }
        onCorrected?(Self.changedWords(from: before, to: string).map(frame(of:)))
    }

    override func insertNewline(_ sender: Any?) {
        if !onReturn() { super.insertNewline(sender) }
    }

    /// macOS draws its own spelling marks, so they follow the text and VoiceOver reads them.
    private func underlineMistakes() {
        let text = string as NSString
        setSpellingState(0, range: NSRange(location: 0, length: text.length))
        for word in AppModel.mistakes {
            let range = text.range(of: word)
            if range.location != NSNotFound { setSpellingState(NSAttributedString.SpellingState.spelling.rawValue, range: range) }
        }
    }

    private func frame(of range: NSRange) -> CGRect {
        guard let window else { return .zero }
        return convert(window.convertFromScreen(firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
    }

    /// The words in `new` that replaced something, without their punctuation.
    static func changedWords(from old: String, to new: String) -> [NSRange] {
        let words = new.split(whereSeparator: \.isWhitespace)
        return words.difference(from: old.split(whereSeparator: \.isWhitespace)).insertions.compactMap { change in
            guard case .insert(_, let word, _) = change,
                  let first = word.firstIndex(where: { !$0.isPunctuation }),
                  let last = word.lastIndex(where: { !$0.isPunctuation }) else { return nil }
            return NSRange(first...last, in: new)
        }
    }
}
