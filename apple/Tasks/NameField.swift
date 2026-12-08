import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The composer's name field. A platform text view, so detected words can be tinted in the text
/// itself, as in Todoist: a tint drawn behind a SwiftUI field drifts once the name wraps.
/// Return adds the task, Tab moves on (Mac), and Escape cancels (Mac).
struct NameField: View {
    @Binding var text: String
    /// Ranges in `text`, and the tint for each.
    var highlights: [(NSRange, Color)]
    /// Changing this focuses the field.
    var focusRequest: Int
    var onSubmit: () -> Void
    var onCancel: () -> Void

    var body: some View {
        NameTextView(text: $text, highlights: highlights, focusRequest: focusRequest, onSubmit: onSubmit, onCancel: onCancel)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Task name")
                        .font(TaskComposerView.titleFont)
                        .foregroundStyle(Clean.textMuted)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

#if os(iOS)
private struct NameTextView: UIViewRepresentable {
    @Binding var text: String
    var highlights: [(NSRange, Color)]
    var focusRequest: Int
    var onSubmit: () -> Void
    var onCancel: () -> Void

    static var font: UIFont {
        UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .title3).pointSize, weight: .semibold)
    }
    var base: [NSAttributedString.Key: Any] { [.font: Self.font, .foregroundColor: UIColor(Clean.text)] }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.font = Self.font
        view.textColor = UIColor(Clean.text)
        view.typingAttributes = base
        view.adjustsFontForContentSizeCategory = false
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "composerTitle"
        view.accessibilityLabel = "Task title"
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text }
        let marks = highlights.map { ($0.0, Self.tint($0.1)) }
        let key = marks.map { "\($0.0)\($0.1)" }.joined() + text
        if key != context.coordinator.styled {
            context.coordinator.styled = key
            let selection = view.selectedRange
            let storage = view.textStorage
            let length = storage.length
            storage.beginEditing()
            storage.setAttributes(base, range: NSRange(location: 0, length: length))
            for (range, color) in marks where NSMaxRange(range) <= length {
                storage.addAttribute(.backgroundColor, value: color, range: range)
            }
            storage.endEditing()
            view.selectedRange = selection
            view.typingAttributes = base
        }
        if focusRequest != context.coordinator.focused {
            context.coordinator.focused = focusRequest
            DispatchQueue.main.async { view.becomeFirstResponder() }
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(ceil(fitted.height), ceil(Self.font.lineHeight)))
    }
    /// A tint that follows light and dark.
    static func tint(_ color: Color) -> UIColor {
        let resolved = UIColor(color)
        return UIColor { traits in resolved.resolvedColor(with: traits).withAlphaComponent(0.22) }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NameTextView
        var styled = ""
        var focused = 0
        init(_ parent: NameTextView) { self.parent = parent }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text == "\n" { parent.onSubmit(); return false }
            return true
        }
        func textViewDidChange(_ textView: UITextView) {
            // The name is one line: a pasted line break becomes a space.
            let value = textView.text.contains(where: \.isNewline)
                ? textView.text.split(whereSeparator: \.isNewline).joined(separator: " ") : textView.text ?? ""
            if value != textView.text { textView.text = value }
            textView.typingAttributes = parent.base
            parent.text = value
        }
    }
}
#else
private struct NameTextView: NSViewRepresentable {
    @Binding var text: String
    var highlights: [(NSRange, Color)]
    var focusRequest: Int
    var onSubmit: () -> Void
    var onCancel: () -> Void

    static let font = NSFont.systemFont(ofSize: 18, weight: .semibold)
    var base: [NSAttributedString.Key: Any] { [.font: Self.font, .foregroundColor: NSColor(Clean.text)] }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextView {
        // TextKit 1, so the height can be measured directly.
        let view = NSTextView(usingTextLayoutManager: false)
        view.drawsBackground = false
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.font = Self.font
        view.textColor = NSColor(Clean.text)
        view.insertionPointColor = NSColor(Clean.text)
        view.typingAttributes = base
        view.delegate = context.coordinator
        view.setAccessibilityIdentifier("composerTitle")
        view.setAccessibilityLabel("Task title")
        return view
    }
    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.parent = self
        if view.string != text { view.string = text }
        let marks = highlights.map { ($0.0, Self.tint($0.1)) }
        let key = marks.map { "\($0.0)\($0.1)" }.joined() + text
        if key != context.coordinator.styled, let storage = view.textStorage {
            context.coordinator.styled = key
            let selection = view.selectedRanges
            let length = storage.length
            storage.beginEditing()
            storage.setAttributes(base, range: NSRange(location: 0, length: length))
            for (range, color) in marks where NSMaxRange(range) <= length {
                storage.addAttribute(.backgroundColor, value: color, range: range)
            }
            storage.endEditing()
            view.selectedRanges = selection
            view.typingAttributes = base
        }
        if focusRequest != context.coordinator.focused {
            context.coordinator.focused = focusRequest
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 520
        guard let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        return CGSize(width: width, height: ceil(max(used, layout.defaultLineHeight(for: Self.font))))
    }
    /// A tint that follows light and dark.
    static func tint(_ color: Color) -> NSColor {
        let resolved = NSColor(color)
        return NSColor(name: nil) { appearance in
            var value = resolved
            appearance.performAsCurrentDrawingAppearance { value = resolved.usingColorSpace(.sRGB) ?? resolved }
            return value.withAlphaComponent(0.22)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NameTextView
        var styled = ""
        var focused = 0
        init(_ parent: NameTextView) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            // The name is one line: a pasted line break becomes a space.
            let value = view.string.contains(where: \.isNewline)
                ? view.string.split(whereSeparator: \.isNewline).joined(separator: " ") : view.string
            if value != view.string { view.string = value }
            view.typingAttributes = parent.base
            parent.text = value
        }
        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
                parent.onSubmit(); return true
            case #selector(NSResponder.insertTab(_:)):
                view.window?.selectNextKeyView(nil); return true
            case #selector(NSResponder.insertBacktab(_:)):
                view.window?.selectPreviousKeyView(nil); return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel(); return true
            default:
                return false
            }
        }
    }
}
#endif
