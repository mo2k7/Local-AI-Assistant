//
//  PaletteSearchField.swift
//  AIAgentUI
//
//  Redesign T03: the palette's search field (`input`, 400 15 pt, no border). An
//  `NSTextField` so the palette gets ↑ ↓ ⏎ ⌘⏎ Esc ⌫ → before the field editor
//  acts on them (IME-safe: keys during marked text go to the input method).
//

#if os(macOS)
import AppKit
import SwiftUI

struct PaletteSearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    /// Bumped by the model to put the caret here.
    var focusRequest: Int
    /// Returns true when the palette handled the key.
    var onKey: @MainActor (PaletteKey) -> Bool

    static let fontSize: CGFloat = 15

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> PaletteNSTextField {
        let field = PaletteNSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isBezeled = false
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.font = NSFont.systemFont(ofSize: Self.fontSize, weight: .regular)
        field.textColor = NSColor(Theme.fg1)
        field.delegate = context.coordinator
        field.onCommandReturn = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onKey(.commandEnter) ?? false
        }
        field.setAccessibilityLabel(placeholder)
        return field
    }

    func updateNSView(_ field: PaletteNSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor(Theme.fg3),
                .font: NSFont.systemFont(ofSize: Self.fontSize, weight: .regular),
            ])
        field.setAccessibilityLabel(placeholder)
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaletteSearchField
        var lastFocusRequest = -1

        init(_ parent: PaletteSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // Keys typed into an input method's marked text belong to the input method.
            if textView.hasMarkedText() { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                return parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)):
                return parent.onKey(.down)
            case #selector(NSResponder.insertNewline(_:)):
                let command = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
                return parent.onKey(command ? .commandEnter : .enter)
            case #selector(NSResponder.cancelOperation(_:)):
                return parent.onKey(.escape)
            case #selector(NSResponder.deleteBackward(_:)):
                guard textView.string.isEmpty else { return false }
                return parent.onKey(.backspaceOnEmpty)
            case #selector(NSResponder.moveRight(_:)):
                let range = textView.selectedRange()
                guard range.length == 0, range.location == (textView.string as NSString).length else { return false }
                return parent.onKey(.rightAtEnd)
            default:
                return false
            }
        }
    }
}

/// Catches ⌘⏎, which AppKit offers as a key equivalent before the field editor sees it.
final class PaletteNSTextField: NSTextField {
    var onCommandReturn: (@MainActor () -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.keyCode == 36 || event.keyCode == 76,
           currentEditor() != nil, let handler = onCommandReturn {
            if (currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
            if handler() { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}
#endif
