#if os(macOS)
import SwiftUI

/// Right-hand task panel: the task, steps (done ✓ / now → / next), what voice
/// heard and how the plan changed, errors, the mic strip, typed/point steering
/// and the mode chips `Auto | Step-by-step | Guard: strict`.
struct TaskPanelView: View {
    @ObservedObject var model: LiveOverlayModel
    let onSteerEditingEnded: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if model.panelCollapsed {
                if let step = model.currentStep {
                    stepRow(step, isNow: true)
                }
            } else {
                if !model.taskText.isEmpty {
                    Text(verbatim: model.taskText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                stepsList
                if let ask = model.ask { askBox(ask) }
                if let note = model.ownerInputLimitation ?? model.ownerInputNote { ownerInputBox(note) }
                if let heard = model.heard { heardBox(heard) }
                if let error = model.errorText { errorBox(error) }
                if let summary = model.summary { summaryBox(summary) }
                micStrip
                SteerInputView(model: model, onEditingEnded: onSteerEditingEnded)
                chips
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Color(white: 0.91))
        .padding(10)
        .frame(width: 300, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(LiveOverlayPalette.panel))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
    }

    private var header: some View {
        HStack {
            Text("TASK")
                .font(.system(size: 11, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(LiveOverlayPalette.lavender)
            Spacer()
            Button {
                model.panelCollapsed.toggle()
            } label: {
                Image(systemName: model.panelCollapsed ? "chevron.down" : "chevron.up")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(LiveOverlayPalette.lavender)
                    .padding(3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(model.panelCollapsed ? "Show the task panel" : "Collapse the task panel")
        }
    }

    private var stepsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.steps) { step in
                        stepRow(step, isNow: step.index == model.currentStep?.index)
                            .id(step.index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.currentStep?.index) { _, index in
                guard let index else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(index, anchor: .bottom) }
            }
        }
    }

    private func stepRow(_ step: LiveStep, isNow: Bool) -> some View {
        let marker: String
        switch step.status {
        case "done": marker = "✓ "
        case "failed": marker = "✗ "
        case "skipped": marker = "⤼ "
        case "proposed": marker = "? "
        default: marker = isNow ? "→ " : ""
        }
        let dim = step.status == "done" || step.status == "skipped"
        return Text(verbatim: marker + step.text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isNow ? LiveOverlayPalette.purple.opacity(0.35)
                          : step.status == "failed" ? LiveOverlayPalette.red.opacity(0.22)
                          : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isNow ? LiveOverlayPalette.purple : Color.clear, lineWidth: 1)
            )
            .opacity(dim ? 0.55 : 1)
    }

    /// `ui.ask`: the agent's question; the steer field takes focus to answer it.
    private func askBox(_ ask: LiveAsk) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("❓ The agent asks:").bold()
            Text(verbatim: ask.question).fixedSize(horizontal: false, vertical: true)
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 5).fill(LiveOverlayPalette.purple.opacity(0.25)))
    }

    /// T11: owner-input detection is limited (degraded) or paused (secure input).
    private func ownerInputBox(_ note: String) -> some View {
        Text(verbatim: "⚠︎ " + note)
            .fixedSize(horizontal: false, vertical: true)
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.orange.opacity(0.22)))
    }

    private func heardBox(_ heard: LiveHeard) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            (Text("🎙 Heard: ") + Text(verbatim: "“\(heard.text)”").bold()
                .foregroundColor(Color(red: 0x86 / 255.0, green: 0xEF / 255.0, blue: 0xAC / 255.0)))
                .fixedSize(horizontal: false, vertical: true)
            if !heard.effect.isEmpty {
                Text(verbatim: "→ \(heard.effect)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(LiveOverlayPalette.green.opacity(0.16)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(LiveOverlayPalette.green.opacity(0.55)))
    }

    private func errorBox(_ text: String) -> some View {
        Text(verbatim: "⚠ \(text)")
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(LiveOverlayPalette.red.opacity(0.2)))
    }

    private func summaryBox(_ text: String) -> some View {
        Text(verbatim: text.isEmpty ? "✓ Done" : "✓ \(text)")
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(LiveOverlayPalette.purple.opacity(0.3)))
    }

    private var micStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: model.listening ? "mic.fill" : "mic")
                .foregroundStyle(model.listening ? LiveOverlayPalette.green : LiveOverlayPalette.lavender)
                .accessibilityHidden(true)
            if model.listening {
                WaveStrip().frame(height: 8)
                Text("listening")
            } else {
                Text(verbatim: model.voiceStatus).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    private var chips: some View {
        HStack(spacing: 4) {
            ForEach(model.modeChips) { chip in
                let label = Text(verbatim: chip.title)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(chip.isOn ? LiveOverlayPalette.purple : Color.white.opacity(0.1)))
                if chip.isSelectable {
                    Button { model.selectMode(chip.id) } label: { label.contentShape(Capsule()) }
                        .buttonStyle(.plain)
                        .focusable(false)
                } else {
                    label
                }
            }
        }
        .padding(.top, 2)
    }
}

/// The mockup's dashed waveform strip.
private struct WaveStrip: View {
    var body: some View {
        Canvas { ctx, size in
            var x: CGFloat = 0
            while x < size.width {
                ctx.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)),
                         with: .color(LiveOverlayPalette.lavender.opacity(0.75)))
                x += 5
            }
        }
        .accessibilityHidden(true)
    }
}
#endif
