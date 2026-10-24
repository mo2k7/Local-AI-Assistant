//
//  EqualButtonRow.swift
//  AIAgentUI
//
//  Redesign (T00), shared rule 1: Allow and Deny weigh the same. n neutral
//  buttons, equal width and identical style. There is NO default button:
//  Return does nothing, and the only key binding is Esc → the deny item.
//
//  Keyboard activation: buttons are not focusable unless the caller opts in
//  with `allowsKeyboardActivation` (default false for decision rows), so
//  Tab + Space can never press an Allow the caller wants clicked.
//
//  Each button carries its item id as its accessibility identifier
//  (`approval.deny`, `approval.allowOnce`, …). The row is an accessibility
//  container, so an identifier the caller puts on the row names the row and
//  doesn't replace the buttons' own.
//

import SwiftUI

struct EqualButtonRow: View {
    struct Item: Identifiable {
        enum Role: Equatable, Sendable {
            /// Deny / Cancel. Esc runs it (when `escapeTriggersDeny`).
            case deny
            /// Any other answer, incl. Allow. Never bound to a key.
            case neutral
        }

        let id: String
        let title: String
        var icon: IconKey?
        var role: Role
        var isEnabled: Bool
        var help: String?
        let action: @MainActor () -> Void

        init(
            id: String,
            title: String,
            icon: IconKey? = nil,
            role: Role = .neutral,
            isEnabled: Bool = true,
            help: String? = nil,
            action: @escaping @MainActor () -> Void
        ) {
            self.id = id
            self.title = title
            self.icon = icon
            self.role = role
            self.isEnabled = isEnabled
            self.help = help
            self.action = action
        }
    }

    /// The only key binding a row can ever have. There is deliberately no
    /// `.defaultAction` case: Return never presses anything.
    enum KeyBinding: Equatable, Sendable {
        case cancelAction
    }

    let items: [Item]
    var height: CGFloat
    var cornerRadius: CGFloat
    var font: Font
    var spacing: CGFloat
    var allowsKeyboardActivation: Bool
    var escapeTriggersDeny: Bool

    init(
        _ items: [Item],
        height: CGFloat = Theme.Size.button,
        cornerRadius: CGFloat = Theme.Radius.button,
        font: Font = Theme.Fonts.button,
        spacing: CGFloat = 6,
        allowsKeyboardActivation: Bool = false,
        escapeTriggersDeny: Bool = true
    ) {
        self.items = items
        self.height = height
        self.cornerRadius = cornerRadius
        self.font = font
        self.spacing = spacing
        self.allowsKeyboardActivation = allowsKeyboardActivation
        self.escapeTriggersDeny = escapeTriggersDeny
    }

    // MARK: Key rules (pure, tested)

    /// Esc = Deny; nothing else is bound. Only the first deny item gets Esc.
    static func keyBinding(for item: Item, in items: [Item], escapeTriggersDeny: Bool) -> KeyBinding? {
        guard escapeTriggersDeny, item.role == .deny,
              items.first(where: { $0.role == .deny })?.id == item.id else { return nil }
        return .cancelAction
    }

    /// Whether a button can take keyboard focus (and so be pressed with Space).
    static func isFocusable(_ item: Item, allowsKeyboardActivation: Bool) -> Bool {
        allowsKeyboardActivation
    }

    /// The button's accessibility identifier: its item id.
    static func accessibilityIdentifier(for item: Item) -> String {
        item.id
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(items) { item in
                button(for: item)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func button(for item: Item) -> some View {
        let base = Button(action: item.action) {
            HStack(spacing: 5) {
                if let icon = item.icon {
                    Icon(icon, size: 12)
                }
                Text(item.title)
                    .lineLimit(1)
            }
            .font(font)
            .frame(maxWidth: .infinity)
            .frame(height: height)
        }
        .buttonStyle(EqualRowButtonStyle(
            cornerRadius: cornerRadius,
            showsFocusRing: Self.isFocusable(item, allowsKeyboardActivation: allowsKeyboardActivation)
        ))
        .focusable(Self.isFocusable(item, allowsKeyboardActivation: allowsKeyboardActivation))
        .disabled(!item.isEnabled)
        .help(item.help ?? "")
        .accessibilityIdentifier(Self.accessibilityIdentifier(for: item))

        switch Self.keyBinding(for: item, in: items, escapeTriggersDeny: escapeTriggersDeny) {
        case .cancelAction:
            base.keyboardShortcut(.cancelAction)
        case nil:
            base
        }
    }
}

/// Neutral equal-weight style: fill `fg-1` 7% (12% hover), 0.5 hairline,
/// press scale 0.98. Identical for every answer.
struct EqualRowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = Theme.Radius.button
    var showsFocusRing = false

    func makeBody(configuration: Configuration) -> some View {
        EqualRowButtonBody(configuration: configuration, cornerRadius: cornerRadius, showsFocusRing: showsFocusRing)
    }
}

private struct EqualRowButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let cornerRadius: CGFloat
    let showsFocusRing: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .foregroundStyle(Theme.fg1)
            .background(shape.fill(hovering && isEnabled ? Theme.neutralFillHover : Theme.neutralFill))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .overlay {
                if showsFocusRing && isFocused {
                    shape.stroke(Theme.focusRing, lineWidth: 2).padding(-1.5)
                }
            }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(Motion.hover, value: hovering)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

#if DEBUG
private struct EqualButtonRowPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            EqualButtonRow([
                .init(id: "deny", title: "Deny", icon: .x, role: .deny, help: "Deny · Esc") {},
                .init(id: "once", title: "Allow Once", icon: .check) {},
                .init(id: "always", title: "Always Allow") {},
            ], height: 32, cornerRadius: 8, font: Theme.Fonts.buttonLarge)
            EqualButtonRow([
                .init(id: "deny", title: "Deny", role: .deny) {},
                .init(id: "once", title: "Allow Once", icon: .finger, help: "Needs Touch ID") {},
            ])
            EqualButtonRow([
                .init(id: "back", title: "Back", role: .deny) {},
                .init(id: "continue", title: "Continue", isEnabled: false) {},
            ], height: Theme.Size.sheetButton, font: Theme.Fonts.buttonLarge, spacing: 8)
        }
        .padding(Theme.Spacing.l)
        .frame(width: 360)
        .glassShell(radius: Theme.Radius.card, depth: .surface)
        .padding(Theme.Spacing.xl)
        .redesignPreviewCanvas()
    }
}

#Preview("EqualButtonRow · Light") { EqualButtonRowPreview().preferredColorScheme(.light) }
#Preview("EqualButtonRow · Dark") { EqualButtonRowPreview().preferredColorScheme(.dark) }
#Preview("EqualButtonRow · Reduce Motion") { EqualButtonRowPreview().forceReducedMotion() }
#endif
