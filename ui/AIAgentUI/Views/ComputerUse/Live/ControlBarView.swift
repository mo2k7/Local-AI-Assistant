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
        }
        .foregroundStyle(.white)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(Capsule().fill(red ? LiveOverlayPalette.barRed : LiveOverlayPalette.purple))
        .shadow(color: .black.opacity(0.35), radius: 7, y: 4)
        .fixedSize()
        .animation(.easeOut(duration: 0.08), value: red)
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
#endif
