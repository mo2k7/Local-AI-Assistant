//
//  SettingsChrome.swift
//  AIAgentUI
//
//  Redesign (T11): the building blocks every Settings 1a pane is made of, with the
//  exact sizes from reference/Settings.anatomy.md.
//
//  - SettingsGroup: section header (tile 20, 600 13 title, 500 11.5 note, action) over a
//    card (radius 10, card-bg, 0.5 glass stroke, surface shadow).
//  - SettingsFormRow: padding 9 12, min height 44, gap 10; 500 13 label, mono chip,
//    risk badge, 500 11.5 sub; trailing control.
//  - SettingsSwitchStyle (32 × 19), SettingsRowButtonStyle (24 pt), SettingsKeyChip,
//    SettingsRemoveButton (22 pt minus), SettingsNoticeRow (padding 14 12, 500 12 fg-2).
//

import SwiftUI

// MARK: - Tiles

/// The colored icon tiles of the sidebar, section headers and hero. The prototype draws
/// them with fixed hex colors (the same in light and dark): `Theme.Tile`.
enum SettingsTile: Sendable, CaseIterable {
    case gray      // #8E8E93
    case blue      // #007AFF
    case graphite  // #48484A
    case green     // #34C759
    case teal      // #5AC8FA
    case orange    // #FF9500
    case purple    // #AF52DE

    var color: Color {
        switch self {
        case .gray: return Theme.Tile.gray
        case .blue: return Theme.Tile.blue
        case .graphite: return Theme.Tile.graphite
        case .green: return Theme.Tile.green
        case .teal: return Theme.Tile.teal
        case .orange: return Theme.Tile.orange
        case .purple: return Theme.Tile.purple
        }
    }
}

/// A rounded color tile with a white glyph (sidebar 20/5, section 20/5, hero 44/11).
struct SettingsTileView: View {
    let icon: IconKey
    let tile: SettingsTile
    var size: CGFloat = 20
    var cornerRadius: CGFloat = 5
    var iconSize: CGFloat = 12

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tile.color)
            Icon(icon, size: iconSize, weight: .semibold)
                .foregroundStyle(Theme.Tile.glyph)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Tools

/// How each tool looks in Settings (Settings.logic.md static T: name, icon, tile, desc).
enum SettingsToolStyle {
    static func name(_ tool: Tool) -> String {
        switch tool {
        case .files: return "Files"
        case .shell: return "Shell"
        case .computerUse: return "Computer Use"
        case .notes: return "Notes"
        case .web: return "Web"
        case .system: return "System and Keychain"
        }
    }

    static func detail(_ tool: Tool) -> String {
        switch tool {
        case .files: return "Finds, reads, moves, renames and deletes files"
        case .shell: return "Runs terminal commands in zsh"
        case .computerUse: return "Operates other apps with its own cursor"
        case .notes: return "Summaries, guides, flashcards and tables"
        case .web: return "Searches and reads web pages"
        case .system: return "System Settings and saved passwords"
        }
    }

    static func icon(_ tool: Tool) -> IconKey {
        switch tool {
        case .files: return .folder
        case .shell: return .term
        case .computerUse: return .pointer
        case .notes: return .note
        case .web: return .globe
        case .system: return .key
        }
    }

    static func tile(_ tool: Tool) -> SettingsTile {
        switch tool {
        case .files: return .blue
        case .shell: return .graphite
        case .computerUse: return .purple
        case .notes: return .orange
        case .web: return .teal
        case .system: return .gray
        }
    }
}

// MARK: - Fonts

enum SettingsFonts {
    /// Sidebar item, row label: 500 13.
    static let label = Font.system(size: 13, weight: .medium)
    /// Section title: 600 13.
    static let sectionTitle = Font.system(size: 13, weight: .semibold)
    /// Notes, subs, sidebar badge: 500 11.5.
    static let sub = Font.system(size: 11.5, weight: .medium)
    /// Sidebar group title: 600 11.
    static let groupTitle = Font.system(size: 11, weight: .semibold)
    /// Intro paragraph, sidebar search: 500 12.5.
    static let intro = Font.system(size: 12.5, weight: .medium)
    /// Title bar: 700 15.
    static let paneTitle = Font.system(size: 15, weight: .bold)
    /// Hero name: 700 17.
    static let heroName = Font.system(size: 17, weight: .bold)
    /// Mono chip in a row: 500 12 mono.
    static let mono = Font.system(size: 12, weight: .medium, design: .monospaced)
    /// Mono in the rule editor ("Exactly"): 500 11.5 mono.
    static let monoSmall = Font.system(size: 11.5, weight: .medium, design: .monospaced)
    /// Key chip: 600 12 mono.
    static let keyChip = Font.system(size: 12, weight: .semibold, design: .monospaced)
    /// Rule editor grid, empty / notice text: 500 12.
    static let small = Font.system(size: 12, weight: .medium)
}

