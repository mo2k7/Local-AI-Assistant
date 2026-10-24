#if os(macOS)
import SwiftUI

/// The 1b checklist card, top right (reference/ComputerUse.anatomy.md): the task,
/// its progress, the steps (done ✓ / now / next) with the owner's corrections as
/// "You:" lines, then what the agent asks, what voice heard, errors and the
/// summary. Undo and the mode choice `Auto | Step-by-step` sit in its footer.
/// The correction field itself lives in the control bar (`SteerInputView`).
struct TaskPanelView: View {
    @ObservedObject var model: LiveOverlayModel
    /// Kept for callers; the steer field moved to the control bar in 1b.
    let onSteerEditingEnded: @MainActor () -> Void

    static let width: CGFloat = 200

    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header
            progress
            if !model.panelCollapsed {
                stepsList
            }
            extras
            controls
            Text("Move your mouse or type and the agent stops at once.")
                .font(.system(size: 10.5))
                .lineSpacing(1.5)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 7)
                .padding(.horizontal, 12)
                .padding(.bottom, 9)
                .overlay(alignment: .top) {
                    Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
                }
        }
        .frame(width: Self.width, alignment: .leading)
        .background {
            ZStack {
                shape.fill(.regularMaterial)
                shape.fill(Theme.inputBackground)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
    }

    // MARK: Header and progress

    private var header: some View {
        Button {
            model.panelCollapsed.toggle()
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: model.checklistTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(verbatim: model.checklistSubtitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Icon(model.panelCollapsed ? .chevDown : .chevUp, size: 10, weight: .bold)
                    .foregroundStyle(Theme.fg2)
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(model.panelCollapsed ? "Show the steps" : "Hide the steps")
    }

    private var progress: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fg1.opacity(0.08))
                Capsule()
                    .fill(model.tone.color)
                    .frame(width: geo.size.width * model.checklistProgress)
            }
        }
        .frame(height: 3)
        .clipShape(Capsule())
        .padding(.horizontal, 12)
        .animation(Motion.resolved(.easeOut(duration: 0.2), reduceMotion: reduceMotion),
                   value: model.checklistProgress)
    }

    // MARK: Steps

    private var stepsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    notes(model.ownerNotes.filter { note in
                        note.stepIndex.map { index in !model.steps.contains { $0.index == index } } ?? true
                    })
                    deniedLines(model.denials.filter { denial in
                        denial.stepIndex.map { index in !model.steps.contains { $0.index == index } } ?? true
                    })
                    ForEach(model.steps) { step in
                        VStack(alignment: .leading, spacing: 0) {
                            stepRow(step)
                            notes(model.ownerNotes(forStep: step.index))
                            deniedLines(model.denials(forStep: step.index))
                        }
                        .id(step.index)
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.currentStep?.index) { _, index in
                guard let index else { return }
                withAnimation(Motion.resolved(.easeOut(duration: 0.15), reduceMotion: reduceMotion)) {
                    proxy.scrollTo(index, anchor: .bottom)
                }
            }
        }
    }

    private func stepRow(_ step: LiveStep) -> some View {
        let mark = model.stepMark(step)
        let tone = Self.markColor(mark)
        let isNow: Bool = { if case .current = mark { return true }; return false }()
        let quiet = mark == .pending || mark == .skipped
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            LiveStepIcon(mark: mark, spinning: isNow && model.isActivelyRunning && !reduceMotion)
                .frame(width: 14, height: 14)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(verbatim: step.text)
                .font(.system(size: 11.5, weight: isNow ? .semibold : .regular))
                .foregroundStyle(quiet ? Theme.fg2 : Theme.fg1)
                .strikethrough(mark == .skipped)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isNow ? tone.tint(10) : .clear))
    }

    @ViewBuilder
    private func notes(_ notes: [LiveOwnerNote]) -> some View {
        ForEach(notes) { note in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("You:")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.ink(\.primaryBlue, share: 0.8))
                Text(verbatim: note.text)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
            .padding(.leading, 28)
            .padding(.trailing, 6)
            .padding(.bottom, 4)
        }
    }

    /// C7: what the owner denied, under the step it was asked in. Display only: no
    /// button, so nothing here can ask for it again.
    @ViewBuilder
    private func deniedLines(_ denials: [LiveDenial]) -> some View {
        ForEach(denials) { denial in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Icon(.x, size: 10, weight: .semibold)
                    .foregroundStyle(Theme.fg2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: denial.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.fg1)
                    Text(verbatim: LiveDenial.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.fg2)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
            .padding(.leading, 28)
            .padding(.trailing, 6)
            .padding(.bottom, 4)
        }
    }

    static func markColor(_ mark: LiveStepMark) -> Color {
        switch mark {
        case .done: return Theme.success
        case .failed: return Theme.danger
        case .skipped, .pending: return Theme.fg3
        case .current(let tone): return tone.color
        }
    }

    // MARK: Asks, voice, errors, summary

    @ViewBuilder
    private var extras: some View {
        let items = extraItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items, id: \.title) { item in
                    note(icon: item.icon, tone: item.tone, title: item.title, body: item.body)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            .padding(.top, model.panelCollapsed ? 6 : 0)
        }
    }

    private struct ExtraItem {
        let icon: IconKey
        let tone: Color
        let title: String
        let body: String
    }

    private var extraItems: [ExtraItem] {
        var items: [ExtraItem] = []
        // `ui.ask`: the agent's question; the correction field takes focus to answer it.
        if let ask = model.ask {
            items.append(ExtraItem(icon: .info, tone: Theme.accent, title: "The agent asks", body: ask.question))
        }
        // T11: owner-input detection is limited (degraded) or paused (secure input).
        if let note = model.ownerInputLimitation ?? model.ownerInputNote {
            items.append(ExtraItem(icon: .warn, tone: Theme.warning, title: "Your input", body: note))
        }
        if !model.panelCollapsed, let heard = model.heard {
            let body = heard.effect.isEmpty ? "“\(heard.text)”" : "“\(heard.text)”\n\(heard.effect)"
            items.append(ExtraItem(icon: .mic, tone: Theme.success, title: "Heard", body: body))
        }
        if let error = model.errorText {
            items.append(ExtraItem(icon: .warn, tone: Theme.danger, title: "Problem", body: error))
        }
        if let summary = model.summary {
            items.append(ExtraItem(icon: .check, tone: Theme.success, title: "Done",
                                   body: summary.isEmpty ? "Finished." : summary))
        }
        return items
    }

    private func note(icon: IconKey, tone: Color, title: String, body: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Icon(icon, size: 10.5)
                .foregroundStyle(tone)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                Text(verbatim: body)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tone.tint(10)))
    }

    // MARK: Undo and mode

    @ViewBuilder
    private var controls: some View {
        let chips = model.modeChips
        let selectable = chips.filter(\.isSelectable)
        let fixed = chips.filter { !$0.isSelectable }
        if !model.isFinished && model.state != "stopped" {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(selectable) { chip in
                        // Switching to Auto hands autonomy back: the model needs a real click (C1).
                        Button { model.selectMode(chip.id) } label: {
                            Text(verbatim: chip.title)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(chip.isOn ? Theme.fg1 : Theme.fg2)
                                .padding(.horizontal, 7)
                                .frame(height: 20)
                                .background(Capsule().fill(chip.isOn ? Theme.neutralFillHover : .clear))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                    }
                }
                HStack(spacing: 6) {
                    if let undo = model.undoControlButton {
                        // Undo makes the executor act: the model needs a real click (Ruling 62).
                        Button { model.control(undo.action) } label: {
                            HStack(spacing: 4) {
                                if let icon = undo.icon { Icon(icon, size: 10) }
                                Text(verbatim: undo.title)
                            }
                        }
                        .buttonStyle(SmallNeutralButtonStyle())
                        .focusable(false)
                        .help(undo.help)
                    }
                    Spacer(minLength: 0)
                    if !fixed.isEmpty {
                        Text(verbatim: fixed.map(\.title).joined(separator: " · "))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.fg2)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .padding(.top, 2)
        }
    }
}

