#if os(macOS)
import SwiftUI

/// The 1b control bar (reference/ComputerUse.anatomy.md, variant b): bottom centre,
/// two rows. A segmented progress strip; the state ring, current action and step,
/// then Pause · Take Over · Stop at equal width; and the always-visible correction
/// field (`SteerInputView`, hold fn to talk).
///
/// Every button only calls `model.control(_:)`, which reacts locally at once and
/// forwards to the backend; controls that hand autonomy back (resume, hand back,
/// go, undo) accept only a real click there (C1, Ruling 62). Nothing here is
/// keyboard-focusable and no key is bound.
struct ControlBarView: View {
    @ObservedObject var model: LiveOverlayModel
    /// The correction field's "editing ended": the controller hands keyboard focus
    /// back to the app the agent is driving.
    var onSteerEditingEnded: @MainActor () -> Void = {}

    static let width: CGFloat = 640
    static let rowHeight: CGFloat = 52
    static let buttonHeight: CGFloat = 30
    /// Equal-width control buttons (`EqualButtonRow`); the row is sized to the count.
    static let buttonWidth: CGFloat = 96
    static let buttonGap: CGFloat = 6

    static func buttonRowWidth(count: Int) -> CGFloat {
        count == 0 ? 0 : CGFloat(count) * buttonWidth + CGFloat(count - 1) * buttonGap
    }

    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let headline = model.barHeadline
        let buttons = model.barControlButtons
        VStack(spacing: 0) {
            segments
            HStack(spacing: 10) {
                LiveStateRing(tone: model.tone, pulsing: model.isActivelyRunning && !reduceMotion)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: headline.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !headline.subtitle.isEmpty || headline.agentText != nil {
                        Self.subtitleLine(headline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !buttons.isEmpty {
                    EqualButtonRow(
                        Self.items(for: buttons) { action in model.control(action) },
                        height: Self.buttonHeight,
                        cornerRadius: 8,
                        font: Theme.Fonts.button,
                        spacing: Self.buttonGap,
                        allowsKeyboardActivation: false,
                        escapeTriggersDeny: false)
                        .frame(width: Self.buttonRowWidth(count: buttons.count))
                }
            }
            .frame(height: Self.rowHeight)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            if model.showsCorrectionField {
                SteerInputView(model: model, onEditingEnded: onSteerEditingEnded)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
            }
        }
        .frame(width: Self.width)
        .background {
            ZStack {
                shape.fill(.regularMaterial)
                shape.fill(Theme.inputBackground)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(edgeColor, lineWidth: 1))
        .themeShadow(ThemeShadow(y: 14, blur: 34, color: ThemeRGBA(0, 0, 0, 0.26)))
        .animation(Motion.resolved(Motion.segment, reduceMotion: reduceMotion), value: model.tone)
        // Notices sit just above the bar (they never move it or take clicks).
        .overlay(alignment: .top) {
            LiveBarNotices(model: model)
                .alignmentGuide(.top) { $0[.bottom] + 14 }
                .allowsHitTesting(false)
        }
    }

    /// The subtitle: the overlay's own step line, then (C33) the agent's words, marked as
    /// agent text: the agent glyph, quotes, the secondary colour. Agent text never sits in
    /// the title slot or takes the title style.
    @ViewBuilder
    static func subtitleLine(_ headline: LiveBarHeadline) -> some View {
        HStack(spacing: 4) {
            if !headline.subtitle.isEmpty {
                Text(verbatim: headline.subtitle)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let agent = headline.agentText {
                if !headline.subtitle.isEmpty {
                    Text(verbatim: "·").foregroundStyle(Theme.fg3)
                }
                Icon(.brain, size: 10)
                    .foregroundStyle(Theme.fg3)
                    .accessibilityLabel("The agent says")
                Text(verbatim: agent.display)
                    .italic()
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("bar.agentText")
            }
        }
        .font(.system(size: 11, weight: .medium))
    }

    /// Edge: blue 40% while running, orange 55% while waiting for you, else the hairline.
    private var edgeColor: Color {
        switch model.tone {
        case .running: return Theme.accent.tint(40)
        case .waiting: return Theme.warning.tint(55)
        default: return Theme.glassStroke
        }
    }

    private var segments: some View {
        HStack(spacing: 3) {
            ForEach(Array(model.progressSegments.enumerated()), id: \.offset) { _, mark in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Self.segmentColor(mark, stopped: model.state == "stopped"))
                    .frame(height: 3)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    static func segmentColor(_ mark: LiveStepMark, stopped: Bool) -> Color {
        switch mark {
        case .done: return stopped ? Theme.fg3 : Theme.success
        case .failed: return Theme.danger
        case .skipped: return Theme.fg3
        case .current(let tone): return tone.color
        case .pending: return Theme.emptyTrack
        }
    }

    /// The bar's buttons (pure, tested): equal neutral items, none bound to a key.
    static func items(
        for buttons: [LiveControlButton], control: @escaping @MainActor (String) -> Void
    ) -> [EqualButtonRow.Item] {
        buttons.map { button in
            EqualButtonRow.Item(id: "bar.\(button.action)", title: button.title, icon: button.icon,
                                role: .neutral, help: button.help, action: { control(button.action) })
        }
    }
}

/// The 30 pt state ring: brain while working, hand while paused, check when done,
/// stop when ended. Pulses (1.6 s) only while running and Reduce Motion is off.
struct LiveStateRing: View {
    let tone: LiveTone
    let pulsing: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(tone.color, lineWidth: 1.5)
                .opacity(pulsing ? (pulse ? 0.15 : 0.5) : 0.4)
                .scaleEffect(pulsing && pulse ? 1.25 : 1)
            Icon(icon, size: iconSize, weight: .semibold)
                .foregroundStyle(tone.color)
        }
        .frame(width: 30, height: 30)
        .onAppear { startPulse() }
        .onChange(of: pulsing) { _, _ in startPulse() }
        .accessibilityHidden(true)
    }

    private var icon: IconKey {
        switch tone {
        case .done: return .check
        case .paused: return .hand
        case .ended: return .stop
        case .running, .waiting: return .brain
        }
    }

    private var iconSize: CGFloat {
        switch tone {
        case .ended: return 11
        case .running, .waiting: return 15
        case .done, .paused: return 14
        }
    }

    private func startPulse() {
        guard pulsing else {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { pulse = false }
            return
        }
        withAnimation(.easeInOut(duration: Motion.scanPeriod / 2).repeatForever(autoreverses: true)) {
            pulse = true
        }
    }
}

/// A refusal note (B1: a refused control is never silent), the field's own notice,
/// and the 2 s "Correction sent" toast, stacked above the bar.
private struct LiveBarNotices: View {
    @ObservedObject var model: LiveOverlayModel
    @State private var toastRevision = 0
    @State private var toastShown = false
    @ReducedMotion private var reduceMotion

    var body: some View {
        VStack(spacing: 6) {
            if let notice = model.barNotice ?? model.steerNotice {
                pill(icon: .warn, tone: Theme.danger, text: notice)
            }
            // C7: the denied state while the agent carries on. Display only: nothing to
            // click, and no way to ask for the same action again.
            if let denial = model.deniedNotice {
                pill(icon: .x, tone: Theme.fg2, text: denial)
                    .transition(.riseIn())
            }
            if toastShown {
                pill(icon: .check, tone: Theme.success, text: LiveOverlayModel.correctionSentNote)
                    .transition(.riseIn())
            }
        }
        .fixedSize()
        .animation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion), value: toastShown)
        .animation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion), value: model.deniedNotice)
        .task(id: model.correctionSentRevision) {
            // Presentation only: the toast hides itself after 2 s (ComputerUse.logic.md).
            guard model.correctionSentRevision != 0 else { return }
            toastShown = true
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            toastShown = false
        }
    }

    private func pill(icon: IconKey, tone: Color, text: String) -> some View {
        HStack(spacing: 7) {
            Icon(icon, size: 12)
                .foregroundStyle(tone)
            Text(verbatim: text)
                .font(Theme.Fonts.toast)
                .foregroundStyle(Theme.fg1)
                .lineLimit(1)
        }
        .padding(.leading, 10)
        .padding(.trailing, 13)
        .frame(height: 30)
        .background(Capsule().fill(Theme.inputBackground))
        .overlay(Capsule().strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
    }
}

