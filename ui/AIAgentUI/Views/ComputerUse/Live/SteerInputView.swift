#if os(macOS)
import SwiftUI

/// Typed steering ("also cc Sam") plus the point-to-steer button.
/// Submitting sends `computer.steer {kind:"type"}`; the point button arms
/// point mode, where the next click on screen sends `{kind:"point"}`.
/// Ruling 63: the model sends only for the owner's real Return in this field
/// or a real click on Send / Point; Esc here clears the field (never Deny).
/// `onEditingEnded` lets the controller hand keyboard focus back to the app
/// the agent is driving, so the agent's keystrokes never land in this field.
struct SteerInputView: View {
    @ObservedObject var model: LiveOverlayModel
    let onEditingEnded: @MainActor () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "keyboard")
                .font(.system(size: 10))
                .foregroundStyle(LiveOverlayPalette.lavender)
                .accessibilityHidden(true)
            // Multi-line (up to 4 lines, then scroll). Every edit is judged in
            // the setter, synchronously inside the keyDown dispatch (Ruling 91);
            // invisible characters are removed, never shown as markers (B3).
            TextField("Tell the agent…", text: Binding(
                get: { text },
                set: { text = model.steerFieldSet($0) }
            ), axis: .vertical)
                .lineLimit(1...LiveOverlayModel.steerFieldMaxLines)
                .autocorrectionDisabled()
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand {
                    // Esc clears a non-empty field (a real Esc also clears a
                    // taint); with it empty, Esc is Deny again.
                    if !text.isEmpty {
                        model.steerEscapePressed()
                        model.steerClearRequested()
                        text = ""
                    }
                    endEditing()
                }
                .onChange(of: focused) { _, isFocused in model.steerFieldFocused = isFocused }
            Button(action: submit) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(LiveOverlayPalette.lavender)
                    .padding(4)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Send to the agent")
            .accessibilityLabel("Send to the agent")
            Button {
                endEditing()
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

    private func submit() {
        switch model.submitSteer(text) {
        case .sent, .taintedCleared:
            text = ""  // the model expects this clear
            endEditing()
        case .refused:
            break  // not the owner's real Return / click: keep the text
        }
    }

    private func endEditing() {
        focused = false
        model.steerFieldFocused = false
        onEditingEnded()
    }
}
#endif