/// A checklist row's marker: check, x, minus, a spinner while running, a hand while
/// paused, a dot while waiting for you, an empty circle for steps to come.
struct LiveStepIcon: View {
    let mark: LiveStepMark
    let spinning: Bool
    @State private var angle: Double = 0

    var body: some View {
        Group {
            switch mark {
            case .done: Icon(.check, size: 11, weight: .bold).foregroundStyle(Theme.success)
            case .failed: Icon(.x, size: 11, weight: .bold).foregroundStyle(Theme.danger)
            case .skipped: Icon(.minus, size: 11).foregroundStyle(Theme.fg3)
            case .pending: Icon(.circle, size: 11).foregroundStyle(Theme.fg3)
            case .current(let tone):
                switch tone {
                case .running:
                    ZStack {
                        Circle().strokeBorder(Theme.accent.tint(25), lineWidth: 1.6)
                        Circle()
                            .trim(from: 0, to: 0.25)
                            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                            .padding(0.8)
                            .rotationEffect(.degrees(angle))
                    }
                    .frame(width: 10, height: 10)
                    .onAppear { spin() }
                    .onChange(of: spinning) { _, _ in spin() }
                case .paused, .ended: Icon(.hand, size: 11).foregroundStyle(tone.color)
                case .waiting, .done: Icon(.dot, size: 7).foregroundStyle(tone.color)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func spin() {
        guard spinning else { angle = 0; return }
        withAnimation(.linear(duration: Motion.spinnerPeriod).repeatForever(autoreverses: false)) {
            angle = 360
        }
    }
}
#endif
