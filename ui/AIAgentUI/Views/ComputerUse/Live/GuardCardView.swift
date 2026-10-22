#if os(macOS)
import SwiftUI

/// Guard stop card, shown on the exact target (spec §2 / §8a, protocol C9).
///
/// Safety rules (the model enforces them; this view only renders them):
/// - Buttons in canonical order deny · show_first · once · task; Deny always.
/// - No default button: Return does nothing. Esc is Deny (`GuardCard.keyBinding`).
///   No key ever allows. Buttons are not focusable (`GuardCard.buttonsFocusable`).
/// - `what` is shown in full, verbatim (never Markdown), with blank / whitespace
///   runs made visible, a line count, a visible scroller and a banner when the
///   backend truncated it. Allow stays disabled until the end has been seen.
/// - Allow arms only after a real pointer entry from outside and a 600 ms
///   dwell, and only a real mouse click that started on the armed card counts.
/// - The countdown is display only; the backend owns default-deny.
struct GuardCardView: View {
    @ObservedObject var model: LiveOverlayModel
    let card: GuardCard
    /// The what-box height for this placement (may be shrunk to fit the screen).
    var whatMaxHeight: CGFloat = GuardCardView.whatMaxHeight

    static let width: CGFloat = 420
    static let whatMaxHeight: CGFloat = 180
    /// B4: no overscroll bounce on the what-box (a bounce would move the end
    /// sentinel without a trusted scroll and close the read-to-end gate).
    static let whatBoxVerticalElasticity: NSScrollView.Elasticity = .none
    private static let scrollSpace = "guardWhat"

    @State private var viewportHeight: CGFloat = 0
    @State private var content = GuardWhatContent(height: 0, endMaxY: 0)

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
                Text("The agent wants to:").font(.system(size: 11))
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
                ForEach(card.buttons, id: \.self) { id in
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
                // Ruling 78: inside the scrolled content, so the read-to-end
                // gate covers it.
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
                // End sentinel: its position against the viewport is the live
                // read-to-end gate (fits, or scrolled to the end).
                Color.clear.frame(height: 1)
                    .background(ScrollElasticityFixer(elasticity: Self.whatBoxVerticalElasticity))
            }
            .background(GeometryReader { g in
                let frame = g.frame(in: .named(Self.scrollSpace))
                Color.clear.preference(key: GuardWhatContentKey.self,
                                       value: GuardWhatContent(height: frame.height, endMaxY: frame.maxY))
            })
        }
        .environment(\.layoutDirection, model.guardWhatLayoutDirection)
        .scrollIndicators(.visible)
        .coordinateSpace(.named(Self.scrollSpace))
        .frame(maxHeight: whatMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in
            Color.clear
                .preference(key: GuardWhatViewportKey.self, value: g.size.height)
                .preference(key: GuardWhatViewportFrameKey.self,
                            value: g.frame(in: .named(LiveOverlayRootView.space)))
        })
        .onPreferenceChange(GuardWhatViewportFrameKey.self) { frame in
            // V1: only real scrolls inside this box can move the read-to-end gate.
            MainActor.assumeIsolated { model.guardWhatViewportFrame = frame }
        }
        // Both handlers re-evaluate with the latest of both values (B2).
        .onPreferenceChange(GuardWhatViewportKey.self) { height in
            MainActor.assumeIsolated {
                viewportHeight = height
                reportGeometry()
            }
        }
        .onPreferenceChange(GuardWhatContentKey.self) { measured in
            MainActor.assumeIsolated {
                content = measured
                reportGeometry()
            }
        }
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(Color(red: 1, green: 0xF1 / 255.0, blue: 0xF2 / 255.0)))
    }

    private func reportGeometry() {
        model.guardWhatGeometry(viewport: viewportHeight, content: content.height, endMaxY: content.endMaxY)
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

    /// Applies the elasticity as soon as it is inside a window (F7).
    final class FixerView: NSView {
        var elasticity: NSScrollView.Elasticity = .none
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            apply()
        }
        func apply() { enclosingScrollView?.verticalScrollElasticity = elasticity }
    }

    func makeNSView(context: Context) -> FixerView {
        let view = FixerView()
        view.elasticity = elasticity
        return view
    }

    func updateNSView(_ view: FixerView, context: Context) {
        view.elasticity = elasticity
        view.apply()
    }
}

private struct GuardWhatViewportFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

struct GuardWhatContent: Equatable {
    let height: CGFloat
    let endMaxY: CGFloat
}

private struct GuardWhatContentKey: PreferenceKey {
    static let defaultValue = GuardWhatContent(height: 0, endMaxY: 0)
    static func reduce(value: inout GuardWhatContent, nextValue: () -> GuardWhatContent) { value = nextValue() }
}

private struct GuardWhatViewportKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
#endif
