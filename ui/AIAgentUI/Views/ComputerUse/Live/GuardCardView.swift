#if os(macOS)
import SwiftUI

/// Guard stop card, shown on the exact target (spec §2 / §8a, protocol C9).
///
/// Safety rules:
/// - Exactly the buttons the payload listed, in its order (`task` is absent
///   for shell / purchase / credential / delete).
/// - No default button: Return does nothing. Esc is Deny. No key ever allows.
/// - Buttons are not keyboard-focusable, so Tab + Space can't press Allow.
/// - `what` is shown in full (multi-line shell commands included), verbatim,
///   never interpreted as Markdown.
/// - The countdown is display only; the backend owns default-deny.
/// - Allow once / Allow for this task are armed only after the card has been
///   up 600 ms and real pointer movement entered it (Ruling 32); the model
///   enforces this, the view only shows it.
struct GuardCardView: View {
    @ObservedObject var model: LiveOverlayModel
    let card: GuardCard

    static let width: CGFloat = 420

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
            Text("The agent wants to:")
                .font(.system(size: 11))
            ScrollView {
                Text(verbatim: card.what.isEmpty ? "(no details given)" : card.what)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7)
            }
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(Color(red: 1, green: 0xF1 / 255.0, blue: 0xF2 / 255.0)))
            if !card.why.isEmpty {
                Text(verbatim: "Why: “\(card.why)”")
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                ForEach(card.buttons, id: \.self) { id in
                    guardButton(id)
                }
            }
            .padding(.top, 2)
            Text(verbatim: footer)
                .font(.system(size: 10))
                .foregroundStyle(Color(white: 0.45))
        }
        .foregroundStyle(Color(white: 0.07))
        .padding(10)
        .frame(width: Self.width, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(LiveOverlayPalette.red, lineWidth: 2))
        .shadow(color: .black.opacity(0.45), radius: 15, y: 12)
        .environment(\.colorScheme, .light)
    }

    private var footer: String {
        if card.answered { return "Sent — waiting for the agent…" }
        if card.expired { return "Time ran out — the agent will not do this." }
        if !model.allowArmedShown && card.buttons.contains(where: GuardCard.allowButtons.contains) {
            return "Move the pointer onto this card to enable Allow · Esc = Deny · ⌘⌥Esc stops everything"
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
        .focusable(false)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        if id == "deny" {
            // Esc = Deny. Deliberately no `.defaultAction` anywhere on this card.
            button.keyboardShortcut(.cancelAction)
        } else {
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
#endif
