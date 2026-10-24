#if os(macOS)
import AppKit
import SwiftUI

/// The 1b correction field (always visible in the control bar): typed steering
/// ("also cc Sam"), the hold-to-talk mic and the point-to-steer button.
/// Submitting sends `computer.steer {kind:"type"}`; the point button arms
/// point mode, where the next click on screen sends `{kind:"point"}`.
/// The field takes key focus only when clicked (the panel is
/// `becomesKeyOnlyIfNeeded`), so keystrokes elsewhere still count as owner input.
/// Ruling 63: the model sends only for the owner's real Return in this field
/// or a real click on Send / Point; Esc here clears the field (never Deny).
/// Ruling 102: the field is an AppKit `SteerTextView` with a shadow buffer —
/// edits are accepted only during a real keystroke, and what is sent is the
/// shadow buffer, never whatever the view happens to hold.
/// `onEditingEnded` lets the controller hand keyboard focus back to the app
/// the agent is driving, so the agent's keystrokes never land in this field.
struct SteerInputView: View {
    @ObservedObject var model: LiveOverlayModel
    let onEditingEnded: @MainActor () -> Void

    @State private var field = SteerFieldHandle()

    /// One text line in the field (12.5 pt).
    static let lineHeight: CGFloat = 16
    static let minHeight: CGFloat = 32
    /// Rough characters per line in the bar's field (12.5 pt, ~380 pt wide).
    static let charactersPerLine = 55

    /// One line (the 32 pt 1b field) until the text needs more, then up to
    /// `steerFieldMaxLines`; past that the field scrolls.
    static func fieldHeight(for text: String) -> CGFloat {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, ($1.count + charactersPerLine - 1) / charactersPerLine) }
        return CGFloat(min(LiveOverlayModel.steerFieldMaxLines, max(1, lines))) * lineHeight
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let hasText = model.steerFieldHasText
        HStack(spacing: 8) {
            Icon(.pencil, size: 12)
                .foregroundStyle(Theme.fg2)
            SteerTextField(model: model, handle: field, onEditingEnded: onEditingEnded)
                .frame(height: Self.fieldHeight(for: model.steerShadowBuffer))
                .overlay(alignment: .leading) {
                    if !hasText {
                        Text(verbatim: model.correctionPlaceholder)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.fg3)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                }
            Text(verbatim: model.voiceHint)
                .font(.system(size: 10.5, weight: .medium).monospaced())
                .foregroundStyle(model.listening ? Theme.success : Theme.fg2)
                .lineLimit(1)
                .fixedSize()
            if !model.controlButtons.isEmpty { LiveTalkButton(model: model) }
            Button {
                field.view?.endEditing()
                model.beginPointing()
            } label: {
                Icon(.pointer, size: 11)
                    .foregroundStyle(model.pointing ? Theme.onFill : Theme.fg2)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(model.pointing ? Theme.accent : Theme.neutralFillSmall))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Point at something on screen (“this one”)")
            .accessibilityLabel("Point at something on screen")
            if model.feedbackCanCancel {
                Button("Cancel") {
                    model.cancelFeedbackEditing()
                    if model.feedbackStatus == "cancelling" { field.view?.endEditing() }
                }
                .buttonStyle(SmallNeutralButtonStyle())
                .focusable(false)
                .help("Cancel this correction and return control")
            }
            Button { field.view?.submit() } label: {
                Icon(.up, size: 11, weight: .bold)
                    .foregroundStyle(hasText ? Theme.onFill : Theme.fg3)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(hasText ? Theme.accent : Theme.fg1.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(model.feedbackSending || model.feedbackRetryingCancel)
            .help(model.feedbackStatus == "error" ? "Retry correction" : "Send to the agent")
            .accessibilityLabel("Send to the agent")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .frame(minHeight: Self.minHeight)
        .background(shape.fill(Theme.insetFill))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }
}

/// The steer field's scroll view: hidden from Accessibility (R101, T12 review).
final class SteerScrollView: NSScrollView {
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }
}

/// Lets the Send button reach the AppKit text view.
@MainActor
final class SteerFieldHandle {
    weak var view: SteerTextView?
}

/// The steer field (Ruling 102): a scrolling `SteerTextView`, up to four lines.
private struct SteerTextField: NSViewRepresentable {
    let model: LiveOverlayModel
    let handle: SteerFieldHandle
    let onEditingEnded: @MainActor () -> Void

    func makeNSView(context: Context) -> SteerScrollView {
        let scroll = SteerScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let view = SteerTextView(model: model)
        view.onEditingEnded = onEditingEnded
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        handle.view = view
        return scroll
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(seen: model.steerFocusRequests, cleared: model.steerClearRevision)
    }

    /// The last focus request the field acted on (`ui.ask`, 13b-2).
    @MainActor final class Coordinator {
        var seenFocusRequests: Int
        var seenClearRevision: Int
        init(seen: Int, cleared: Int) { seenFocusRequests = seen; seenClearRevision = cleared }
    }

