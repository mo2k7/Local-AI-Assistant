#if os(macOS)
import SwiftUI

/// Guard stop card, shown on the exact target (spec §2 / §8a, protocol C9).
///
/// Safety rules (the model enforces them; this view only renders them):
/// - Decisions in canonical order deny · once · task; Deny always.
/// - No default button: Return does nothing. Esc is Deny (`GuardCard.keyBinding`).
///   No key ever allows. Buttons are not focusable (`GuardCard.buttonsFocusable`).
/// - `what` is shown in full, verbatim (never Markdown), with blank / whitespace
///   runs made visible, a line count, a visible scroller and a banner when the
///   backend truncated it. Complete requests can be approved without scrolling.
/// - Only a real mouse click that starts on this live card can approve it;
///   high-risk requests also require device-owner authentication.
/// - The countdown is display only; the backend owns default-deny.
struct GuardCardView: View {
    @ObservedObject var model: LiveOverlayModel
    let card: GuardCard
    /// The what-box height for this placement (may be shrunk to fit the screen).
    var whatMaxHeight: CGFloat = GuardCardView.whatMaxHeight

    static let width: CGFloat = 420
    static let whatMaxHeight: CGFloat = 180
    /// Keep the detail viewport stable while the owner reads it.
    static let whatBoxVerticalElasticity: NSScrollView.Elasticity = .none
    private static let scrollSpace = "guardWhat"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "⚠ \(card.title)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(LiveOverlayPalette.deepRed)
                Spacer()
                Text(verbatim: model.countdownText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(white: 0.6))
            }
            if model.targetOffPrimary {
                banner(LiveOverlayModel.offDisplayNote)
            }
            if card.whatTruncated {
                banner(LiveOverlayModel.truncatedNote)
            }
            HStack {
                Text("Proposed action — waiting for your approval:").font(.system(size: 11))
                Spacer()
                if let more = model.guardWhatMoreBelow {
                    Text(verbatim: more)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LiveOverlayPalette.deepRed)
                }
            }
            whatBox
            if model.guardWhatNeedsScrolling {
                Text(verbatim: LiveOverlayModel.scrollHint)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(white: 0.45))
            }
            if !card.why.isEmpty {
                Text(verbatim: "Why: “\(card.why)”")
                    .font(.system(size: 11))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = card.permissionNote {
                // Ruling 99: the command runs without this app's permissions.
                Text(verbatim: note)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(white: 0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                ForEach(card.decisionButtons, id: \.self) { id in
                    guardButton(id)
                }
            }
            .padding(.top, 2)
            // Fixed height: the footer text changes as the card arms, and the
            // card must not resize (and move) under the pointer.
            Text(verbatim: footer)
                .font(.system(size: 10))
                .foregroundStyle(model.rejectionNote != nil ? LiveOverlayPalette.deepRed : Color(white: 0.45))
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .topLeading)
        }
        .foregroundStyle(Color(white: 0.07))
        .padding(10)
        .frame(width: Self.width, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(LiveOverlayPalette.red, lineWidth: 2))
        .shadow(color: .black.opacity(0.45), radius: 15, y: 12)
        .environment(\.colorScheme, .light)
        // A new request needs fresh geometry even when its text has the same size.
        .id(card.guardId)
    }

    private func banner(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(LiveOverlayPalette.deepRed))
    }

    private var whatBox: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Each line isolated left-to-right, so RTL letters can't reorder a command.
                Text(verbatim: card.whatIsEmpty ? "(no details given)" : model.guardWhatDisplayText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7)
                // Rulings 75b/77 (M4): the rights this run gets, in their own section
                // after the command and inside the same scroll box (read to the end
                // before Allow arms), one path per line.
                if !card.shellRightsLines.isEmpty {
                    Divider().padding(.horizontal, 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: GuardCard.rightsHeading)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(LiveOverlayPalette.deepRed)
                        ForEach(Array(card.shellRightsLines.enumerated()), id: \.offset) { _, line in
                            // Ruling 77g (M6): isolated left-to-right like the command.
                            Text(verbatim: GuardText.ltrIsolated(line))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(LiveOverlayPalette.deepRed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7)
                }
                // Non-ASCII details remain readable in the same scroll box.
                if !card.nonAsciiScalars.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: GuardCard.nonAsciiHeading)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(LiveOverlayPalette.deepRed)
                        ForEach(Array(card.nonAsciiScalars.enumerated()), id: \.offset) { _, entry in
                            Text(verbatim: entry).font(.system(size: 10, design: .monospaced))
                        }
                        if let more = card.nonAsciiMoreText {
                            Text(verbatim: more).font(.system(size: 10, weight: .semibold))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 7)
                    .padding(.bottom, 7)
                }
                // End sentinel for the overflow indicator.
                Color.clear.frame(height: 1)
                    .background(ScrollElasticityFixer(elasticity: Self.whatBoxVerticalElasticity,
                                                      onScrollView: { [weak model] in model?.guardWhatScrollView = $0 }))
            }
            .background(GeometryReader { g in
                let frame = g.frame(in: .named(Self.scrollSpace))
                Color.clear.preference(key: GuardWhatMeasurementKey.self,
                                       value: .init(content: .init(height: frame.height, endMaxY: frame.maxY)))
            })
        }
        .environment(\.layoutDirection, model.guardWhatLayoutDirection)
        .scrollIndicators(.visible)
        .coordinateSpace(.named(Self.scrollSpace))
        .frame(maxHeight: whatMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in
            Color.clear.preference(key: GuardWhatMeasurementKey.self, value: .init(
                viewport: g.size.height,
                viewportFrame: g.frame(in: .named(LiveOverlayRootView.space))))
        })
        // Report one layout snapshot directly. Relaying separate preferences
        // through @State can read the previous render's zero values and never
        // receive another callback when the actual geometry stays unchanged.
        .onPreferenceChange(GuardWhatMeasurementKey.self) { measured in
            MainActor.assumeIsolated {
                guard model.guardCard?.guardId == card.guardId else { return }
                // Preserve the viewport for real-scroll tracking.
                model.guardWhatViewportFrame = measured.viewportFrame
                model.guardWhatGeometry(viewport: measured.viewport ?? 0,
                                        content: measured.content?.height ?? 0,
                                        endMaxY: measured.content?.endMaxY ?? 0)
            }
        }
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(Color(red: 1, green: 0xF1 / 255.0, blue: 0xF2 / 255.0)))
    }

    private var footer: String {
        if card.answered { return "Sent — waiting for the agent…" }
        if card.authPending { return "Confirm with Touch ID or your password…" }
        if card.expired { return "Time ran out — the agent will not do this." }
        if let note = model.rejectionNote { return note }
        if !model.allowArmedShown && card.buttons.contains(where: GuardCard.allowButtons.contains) {
            return LiveOverlayModel.notArmedNote(card) + " · Esc = Deny"
        }
        if card.showingTarget { return "The target is outlined in red. Esc = Deny · ⌘⌥Esc stops everything" }
        return "Esc = Deny · ⌘⌥Esc stops everything"
    }

    @ViewBuilder
    private func guardButton(_ id: String) -> some View {
        let enabled = card.isLive && (!GuardCard.allowButtons.contains(id) || model.allowArmedShown)
        let button = Button {
            model.guardChoice(id)
        } label: {
            Text(verbatim: GuardCard.buttonTitle(for: id))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(foreground(id))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(background(id)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(border(id)))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .focusable(GuardCard.buttonsFocusable)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        switch GuardCard.keyBinding(for: id, steerConsumesEscape: model.steerConsumesEscape) {
        case .cancelAction:
            // Esc = Deny. Deliberately no `.defaultAction` anywhere on this card.
            button.keyboardShortcut(.cancelAction)
        case nil:
            button
        }
    }

    private func foreground(_ id: String) -> Color {
        switch id {
        case "deny": return .white
        case "once", "task": return LiveOverlayPalette.deepRed
        default: return Color(white: 0.07)
        }
    }

    private func background(_ id: String) -> Color {
        id == "deny" ? Color(red: 0x11 / 255.0, green: 0x18 / 255.0, blue: 0x27 / 255.0) : .white
    }

    private func border(_ id: String) -> Color {
        switch id {
        case "deny": return Color(red: 0x11 / 255.0, green: 0x18 / 255.0, blue: 0x27 / 255.0)
        case "once", "task": return Color(red: 0xFE / 255.0, green: 0xCD / 255.0, blue: 0xD3 / 255.0)
        default: return Color(red: 0xE5 / 255.0, green: 0xE7 / 255.0, blue: 0xEB / 255.0)
        }
    }
}

