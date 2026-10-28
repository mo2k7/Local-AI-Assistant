//
//  ComposerTextView.swift
//  AIAgentUI
//
//  Redesign T02: the composer's text field. On macOS an `NSTextView` (the
//  SwiftUI `TextField` can't report ↑ / ↓ / Esc / ⌘. before the system handles
//  them, and the old composer relied on NSTextView for IME and spell check).
//  14 pt text on a 20 pt line, grows from one line to 180 pt, then scrolls.
//

import SwiftUI

#if os(macOS)
import AppKit
#endif

/// Keys the composer handles itself. The handler returns `true` to consume.
enum ComposerKey: Equatable, Sendable {
    case submit          // ⏎ (without ⇧ or ⌥)
    case optionSubmit    // ⌥⏎: a correction for after this answer while a task runs
    case escape
    case up
    case down
    case tab
    case commandDigit(Int)
    case commandShiftD
    case commandPeriod
    case commandOptionReturn   // ⌘⌥⏎: Run in Background (Session 2)
    case commandOptionP        // ⌘⌥P: pause after this step, or go on (Session 1)
}

enum ComposerTextMetrics {
    static let font: CGFloat = 14
    static let lineHeight: CGFloat = 20
    /// Text area without its 4/4/2/4 padding: 26 → 20, 180 → 174.
    static let minTextHeight: CGFloat = 20
    static let maxTextHeight: CGFloat = 174

    static func proposedSize(_ proposal: ProposedViewSize, height: CGFloat) -> CGSize {
        let offeredWidth = proposal.width ?? 0
        let width = offeredWidth.isFinite ? max(0, offeredWidth) : 0
        let textHeight = height.isFinite ? height : minTextHeight
        return CGSize(width: width, height: min(max(textHeight, minTextHeight), maxTextHeight))
    }
}

#if os(macOS)

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var isEditable: Bool
    @Binding var isFocused: Bool
    @Binding var height: CGFloat
    /// Bump to move focus into the field with the caret at the end.
    var focusRequest: Int
    /// Where a focus request puts the caret (UTF-16 offset). Nil = the end of the text. Set
    /// only for a request from outside the composer, which also brings the window forward.
    var caretUTF16Offset: Int? = nil
    var onKey: (ComposerKey) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ComposerNSTextView(frame: NSRect(x: 0, y: 0, width: 1,
                                                      height: ComposerTextMetrics.minTextHeight))
        textView.delegate = context.coordinator
        Self.configure(textView)
        textView.setAccessibilityLabel(placeholder)
        // Session 6: the process's one-time text setup runs now, not on the first key typed.
        ComposerTextWarmup.schedule()

        let scrollView = ComposerScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay

        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        scrollView.geometryDidChange = { [weak coordinator = context.coordinator] in
            coordinator?.scheduleMeasurement()
        }
        update(textView, coordinator: context.coordinator)
        return scrollView
    }

    /// The composer's text behaviour (also used by `ComposerTextWarmup`, so the warm-up
    /// exercises exactly what typing will).
    static func configure(_ textView: NSTextView) {
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = true
        textView.isAutomaticDashSubstitutionEnabled = true
        textView.isAutomaticTextReplacementEnabled = true
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        applyTypingAttributes(to: textView)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        context.coordinator.parent = self
        update(textView, coordinator: context.coordinator)
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            let caret = caretUTF16Offset
            DispatchQueue.main.async {
                guard textView.isEditable else { return }
                if caret != nil { textView.window?.makeKeyAndOrderFront(nil) }
                textView.window?.makeFirstResponder(textView)
                let length = (textView.string as NSString).length
                let range = NSRange(location: min(max(0, caret ?? length), length), length: 0)
                textView.setSelectedRange(range)
                if caret != nil { textView.scrollRangeToVisible(range) }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView,
                      context: Context) -> CGSize? {
        ComposerTextMetrics.proposedSize(proposal, height: height)
    }

    private func update(_ textView: ComposerNSTextView, coordinator: Coordinator) {
        if textView.string != text && !textView.hasMarkedText() {
            textView.string = text
        }
        // Also reconcile empty initial and width-only layouts. Coalesce outside
        // the SwiftUI update so measurement never publishes reentrant state.
        coordinator.scheduleMeasurement()
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.placeholder = placeholder
        textView.setAccessibilityPlaceholderValue(placeholder)
        textView.keyHandler = onKey
        textView.needsDisplay = true
    }

    static func applyTypingAttributes(to textView: NSTextView) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ComposerTextMetrics.lineHeight
        paragraph.maximumLineHeight = ComposerTextMetrics.lineHeight
        let font = NSFont.systemFont(ofSize: ComposerTextMetrics.font)
        textView.font = font
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.controlAccentColor
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: ComposerNSTextView?
        weak var scrollView: NSScrollView?
        private var measurementScheduled = false
        var lastFocusRequest: Int

        init(_ parent: ComposerTextView) {
            self.parent = parent
            self.lastFocusRequest = parent.focusRequest
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            scheduleMeasurement()
        }

        func textDidBeginEditing(_ notification: Notification) { parent.isFocused = true }
        func textDidEndEditing(_ notification: Notification) { parent.isFocused = false }

        func scheduleMeasurement() {
            guard !measurementScheduled else { return }
            measurementScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.measurementScheduled = false
                self.recalculateHeight()
            }
        }

        func recalculateHeight() {
            guard let textView, let scrollView, let layout = textView.layoutManager,
                  let container = textView.textContainer else { return }
            let width = scrollView.contentSize.width
            guard width.isFinite, width > 0 else { return }
            if abs(container.containerSize.width - width) > 0.5 {
                container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            }
            layout.ensureLayout(for: container)
            let contentHeight = max(ceil(layout.usedRect(for: container).height),
                                    ComposerTextMetrics.minTextHeight)
            let clamped = min(contentHeight, ComposerTextMetrics.maxTextHeight)
            let needsScroller = contentHeight > ComposerTextMetrics.maxTextHeight
            if scrollView.hasVerticalScroller != needsScroller {
                scrollView.hasVerticalScroller = needsScroller
            }
            let documentSize = NSSize(width: width,
                                      height: max(contentHeight, scrollView.contentSize.height))
            if abs(textView.frame.width - documentSize.width) > 0.5
                || abs(textView.frame.height - documentSize.height) > 0.5 {
                textView.setFrameSize(documentSize)
            }
            if abs(parent.height - clamped) > 0.5 { parent.height = clamped }
        }
    }
}