/// "You’re in control" (ComputerUse.anatomy.md banner): shown while the owner holds
/// the controls (taken over or paused). Hand Back goes through `model.control(_:)`
/// (`hand_back` / `resume`), which accepts only a real click (C1). The overlay stays
/// click-through outside this banner.
struct LiveInControlBanner: View {
    @ObservedObject var model: LiveOverlayModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.accent.tint(14))
                Icon(.hand, size: 14)
                    .foregroundStyle(Theme.ink(\.primaryBlue, share: 0.8))
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text("You’re in control")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                Text(verbatim: model.inControlText)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.fg2)
            }
            .fixedSize()
            // `hand_back` after a take-over, `resume` after Pause: both need a real click (C1).
            if let handBack = model.handBackControlButton {
                Button(handBack.title) { model.control(handBack.action) }
                    .buttonStyle(NeutralButtonStyle())
                    .focusable(false)
                    .help(handBack.help)
            }
        }
        .padding(.vertical, 10)
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .background {
            ZStack {
                shape.fill(.regularMaterial)
                shape.fill(Theme.inputBackground)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .fixedSize()
    }
}

/// Hold-to-talk mic. A press gesture, not a Button: there is no Accessibility
/// "press" that could start listening on the agent's behalf (a transcript is
/// owner-level steering). The model accepts only the real mouse-down being
/// dispatched (Ruling 58); disappearing mid-hold cancels (nothing is sent).
struct LiveTalkButton: View {
    @ObservedObject var model: LiveOverlayModel
    @State private var pressed = false

    var body: some View {
        Icon(.mic, size: 11)
            .symbolVariant(model.listening ? .fill : .none)
            .foregroundStyle(model.listening ? Theme.success : Theme.fg2)
            .frame(width: 24, height: 24)
            .background(Circle().fill(pressed ? Theme.neutralFillHover : Theme.neutralFillSmall))
            .contentShape(Circle())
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
