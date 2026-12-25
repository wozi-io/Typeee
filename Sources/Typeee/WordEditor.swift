import AppKit
import SwiftUI

/// A plain, unwrapped line editor. Finding a spelling selects its line without filtering the draft.
struct WordEditor: NSViewRepresentable {
    @Binding var text: String
    var control: Control?
    var issues: [Int: WordList.Issue] = [:]
    var onPaste: ((String) -> Void)?
    var onFind: (() -> Void)?

    @MainActor
    final class Control {
        fileprivate(set) weak var view: WordTextView?
        var revealEndAfterUpdate = false

        func focus() { view?.window?.makeFirstResponder(view) }
        func select(_ range: NSRange, focus: Bool) {
            guard let view, NSMaxRange(range) <= view.string.utf16.count else { return }
            if focus { self.focus() }
            view.setSelectedRange(range)
            view.scrollRangeToVisible(range)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = WordTextView(frame: scroll.contentView.bounds)
        view.isRichText = false
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = view.maxSize
        view.textContainerInset = NSSize(width: 7, height: 10)
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.enabledTextCheckingTypes = 0
        view.allowsUndo = true
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = WordTextView.lineHeight
        style.maximumLineHeight = WordTextView.lineHeight
        view.defaultParagraphStyle = style
        let font = NSFont.systemFont(ofSize: 13)
        view.font = NSFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 13)
        view.textColor = .labelColor
        view.delegate = context.coordinator
        view.setAccessibilityLabel(onPaste == nil ? "Words to add" : "Saved words, one per line")
        scroll.documentView = view
        control?.view = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? WordTextView else { return }
        context.coordinator.text = $text
        view.reviewPaste = onPaste
        view.findWord = onFind
        view.isEditable = context.environment.isEnabled
        if view.string != text {
            // Old undo ranges must not modify a newly loaded or merged list.
            view.undoManager?.removeAllActions(withTarget: view)
            view.string = text
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.scrollToBeginningOfDocument(nil)
        }
        if control?.revealEndAfterUpdate == true {
            control?.revealEndAfterUpdate = false
            control?.select(NSRange(location: text.utf16.count, length: 0), focus: true)
        }
        if view.issues != issues {
            view.issues = issues
            view.needsDisplay = true
        }
    }
}

final class WordTextView: NSTextView {
    static let lineHeight: CGFloat = 20
    var reviewPaste: ((String) -> Void)?
    var findWord: (() -> Void)?
    var issues: [Int: WordList.Issue] = [:]

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let findWord, window?.firstResponder === self, event.charactersIgnoringModifiers == "f",
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            findWord()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        if !reviewIfNeeded(from: .general) { super.paste(sender) }
    }

    func reviewIfNeeded(from board: NSPasteboard) -> Bool {
        guard let reviewPaste, let incoming = board.string(forType: .string) else { return false }
        let selection = (string as NSString).substring(with: selectedRange())
        // A single spelling can replace a selection within one line. Pasted lists always merge.
        if !selection.isEmpty && !selection.contains(where: \.isNewline) && !incoming.contains(where: \.isNewline) {
            return false
        }
        reviewPaste(incoming)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !issues.isEmpty else { return }
        let offset = textContainerInset.height
        let first = max(0, Int((dirtyRect.minY - offset) / Self.lineHeight))
        let last = Int(dirtyRect.maxY / Self.lineHeight)
        let font = NSFont.systemFont(ofSize: 11)
        for index in first...last {
            guard let issue = issues[index] else { continue }
            let label = NSAttributedString(string: issue.rawValue, attributes: [
                .font: font, .foregroundColor: issue.isDuplicate ? NSColor.secondaryLabelColor : NSColor.systemRed
            ])
            let point = NSPoint(x: visibleRect.maxX - label.size().width - 12,
                                y: offset + Self.lineHeight * CGFloat(index) + 3)
            label.draw(at: point)
        }
    }
}
