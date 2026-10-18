#if os(macOS)
import SwiftUI

/// Typed steering ("also cc Sam") plus the point-to-steer button.
/// Submitting sends `computer.steer {kind:"type"}`; the point button arms
/// point mode, where the next click on screen sends `{kind:"point"}`.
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
            TextField("Tell the agent…", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand(perform: endEditing)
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
        model.steerTyped(text)
        text = ""
        endEditing()
    }

    private func endEditing() {
        focused = false
        onEditingEnded()
    }
}
#endif