// MARK: - Line height

extension View {
    /// CSS `line-height` for a Settings text block (anatomy:140,150,162,197). SwiftUI's
    /// natural line is about 1.19 × the size; the rest goes between lines and, halved, above
    /// and below the block (CSS half-leading).
    func settingsLineHeight(_ multiple: CGFloat, size: CGFloat) -> some View {
        let extra = max(0, size * multiple - size * 1.19)
        return lineSpacing(extra).padding(.vertical, extra / 2)
    }
}

// MARK: - Group (section header + card)

struct SettingsGroup<Content: View>: View {
    struct Action {
        let title: String
        var icon: IconKey?
        var isEnabled: Bool = true
        let perform: @MainActor () -> Void
    }

    var title: String
    var note: String?
    var icon: IconKey?
    var tile: SettingsTile?
    var action: Action?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                if let icon, let tile {
                    SettingsTileView(icon: icon, tile: tile)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .id(SettingsAnchor.section(title))
                        .font(SettingsFonts.sectionTitle)
                        .foregroundStyle(Theme.fg1)
                        .accessibilityAddTraits(.isHeader)
                    if let note, !note.isEmpty {
                        Text(note)
                            .font(SettingsFonts.sub)
                            .foregroundStyle(Theme.fg2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let action {
                    Button(action: action.perform) {
                        HStack(spacing: 5) {
                            if let icon = action.icon { Icon(icon, size: 11) }
                            Text(action.title)
                        }
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                    .disabled(!action.isEnabled)
                }
            }
            .padding(.horizontal, 4)

            SettingsCard(content: content)
        }
    }
}

/// The grouped row container: radius 10, card-bg, 0.5 glass stroke, surface shadow.
struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.cardBackground))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.surface)
    }
}

/// `border-top: 0.5px solid var(--glass-stroke)` between rows.
struct SettingsRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.glassStroke)
            .frame(height: Theme.Size.hairline)
            .accessibilityHidden(true)
    }
}

// MARK: - Form row

/// The risk badge on a permission row: HIGH RISK (shield) at Never, TOUCH ID (fingerprint)
/// otherwise. Risk is never color alone: color + caps label + icon (shared rule 2).
struct SettingsRiskBadge: Equatable, Sendable {
    let text: String
    let icon: IconKey

    static let highRisk = SettingsRiskBadge(text: "HIGH RISK", icon: .shield)
    static let touchID = SettingsRiskBadge(text: "TOUCH ID", icon: .fp)
}

private struct SettingsStackedControlsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var settingsStackedControls: Bool {
        get { self[SettingsStackedControlsKey.self] }
        set { self[SettingsStackedControlsKey.self] = newValue }
    }
}

struct SettingsFormRow<Trailing: View>: View {
    @Environment(\.settingsStackedControls) private var stackControls
    var icon: IconKey?
    var iconColor: Color = Theme.fg2
    var label: String
    var mono: String?
    var badge: SettingsRiskBadge?
    var sub: String?
    var subColor: Color = Theme.fg2
    @ViewBuilder var trailing: () -> Trailing

    init(
        icon: IconKey? = nil,
        iconColor: Color = Theme.fg2,
        label: String,
        mono: String? = nil,
        badge: SettingsRiskBadge? = nil,
        sub: String? = nil,
        subColor: Color = Theme.fg2,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.label = label
        self.mono = mono
        self.badge = badge
        self.sub = sub
        self.subColor = subColor
        self.trailing = trailing
    }

