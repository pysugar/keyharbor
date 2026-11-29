import AppKit
import SwiftUI

struct MasterPasswordInput: NSViewRepresentable {
    let title: String
    @Binding var text: String
    let revealed: Bool
    let primary: Bool
    let contentType: NSTextContentType
    let submit: () -> Void

    func makeNSView(context: Context) -> Host { Host() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 180, height: nsView.intrinsicContentSize.height)
    }

    func updateNSView(_ host: Host, context: Context) {
        host.changed = { text = $0 }
        host.submit = submit
        host.configure(title: title, text: text, revealed: revealed, primary: primary,
                       contentType: contentType, enabled: context.environment.isEnabled)
    }

    final class Host: NSView, NSTextFieldDelegate {
        var changed: ((String) -> Void)?
        var submit: (() -> Void)?
        private var input: NSTextField?
        private var primary = false

        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: input?.intrinsicContentSize.height ?? 28)
        }

        func configure(title: String, text: String, revealed: Bool, primary: Bool,
                       contentType: NSTextContentType, enabled: Bool) {
            self.primary = primary
            if let input, (input is NSSecureTextField) != revealed {
                let wasEnabled = input.isEnabled
                input.isEnabled = enabled
                if !input.stringValue.utf8.elementsEqual(text.utf8) { input.stringValue = text }
                if !wasEnabled && enabled && primary { focusOnAttach() }
                return
            }

            let previous = input
            let range = (previous?.currentEditor() as? NSTextView)?.selectedRange()
            previous?.delegate = nil
            previous?.target = nil
            previous?.removeFromSuperview()

            let field = revealed ? NSTextField() : NSSecureTextField()
            field.frame = bounds
            field.autoresizingMask = [.width, .height]
            field.controlSize = .large
            field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large))
            field.bezelStyle = .roundedBezel
            field.usesSingleLineMode = true
            field.isAutomaticTextCompletionEnabled = false
            field.placeholderString = title
            field.setAccessibilityLabel(title)
            field.contentType = contentType
            field.stringValue = text
            field.isEnabled = enabled
            field.delegate = self
            field.target = self
            field.action = #selector(commit)
            field.cell?.sendsActionOnEndEditing = false
            input = field
            addSubview(field)
            invalidateIntrinsicContentSize()

            if previous != nil && enabled {
                // Set the range on the new field's own editor after AppKit selects its text.
                let end = text.utf16.count
                let start = min(range?.location ?? end, end)
                field.selectText(nil)
                (field.currentEditor() as? NSTextView)?.setSelectedRange(
                    NSRange(location: start, length: min(range?.length ?? 0, end - start)))
            } else if primary && enabled { focusOnAttach() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if primary { focusOnAttach() }
        }

        private func focusOnAttach() {
            guard let field = input, let window else { return }
            DispatchQueue.main.async { [weak self, weak field, weak window] in
                guard let self, let field, self.input === field, field.isEnabled, self.window === window else { return }
                window?.makeFirstResponder(field)
            }
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let editor = input?.currentEditor() as? NSTextView else { return }
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = input { changed?(field.stringValue) }
        }

        @objc private func commit() { submit?() }
    }
}
