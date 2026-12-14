#if TYPEEE_LOCAL_DIAGNOSTICS || TYPEEE_DISTRIBUTION
import AppKit
import SwiftUI

struct DebugLogSheet: View {
    let log: ReplacementLog
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSwitch(title: "Save a debug log on this Mac", isOn: Binding(
                get: { log.isEnabled }, set: log.setEnabled
            )).bold()
            Text("The log saves original and corrected text, the app you fixed in, timings and errors in plain text. Typeee never uploads it. Turning off logging stops new entries and keeps the existing file.")
                .foregroundStyle(.settingsSecondary)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            HStack(spacing: 8) {
                Button("Open Log", action: log.openInTextEdit).settingsButton()
                Button("Show in Finder", action: log.reveal).settingsButton()
                Button(copied ? "Copied" : "Copy Path") { copied = log.copyPath() }
                    .settingsButton()
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
            }
            .disabled(!log.hasFile).padding(.top, 16)
            if log.fileError {
                Text("Couldn’t update the local log.").foregroundStyle(.red).padding(.top, 8)
            }
            HStack {
                Button("Delete Log…", role: .destructive) { confirmDelete = true }
                    .buttonStyle(.plain).foregroundStyle(.red).disabled(!log.hasFile)
                Spacer()
                Button("Done") { dismiss() }.sheetAction().keyboardShortcut(.defaultAction)
            }.frame(height: 28).padding(.top, 24)
        }
        .fixedSize(horizontal: false, vertical: true)
        .settingsSheet()
        .confirmationDialog("Delete the debug log?", isPresented: $confirmDelete) {
            Button("Delete Log", role: .destructive, action: log.delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(log.deletionMessage)
        }
    }
}

extension ReplacementLog {
    var deletionMessage: String {
        "This permanently removes all saved corrections and diagnostic details."
            + (isEnabled ? " Logging stays on and the next event starts a new file." : "")
    }

    func openInTextEdit() {
        guard hasFile else { return }
        guard let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            reveal()
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    func reveal() {
        guard hasFile else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    @discardableResult
    func copyPath(to board: NSPasteboard = .general) -> Bool {
        guard hasFile else { return false }
        board.clearContents()
        return board.setString(file.path, forType: .string)
    }
}
#endif