    func updateNSView(_ scroll: SteerScrollView, context: Context) {
        guard let view = scroll.documentView as? SteerTextView else { return }
        view.onEditingEnded = onEditingEnded
        view.isEditable = !model.feedbackDraftLocked
        if context.coordinator.seenClearRevision != model.steerClearRevision {
            context.coordinator.seenClearRevision = model.steerClearRevision
            view.string = model.steerShadowBuffer
        }
        // An agent question arrived: put the owner's cursor in the field.
        if model.steerFocusRequests != context.coordinator.seenFocusRequests {
            context.coordinator.seenFocusRequests = model.steerFocusRequests
            view.window?.makeFirstResponder(view)
        }
    }
}

/// An `NSTextView` whose edits are accepted only while a real keystroke is
/// being dispatched (Ruling 102 / 91 / R41). Accessibility setters do nothing,
/// automatic substitutions are off, drags are not accepted, undo is off.
/// The model's accepted text is the shadow buffer: Return sends the buffer, and
/// if the view's string has drifted from it, nothing is sent (tainted).
@MainActor
final class SteerTextView: NSTextView {
    private weak var steerModel: LiveOverlayModel?
    var onEditingEnded: (@MainActor () -> Void)?

    init(model: LiveOverlayModel) {
        steerModel = model
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 220, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 16), textContainer: container)
        configure()
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        inlinePredictionType = .no
        if #available(macOS 15.0, *) { writingToolsBehavior = .none }   // no Writing Tools rewrites
        unregisterDraggedTypes()
        drawsBackground = false
        // Adaptive theme colours (light primary, dark supported).
        textColor = NSColor(Theme.fg1)
        insertionPointColor = NSColor(Theme.accent)
        font = .systemFont(ofSize: 12.5)
    }

    // MARK: Edits only during a real keystroke

    /// Ruling 106: the buffer changes only by this keystroke's delta, and
    /// only if the view still holds exactly the buffer.
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard let model = steerModel, model.steerEditAllowed() else { return false }
        let replacement = replacementString ?? ""
        guard let next = model.steerApplyKeystroke(viewText: string, range: affectedCharRange,
                                                   replacement: replacement) else { return false }
        if GuardText.removingInvisible(replacement) != replacement {
            // B3: the cleaned delta is what the field shows; the raw edit is dropped.
            string = next
            return false
        }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    /// Never reads the view's text into the buffer: it only checks they match.
    override func didChangeText() {
        super.didChangeText()
        steerModel?.steerVerifyView(string)
    }

    // MARK: Accessibility can't write

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }
    override func setAccessibilityValue(_ accessibilityValue: Any?) {}
    override func setAccessibilitySelectedTextRange(_ accessibilitySelectedTextRange: NSRange) {}
    override func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {}
    override func setAccessibilitySelectedTextRanges(_ accessibilitySelectedTextRanges: [NSValue]?) {}

    // MARK: Return / Esc / focus

    override func keyDown(with event: NSEvent) {
        // IME: while a composition is open, Return / Esc belong to the input
        // method (commit / cancel it); they never send or clear the field.
        if hasMarkedText(), event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
            super.keyDown(with: event)
            return
        }
        let plainReturn = (event.keyCode == 36 || event.keyCode == 76)
            && !event.modifierFlags.contains(.shift) && !event.modifierFlags.contains(.option)
        if plainReturn {
            submit()
            return
        }
        if event.keyCode == 53, !string.isEmpty || steerModel?.feedbackID != nil {
            // Esc clears a non-empty field (a real Esc also clears a taint);
            // with it empty, Esc travels on (Deny on a guard card).
            steerModel?.steerEscapePressed()
            if steerModel?.feedbackSending != true || steerModel?.feedbackStatus == "cancelling" {
                string = steerModel?.steerShadowBuffer ?? ""
                endEditing()
            }
            return
        }
        super.keyDown(with: event)
    }

    /// Send the shadow buffer (Return or a real click on Send).
    func submit() {
        guard let model = steerModel else { return }
        switch model.submitSteerView(string) {
        case .sent:
            if model.onFeedback == nil { string = "" }
            endEditing()
        case .taintedCleared:
            string = ""
            endEditing()
        case .refused:
            break
        }
    }

    func endEditing() {
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        steerModel?.steerFieldFocused = false
        onEditingEnded?()
    }

    override func becomeFirstResponder() -> Bool {
        // Ruling 106: drift that happened while unfocused taints before the
        // first keystroke.
        steerModel?.steerVerifyView(string)
        let ok = super.becomeFirstResponder()
        if ok {
            steerModel?.steerFieldFocused = true
            steerModel?.beginFeedbackEditing()
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { steerModel?.steerFieldFocused = false }
        return ok
    }
}
#endif