/// Native scrolling contributes no content-derived ideal width to SwiftUI.
/// Width changes are observed locally; no window geometry is written back.
final class ComposerScrollView: NSScrollView {
    var geometryDidChange: (() -> Void)?
    private var measuredSize = NSSize.zero

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func layout() {
        super.layout()
        let size = contentSize
        guard abs(size.width - measuredSize.width) > 0.5
            || abs(size.height - measuredSize.height) > 0.5 else { return }
        measuredSize = size
        geometryDidChange?()
    }
}

final class ComposerNSTextView: NSTextView {
    var keyHandler: ((ComposerKey) -> Bool)?
    var placeholder = ""

    override func keyDown(with event: NSEvent) {
        // Input methods own keys while composing (marked text).
        if !hasMarkedText(), let key = Self.key(for: event), keyHandler?(key) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, let key = Self.key(for: event),
           Self.isCommandKey(key), keyHandler?(key) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static func isCommandKey(_ key: ComposerKey) -> Bool {
        switch key {
        case .commandDigit, .commandShiftD, .commandPeriod, .commandOptionReturn, .commandOptionP: return true
        default: return false
        }
    }

    static func key(for event: NSEvent) -> ComposerKey? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let shift = flags.contains(.shift)
        let chars = event.charactersIgnoringModifiers ?? ""
        if command {
            if flags.contains(.option), event.keyCode == 36 || event.keyCode == 76 {
                return .commandOptionReturn
            }
            // By character, not key code: P is where the owner's layout puts it.
            if flags.contains(.option), !shift, chars.lowercased() == "p" { return .commandOptionP }
            if chars == "." { return .commandPeriod }
            if shift, chars.lowercased() == "d" { return .commandShiftD }
            if !shift, let digit = Int(chars), (1...3).contains(digit) { return .commandDigit(digit) }
            return nil
        }
        switch event.keyCode {
        case 36, 76:
            if shift { return nil }
            return flags.contains(.option) ? .optionSubmit : .submit
        case 53: return .escape
        case 126: return flags.isEmpty || flags == .numericPad || flags == [.numericPad, .function] ? .up : nil
        case 125: return flags.isEmpty || flags == .numericPad || flags == [.numericPad, .function] ? .down : nil
        case 48: return shift ? nil : .tab
        default: return nil
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ComposerTextMetrics.lineHeight
        paragraph.maximumLineHeight = ComposerTextMetrics.lineHeight
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.tertiaryLabelColor,
            .font: font ?? NSFont.systemFont(ofSize: ComposerTextMetrics.font),
            .paragraphStyle: paragraph,
        ]
        placeholder.draw(in: NSRect(x: 0, y: 0, width: bounds.width, height: ComposerTextMetrics.lineHeight),
                         withAttributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}


/// Session 6 · The first key typed into a fresh window used to cost 20–50 ms of the process's
/// one-time text setup (spell checking and text replacement starting, the composer font's
/// glyphs). The app pays it once, right after the first composer appears and before anyone
/// types: an offscreen text view configured exactly like the composer takes one character and
/// gives it back. Typing is untouched; nothing is shown or stored.
@MainActor
enum ComposerTextWarmup {
    private(set) static var isWarm = false
    private static var isScheduled = false

    /// After the current layout pass (never inside a key press).
    static func schedule() {
        guard !isWarm, !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async { warmNow() }
    }

    static func warmNow() {
        guard !isWarm else { return }
        isWarm = true
        let textView = ComposerNSTextView(frame: NSRect(x: 0, y: 0, width: 240,
                                                      height: ComposerTextMetrics.minTextHeight))
        ComposerTextView.configure(textView)
        textView.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        if let layout = textView.layoutManager, let container = textView.textContainer {
            layout.ensureLayout(for: container)
        }
        _ = NSSpellChecker.shared.checkSpelling(of: "warm up", startingAt: 0)
        textView.string = ""
    }
}

#else

struct ComposerTextView: View {
    @Binding var text: String
    var placeholder: String
    var isEditable: Bool
    @Binding var isFocused: Bool
    @Binding var height: CGFloat
    var focusRequest: Int
    var caretUTF16Offset: Int? = nil
    var onKey: (ComposerKey) -> Bool

    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: ComposerTextMetrics.font))
            .lineLimit(1...8)
            .focused($focused)
            .disabled(!isEditable)
            .onSubmit { _ = onKey(.submit) }
            .onChange(of: focused) { _, value in isFocused = value }
            .onChange(of: focusRequest) { _, _ in focused = true }
    }
}
#endif
