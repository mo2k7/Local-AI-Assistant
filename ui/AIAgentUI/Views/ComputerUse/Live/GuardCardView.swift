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

    static let width: CGFloat = 420
    static let whatMaxHeight: CGFloat = 180
    private static let scrollSpace = "guardWhat"

    @State private var viewportHeight: CGFloat = 0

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
            if card.whatTruncated {
                Text("The details were cut short — you are not seeing everything the agent will do.")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(LiveOverlayPalette.deepRed))
            }
            HStack {
                Text("The agent wants to:").font(.system(size: 11))
                Spacer()
                if card.whatLineCount > 1 {
                    Text(verbatim: "\(card.whatLineCount) lines")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(white: 0.45))
                }
            }
            whatBox
            if !card.why.isEmpty {
                Text(verbatim: "Why: “\(card.why)”")
                    .font(.system(size: 11))
                    .lineLimit(4)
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

    private var whatBox: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: card.whatIsEmpty ? "(no details given)" : card.what)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7)
                // End sentinel: once it is inside the viewport the owner has
                // seen everything (or it all fits).
                Color.clear
                    .frame(height: 1)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: GuardWhatEndKey.self,
                                               value: g.frame(in: .named(Self.scrollSpace)).maxY)
                    })
            }
        }
        .scrollIndicators(.visible)
        .coordinateSpace(.named(Self.scrollSpace))
        .frame(maxHeight: Self.whatMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in
            Color.clear.preference(key: GuardWhatViewportKey.self, value: g.size.height)
        })
        .onPreferenceChange(GuardWhatViewportKey.self) { height in
            MainActor.assumeIsolated { viewportHeight = height }
        }
        .onPreferenceChange(GuardWhatEndKey.self) { endY in
            MainActor.assumeIsolated {
                if viewportHeight > 0, endY <= viewportHeight + 1 { model.guardWhatReachedEnd() }
            }
        }
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(Color(red: 1, green: 0xF1 / 255.0, blue: 0xF2 / 255.0)))
    }

    private var footer: String {
        if card.answered { return "Sent — waiting for the agent…" }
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
        switch GuardCard.keyBinding(for: id) {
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

private struct GuardWhatEndKey: PreferenceKey {
    static let defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct GuardWhatViewportKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
#endif
