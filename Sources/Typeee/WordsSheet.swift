import AppKit
import SwiftUI
import TypeeeCore

struct WordsSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var original: Vocabulary?
    @State private var identity = ""
    @State private var saved = ""
    @State private var text = ""
    @State private var list = WordList("")
    @State private var expanded = false
    @State private var query = ""
    @State private var matches = [NSRange]()
    @State private var match = 0
    @State private var editor = WordEditor.Control()
    @State private var paste: Paste?
    @State private var confirmClear = false
    @State private var error: String?
    @State private var notice: String?
    @FocusState private var searching: Bool

    struct Paste: Identifiable {
        let id = UUID()
        let text: String
    }

    private var dirty: Bool { text != saved }
    private var provider: String { model.preset == .custom ? "the custom server" : model.preset.rawValue }

    private var savingNote: String {
        if !model.dictionaryEnabled { return "Stars still work for this fix. Saving and dictionary hints are off." }
        let destination = model.preset == .foundationModels
            ? "Matching entries stay on this Mac." : "Only matching entries go to \(provider)."
        return "Add * after a word to save it. " + destination
    }

    private var searchStatus: String {
        if query.isEmpty { return "One word per line" }
        if matches.isEmpty { return "No matches" }
        return matches.count == 1 ? "1 match" : "\(match + 1) of \(matches.count) matches"
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            SettingsSwitch(title: "Personal dictionary", isOn: $model.dictionaryEnabled).bold()
            Text(savingNote).note().padding(.top, 6)
            SettingsSwitch(title: "Automatic learning", isOn: $model.learning)
                .disabled(!model.dictionaryEnabled).padding(.top, 19)
            Text(model.dictionaryEnabled
                 ? "Let \(provider) identify names and terms to save."
                 : "Turn on the dictionary to use automatic learning.")
                .note().padding(.top, 5)
            if expanded { tools.padding(.top, 13) }
            WordEditor(text: Binding(get: { text }, set: change), control: editor,
                       onPaste: requestPaste, onFind: {
                           guard !text.isEmpty || expanded else { return }
                           expanded = true
                           searching = true
                       })
                .frame(height: expanded ? 190 : 113)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Type or paste one word per line.")
                            .foregroundStyle(.secondary).padding(12).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if !expanded && text.isEmpty {
                        Button("Paste Words…") { requestPaste("") }.settingsButton().padding(12)
                    }
                }
                .settingsWell()
                .disabled(original == nil)
                .padding(.top, expanded ? 9 : 18)
            if expanded {
                feedback.padding(.top, 8)
            }
            HStack(spacing: 8) {
                if !expanded { feedback }
                else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !saved.isEmpty {
                    Button("Clear All…", role: .destructive) { confirmClear = true }
                        .buttonStyle(.plain).foregroundStyle(.red)
                }
                Spacer(minLength: 0)
                if dirty {
                    Button("Cancel") { if let original { reset(to: original) } }
                        .controlSize(.large).keyboardShortcut(.cancelAction)
                }
                Button(dirty ? "Save" : "Done", action: save)
                    .sheetAction().keyboardShortcut(.return, modifiers: .command)
                    .disabled(!list.issues.isEmpty)
            }.frame(height: 28).padding(.top, expanded ? 29 : 21)
        }
        .settingsSheet()
        .interactiveDismissDisabled(dirty)
        .confirmationDialog("Clear all words for this provider?", isPresented: $confirmClear) {
            Button("Clear All", role: .destructive) { persist(Vocabulary(), close: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every saved word for \(provider). Other dictionaries stay unchanged.")
        }
        .sheet(item: $paste) { item in
            PasteWordsSheet(provider: model.preset, existing: Set(list.words), text: item.text) { additions in
                query = ""
                expanded = true
                change((list.words + additions).joined(separator: "\n") + "\n")
                notice = "Added \(wordCount(additions.count)). Save to keep changes."
                editor.revealEndAfterUpdate = true
            }
        }
        .onAppear {
            guard original == nil else { return }
            identity = model.provider.identity
            do { reset(to: try model.vault.load(identity)) }
            catch { self.error = "Couldn’t open your saved words." }
        }
    }

    private var feedback: some View {
        HStack(spacing: 6) {
            if let problem = error ?? list.firstError {
                Text(problem).foregroundStyle(.red)
            } else if expanded {
                Text(notice ?? searchStatus)
            }
            if expanded { Spacer(minLength: 0) }
            if original != nil { Text(wordCount(list.words.count)).monospacedDigit() }
        }.note()
    }

    private var tools: some View {
        HStack(spacing: 9) {
            HStack(spacing: 6) {
                Button { searching = true } label: {
                    Image(systemName: "magnifyingglass")
                }.keyboardShortcut("f").accessibilityLabel("Find a word")
                TextField("Find a word", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .onChange(of: query) { find(); select(0, focus: false) }
                    .onSubmit { select(0) }
                    .onExitCommand { query = ""; editor.focus() }
                if query.isEmpty {
                    Text("⌘F").font(.caption).accessibilityHidden(true)
                } else {
                    if matches.count > 1 {
                        Button("Previous match", systemImage: "chevron.up") { select(-1) }
                            .keyboardShortcut("g", modifiers: [.command, .shift])
                        Button("Next match", systemImage: "chevron.down") { select(1) }.keyboardShortcut("g")
                    }
                    Button("Clear search", systemImage: "xmark.circle.fill") { query = ""; searching = true }
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            .padding(.horizontal, 10).frame(height: 28).settingsWell(radius: 8)
            Button("Copy All", action: copy).settingsButton()
                .disabled(list.words.isEmpty || !list.issues.isEmpty)
            Button("Paste…") { requestPaste("") }.settingsButton().disabled(!list.issues.isEmpty)
        }
    }

    private func change(_ value: String) {
        text = value
        list = WordList(value)
        error = nil
        find()
    }

    private func find() {
        notice = nil
        matches = WordList.matches(query, in: text)
        match = 0
    }

    private func select(_ step: Int, focus: Bool = true) {
        guard !matches.isEmpty else { return }
        match = (match + step + matches.count) % matches.count
        editor.select(matches[match], focus: focus)
    }

    private func reset(to words: Vocabulary) {
        original = words
        saved = words.words.map(\.spelling).joined(separator: "\n")
        expanded = !saved.isEmpty
        query = ""
        change(saved)
    }

    private func requestPaste(_ incoming: String) {
        guard original != nil, list.issues.isEmpty else { return }
        paste = Paste(text: incoming)
    }

    private func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(list.words.joined(separator: "\n"), forType: .string) {
            notice = "Copied \(wordCount(list.words.count))."
        } else {
            editor.select(NSRange(location: 0, length: text.utf16.count), focus: true)
            notice = "Press ⌘C to copy the selected list."
        }
    }

    private func save() {
        guard dirty else { dismiss(); return }
        guard list.issues.isEmpty, let updated = Vocabulary(spellings: list.words) else { return }
        if updated.count == 0 && !saved.isEmpty { confirmClear = true; return }
        persist(updated, close: true)
    }

    private func persist(_ updated: Vocabulary, close: Bool) {
        guard let original else { return }
        model.onDictionaryChange?()
        do {
            guard identity == model.provider.identity, try model.vault.load(identity) == original else {
                error = "Dictionary changed. Copy your edits and reopen."
                return
            }
            try model.saveDictionary(updated, for: identity)
            if close { dismiss() } else { reset(to: updated) }
        } catch { self.error = "Couldn’t save your words." }
    }
}

struct PasteWordsSheet: View {
    let provider: Preset
    let existing: Set<String>
    @State var text: String
    let add: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let list = WordList(text, existing: existing)
        let count = list.words.count
        let dictionary = provider == .custom ? "custom server" : provider.rawValue
        VStack(alignment: .leading, spacing: 0) {
            Text("Paste words").bold()
            Text("Add to your \(dictionary) dictionary. Existing words stay unchanged.").note().padding(.top, 6)
            WordEditor(text: $text, issues: list.issues)
                .frame(height: 122)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Paste one word per line (⌘V).").foregroundStyle(.secondary)
                            .padding(12).allowsHitTesting(false)
                    }
                }
                .settingsWell().padding(.top, 14)
            Text(text.isEmpty ? "Duplicates are skipped."
                 : "\(count.formatted()) new \(count == 1 ? "word" : "words"), \(list.issues.count.formatted()) skipped")
                .note().padding(.top, 8)
                .accessibilityHint(list.firstError ?? "")
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }.controlSize(.large).keyboardShortcut(.cancelAction)
                Button(count == 0 ? "Add Words" : "Add \(count.formatted()) \(count == 1 ? "Word" : "Words")") {
                    add(list.words)
                    dismiss()
                }
                .sheetAction().keyboardShortcut(.return, modifiers: .command).disabled(count == 0)
            }.frame(height: 28).padding(.top, 14)
        }
        .settingsSheet()
    }
}

private extension View {
    func note() -> some View {
        font(.system(size: 11, design: .rounded)).foregroundStyle(.settingsSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