    var body: some View {
        let layout = stackControls
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            descriptionView
            if Trailing.self != EmptyView.self {
                HStack(spacing: 10) { trailing() }
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .frame(minHeight: Theme.Size.formRow)
        .accessibilityElement(children: .contain)
    }

    private var descriptionView: some View {
        HStack(spacing: 10) {
            if let icon {
                Icon(icon, size: 14)
                    .foregroundStyle(iconColor)
                    .frame(width: 14)   // icon 14, gap 10 (logic:173; anatomy:140-144)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    if !label.isEmpty {
                        Text(label)
                            .font(SettingsFonts.label)
                            .settingsLineHeight(1.25, size: 13)
                            .foregroundStyle(Theme.fg1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let mono {
                        SettingsMonoChip(text: mono)
                    }
                    if let badge {
                        CapsuleBadge(badge.text, color: Theme.danger, icon: badge.icon, size: .small)
                    }
                }
                if let sub, !sub.isEmpty {
                    Text(sub)
                        .font(SettingsFonts.sub)
                        .settingsLineHeight(1.35, size: 11.5)
                        .foregroundStyle(subColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// One full label for VoiceOver: label, place, risk and detail.
    var accessibilityText: String {
        [label, mono, badge.map { $0.text.capitalized }, sub]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

extension SettingsFormRow where Trailing == EmptyView {
    init(
        icon: IconKey? = nil,
        iconColor: Color = Theme.fg2,
        label: String,
        mono: String? = nil,
        badge: SettingsRiskBadge? = nil,
        sub: String? = nil,
        subColor: Color = Theme.fg2
    ) {
        self.init(icon: icon, iconColor: iconColor, label: label, mono: mono, badge: badge,
                  sub: sub, subColor: subColor) { EmptyView() }
    }
}

/// Mono path / command chip: 500 12 mono, padding 1 6, radius 5, `fg-1` 6%.
struct SettingsMonoChip: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(SettingsFonts.mono)
            .foregroundStyle(Theme.fg1)
            .lineLimit(2)
            .truncationMode(.middle)
            .padding(.vertical, 1)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.neutralFillSmall))
            .textSelection(.enabled)
    }
}

/// Key hint chip: 600 12 mono, padding 5 8, radius 6, 0.5 glass stroke, `input-bg`.
struct SettingsKeyChip: View {
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(verbatim: text)
            .font(SettingsFonts.keyChip)
            .foregroundStyle(Theme.fg1)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(shape.fill(Theme.inputBackground))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .fixedSize()
    }
}

/// Empty and unavailable text inside a card: padding 14 12, 500 12/1.45 `fg-2`.
struct SettingsNoticeRow: View {
    let text: String
    var icon: IconKey?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let icon {
                Icon(icon, size: 12)
                    .foregroundStyle(Theme.fg2)
            }
            Text(text)
                .font(SettingsFonts.small)
                .foregroundStyle(Theme.fg2)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Controls

/// Row button: height 24, padding 0 9, radius 6, 0.5 glass stroke, `fg-1` 6%, 600 11.5, gap 5.
struct SettingsRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.smallButton, style: .continuous)
        configuration.label
            .font(Theme.Fonts.buttonSmall)
            .foregroundStyle(Theme.fg1)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: Theme.Size.smallButton)
            .background(shape.fill(configuration.isPressed ? Theme.neutralFillHover : Theme.neutralFillSmall))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
            .fixedSize()
    }
}

/// The prototype's switch: 32 × 19, radius 10, on = accent, off = `fg-1` 18%; white 15 pt
/// knob at x 15 / 2 with `0 1 2 rgba(0,0,0,.25)`. Background and knob move in 150 ms.
struct SettingsSwitchStyle: ToggleStyle {
    @ReducedMotion private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        Button {
            withAnimation(Motion.resolved(Motion.segment, reduceMotion: reduceMotion)) {
                configuration.isOn.toggle()
            }
        } label: {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? Theme.accent : Theme.fg1.opacity(0.18))
                Circle()
                    .fill(Theme.Tile.glyph)
                    .frame(width: 15, height: 15)
                    .themeShadow(Theme.knobShadow)
                    .offset(x: isOn ? 15 : 2, y: 2)
            }
            .frame(width: 32, height: 19)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// Remove control (`hasX`): 22 pt circle, minus.circle 15, `fg-2`.
struct SettingsRemoveButton: View {
    let accessibilityLabel: String
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Icon(.minus, size: 15, weight: .medium)
                .foregroundStyle(Theme.fg2)
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Remove")
        .accessibilityLabel(accessibilityLabel)
    }
}

/// A trailing caption for a setting the app can't change yet (honest unavailable state).
struct SettingsUnavailableCaption: View {
    var text: String = "Not available yet"

    var body: some View {
        Text(text)
            .font(SettingsFonts.sub)
            .foregroundStyle(Theme.fg2)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A menu picker sized for a form row (labels hidden; the row carries the label).
struct SettingsMenuPicker<Value: Hashable, Options: RandomAccessCollection>: View where Options.Element: Identifiable {
    let title: String
    @Binding var selection: Value
    let options: Options
    let tag: (Options.Element) -> Value
    let label: (Options.Element) -> String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options) { option in
                Text(label(option)).tag(tag(option))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(title)
    }
}

// MARK: - Pane scaffolding

/// Intro paragraph: 500 12.5/1.5 `fg-2`.
struct SettingsIntro: View {
    let text: String

    var body: some View {
        Text(text)
            .font(SettingsFonts.intro)
            .foregroundStyle(Theme.fg2)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
