#if os(macOS)
import AppKit
import SwiftUI

/// Typed steering ("also cc Sam") plus the point-to-steer button.
/// Submitting sends `computer.steer {kind:"type"}`; the point button arms
/// point mode, where the next click on screen sends `{kind:"point"}`.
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

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "keyboard")
                .font(.system(size: 10))
                .foregroundStyle(LiveOverlayPalette.lavender)
                .accessibilityHidden(true)
            SteerTextField(model: model, handle: field, onEditingEnded: onEditingEnded)
                .frame(minHeight: 16, maxHeight: CGFloat(LiveOverlayModel.steerFieldMaxLines) * 15)
                .overlay(alignment: .topLeading) {
                    if !model.steerFieldHasText {
                        Text("Tell the agent…")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.4))
                            .allowsHitTesting(false)
                    }
                }
            Button { field.view?.submit() } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(LiveOverlayPalette.lavender)
                    .padding(4)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(model.feedbackSending || model.feedbackRetryingCancel)
            .help(model.feedbackStatus == "error" ? "Retry correction" : "Send to the agent")
            .accessibilityLabel("Send to the agent")
            if model.feedbackCanCancel {
                Button("Cancel") {
                    model.cancelFeedbackEditing()
                    if model.feedbackStatus == "cancelling" { field.view?.endEditing() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .focusable(false)
                .help("Cancel this correction and return control")
            }
            Button {
                field.view?.endEditing()
                model.beginPointing()
            } label: {
                Image(systemName: "hand.point.up.left.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(model.pointing ? Color.white : LiveOverlayPalette.lavender)
                    .padding(4)
                    .background(Circle().fill(model.pointing ? LiveOverlayPalette.purple : Color.clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Point at something on screen (“this one”)")
            .accessibilityLabel("Point at something on screen")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)))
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
        textColor = .white
        insertionPointColor = .white
        font = .systemFont(ofSize: 11)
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
