#if os(macOS)
import SwiftUI

/// Top control bar: `● Agent working · listening [⏸ Pause] [↶ Undo] [✋ Take over] [■ Stop]`.
/// Purple normally, red while a guard waits. Buttons react locally at once
/// (`LiveOverlayModel.control`) and forward to the backend.
struct ControlBarView: View {
    @ObservedObject var model: LiveOverlayModel

    var body: some View {
        let red = model.isFrameRed
        HStack(spacing: 6) {
            liveDot(red: red)
            Text(verbatim: model.barTitle)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .padding(.trailing, 2)
            ForEach(model.controlButtons) { button in
                Button {
                    model.control(button.action)
                } label: {
                    Text(verbatim: button.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(button.isStop
                                         ? (red ? LiveOverlayPalette.deepRed : LiveOverlayPalette.deepPurple)
                                         : Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(button.isStop ? Color.white : Color.white.opacity(0.18))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(help(for: button.action))
            }
            if !model.controlButtons.isEmpty { TalkButton(model: model) }
        }
        .foregroundStyle(.white)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(Capsule().fill(red ? LiveOverlayPalette.barRed : LiveOverlayPalette.purple))
        .shadow(color: .black.opacity(0.35), radius: 7, y: 4)
        .fixedSize()
        .animation(.easeOut(duration: 0.08), value: red)
        // A refused control is never silent (B1): the note shows under the bar.
        .overlay(alignment: .bottom) {
            if let notice = model.barNotice {
                Text(verbatim: notice)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(LiveOverlayPalette.deepRed))
                    .fixedSize()
                    .offset(y: 28)
            }
        }
    }

    private func liveDot(red: Bool) -> some View {
        let color = red ? Color(red: 0xFD / 255.0, green: 0xE0 / 255.0, blue: 0x47 / 255.0) : LiveOverlayPalette.green
        return Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .background(Circle().fill(color.opacity(0.35)).frame(width: 13, height: 13))
            .accessibilityHidden(true)
    }

    private func help(for action: String) -> String {
        switch action {
        case "stop": return "Stop the task (⌘⌥Esc works any time)"
        case "take_over": return "You drive; the agent watches until you hand back"
        case "undo": return "Undo the last step, if it can be undone"
        case "step_go": return "Do the proposed step"
        case "step_skip": return "Skip the proposed step"
        default: return ""
        }
    }
}

/// Hold-to-talk mic. A press gesture, not a Button: there is no Accessibility
/// "press" that could start listening on the agent's behalf (a transcript is
/// owner-level steering). The model accepts only the real mouse-down being
/// dispatched (Ruling 58); disappearing mid-hold cancels (nothing is sent).
private struct TalkButton: View {
    @ObservedObject var model: LiveOverlayModel
    @State private var pressed = false

    var body: some View {
        Image(systemName: model.listening ? "mic.fill" : "mic")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(model.listening ? LiveOverlayPalette.green : Color.white)
            .frame(width: 26, height: 20)
            .background(Capsule().fill(Color.white.opacity(pressed ? 0.35 : 0.18)))
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        model.talkPressed()
                    }
                    .onEnded { _ in
                        pressed = false
                        model.talkReleased()
                    }
            )
            .onDisappear {
                pressed = false
                model.talkButtonDisappeared()
            }
            .help("Hold to talk (or hold fn)")
            .accessibilityLabel("Hold to talk")
    }
}
#endif