/// Sets the enclosing NSScrollView's vertical elasticity (SwiftUI has no
/// direct "no bounce" for a scrollable ScrollView on macOS 14).
private struct ScrollElasticityFixer: NSViewRepresentable {
    let elasticity: NSScrollView.Elasticity
    /// Reports the enclosing scroll view (Ruling 77c: the keyboard-scroll focus check).
    var onScrollView: ((NSScrollView) -> Void)? = nil

    /// Applies the elasticity as soon as it is inside a window (F7).
    final class FixerView: NSView {
        var elasticity: NSScrollView.Elasticity = .none
        var onScrollView: ((NSScrollView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            apply()
        }
        /// SwiftUI may build or swap the enclosing NSScrollView after this view joined the
        /// window; re-apply on every layout so a new scroll view never keeps its bounce.
        override func layout() {
            super.layout()
            apply()
        }
        func apply() {
            guard let scroll = enclosingScrollView else { return }
            onScrollView?(scroll)
            guard scroll.verticalScrollElasticity != elasticity else { return }
            scroll.verticalScrollElasticity = elasticity
        }
    }

    func makeNSView(context: Context) -> FixerView {
        let view = FixerView()
        view.elasticity = elasticity
        view.onScrollView = onScrollView
        return view
    }

    func updateNSView(_ view: FixerView, context: Context) {
        view.elasticity = elasticity
        view.onScrollView = onScrollView
        view.apply()
    }
}

struct GuardWhatContent: Equatable {
    let height: CGFloat
    let endMaxY: CGFloat
}

private struct GuardWhatMeasurement: Equatable {
    var viewport: CGFloat?
    var viewportFrame: CGRect?
    var content: GuardWhatContent?
}

private struct GuardWhatMeasurementKey: PreferenceKey {
    static let defaultValue = GuardWhatMeasurement()
    static func reduce(value: inout GuardWhatMeasurement, nextValue: () -> GuardWhatMeasurement) {
        let next = nextValue()
        if let viewport = next.viewport { value.viewport = viewport }
        if let frame = next.viewportFrame { value.viewportFrame = frame }
        if let content = next.content { value.content = content }
    }
}
#endif
