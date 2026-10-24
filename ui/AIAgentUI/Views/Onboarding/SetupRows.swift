//
//  SetupRows.swift
//  AIAgentUI
//
//  Redesign (T12): the setup rows (reference/SetupRows.anatomy.md). Key, folder, Mac
//  permission, info, risk and hotkey rows, plus a notice row for honest unavailable states.
//  Sizes, radii and fonts are the anatomy's; colours go through `Theme`, icons through `Icon`.
//

#if os(macOS)
import SwiftUI

// MARK: - Metrics

enum SetupRowMetrics {
    static let rowSpacing: CGFloat = 8
    static let rowRadius: CGFloat = 9

    enum Fonts {
        static let rowTitle = Font.system(size: 12.5, weight: .semibold)        // 600 12.5
        static let rowSub = Font.system(size: 11.5, weight: .medium)            // 500 11.5
        static let infoText = Font.system(size: 12, weight: .medium)            // 500 12
        static let folderPath = Font.system(size: 12.5, weight: .medium).monospaced()
        static let folderSub = Font.system(size: 11, weight: .medium)
        static let keyField = Font.system(size: 12, weight: .medium).monospaced()
        static let riskLabel = Font.system(size: 10, weight: .bold)             // 700 10, .5 tracking
        static let segment = Font.system(size: 11, weight: .semibold)
        static let chip = Font.system(size: 11, weight: .semibold)
        static let capModifier = Font.system(size: 17, weight: .semibold)
        static let capKey = Font.system(size: 13, weight: .semibold)
    }
}

// MARK: - Buttons

/// The setup rows' neutral buttons: `fg-1` 7% fill (12% hover), 0.5 hairline, press 0.98.
struct SetupButtonStyle: ButtonStyle {
    var height: CGFloat
    var radius: CGFloat
    var horizontalPadding: CGFloat
    var font: Font
    /// Change Shortcut… is transparent until hovered.
    var transparent = false

    func makeBody(configuration: Configuration) -> some View {
        SetupButtonBody(configuration: configuration, style: self)
    }
}

private struct SetupButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: SetupButtonStyle
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
        let fill = hovering && isEnabled ? Theme.neutralFillHover : (style.transparent ? Theme.clear : Theme.neutralFill)
        configuration.label
            .font(style.font)
            .lineLimit(1)
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, style.horizontalPadding)
            .frame(height: style.height)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale : 1)
            .animation(Motion.hover, value: hovering)
            .onHover { hovering = $0 }
    }
}

// MARK: - Spinner

/// 12 pt ring: 2 pt `primary-blue` 25% with a `primary-blue` arc, 0.8 s per turn. Still under
/// Reduce Motion.
struct SetupSpinner: View {
    @ReducedMotion private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let turn = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: Motion.spinnerPeriod) / Motion.spinnerPeriod
            ZStack {
                Circle().inset(by: 1).stroke(Theme.accent.tint(25), lineWidth: 2)
                Circle().inset(by: 1).trim(from: 0, to: 0.25)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
                    .rotationEffect(.degrees(turn * 360 - 135))
            }
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}

// MARK: - Key row

struct SetupKeyRow: View {
    let text: String
    let state: OnboardingKeyState
    let statusText: String?
    let canCheck: Bool
    let onChange: @MainActor (String) -> Void
    let onPaste: () -> Void
    let onCheck: () -> Void

    private var border: Color {
        switch state {
        case .connected: return Theme.success
        case _ where state.isFailure: return Theme.danger
        default: return Theme.glassStroke
        }
    }

    private var statusColor: Color {
        switch state {
        case .connected: return Theme.ink(\.success)
        case _ where state.isFailure: return Theme.ink(\.danger)
        default: return Theme.fg2
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Icon(.key, size: 13)
                        .foregroundStyle(Theme.fg2)
                    // Secure: the key is never drawn in clear (screen sharing, recordings).
                    SecureField(
                        "",
                        text: Binding(get: { text }, set: onChange),
                        prompt: Text(OnboardingCopy.keyPlaceholder).foregroundStyle(Theme.fg3)
                    )
                    .textFieldStyle(.plain)
                    .font(SetupRowMetrics.Fonts.keyField)
                    .foregroundStyle(Theme.fg1)
                    .disabled(state == .checking)
                    .accessibilityLabel("Gemini API key")
                    .accessibilityIdentifier("onboarding.key.field")
                }
                .padding(.horizontal, 10)
                .frame(height: Theme.Size.keyField)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.inputBackground))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(border, lineWidth: Theme.Size.hairline))

                Button("Paste", action: onPaste)
                    .buttonStyle(SetupButtonStyle(height: 32, radius: 8, horizontalPadding: 11, font: Theme.Fonts.button))
                    .disabled(state == .checking)
                    .accessibilityIdentifier("onboarding.key.paste")
                Button("Check Key", action: onCheck)
                    .buttonStyle(SetupButtonStyle(height: 32, radius: 8, horizontalPadding: 11, font: Theme.Fonts.button))
                    .opacity(text.isEmpty ? 0.45 : 1)
                    .disabled(!canCheck)
                    .accessibilityIdentifier("onboarding.key.check")
            }

            if let statusText {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    statusIcon
                    Text(statusText)
                        .lineSpacing(1.8)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(SetupRowMetrics.Fonts.rowSub)
                .foregroundStyle(statusColor)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.key.status")
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch state {
        case .checking: SetupSpinner().alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
        case .connected: Icon(.ok, size: 12)
        case _ where state.isFailure: Icon(.warn, size: 12)
        case .unreachable: Icon(.warn, size: 12)
        default: EmptyView()
        }
    }
}

// MARK: - Folder row (display only until BACKEND.md R10)

struct SetupFolderRow: View {
    let folder: FolderAccess

    private var sub: String {
        folder.mode == .readWrite
            ? "Can read, move, rename and copy. Trash always asks."
            : "Can read and search, never change"
    }

    var body: some View {
        // flex-wrap: the mode control drops to its own line when the path column would go
        // under its 170 pt minimum.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                folderLabel
                modeControl
            }
            VStack(alignment: .trailing, spacing: 8) {
                folderLabel
                modeControl
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowBackground)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(folder.path), \(folder.mode == .readWrite ? "Read and Change" : "Read Only"). \(sub)")
    }

    private var folderLabel: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Theme.accent)
                .frame(width: 16, height: 16)
                .overlay(Icon(.check, size: 10, weight: .semibold).foregroundStyle(Theme.onFill))
            Icon(.folder, size: 14)
                .foregroundStyle(Theme.accent)
                .frame(width: 14)   // the 14 pt svg box; the SF folder glyph is ~16 wide
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.path)
                    .font(SetupRowMetrics.Fonts.folderPath)
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                Text(sub)
                    .font(SetupRowMetrics.Fonts.folderSub)
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // CSS `flex: 1 1 170px` (SetupRows.anatomy:33,41,49): measured at its basis, not its
            // one-line width, so `ViewThatFits` keeps the mode control on the path line like the
            // prototype (≈ 408 of 416.5 pt). The basis is 160 here, not 170: CoreText sets the
            // segment labels ≈ 10 pt wider than Chrome, so 170 would wrap every row by ≈ 1.5 pt
            // at the 720 pt window where the design keeps one line.
            .frame(minWidth: 160, idealWidth: 160, maxWidth: .infinity, alignment: .leading)
        }
    }

    private var modeControl: some View {
        HStack(spacing: 2) {
            segment("Read Only", selected: folder.mode == .readOnly)
            segment("Read and Change", selected: folder.mode == .readWrite)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.segmentTrack))
        .fixedSize()
    }

    private func segment(_ label: String, selected: Bool) -> some View {
        Text(label)
            .font(SetupRowMetrics.Fonts.segment)
            .foregroundStyle(selected ? Theme.fg1 : Theme.fg2)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Theme.inputBackground)
                        .themeShadow(ThemeShadow(y: 1, blur: 2, color: ThemeRGBA(0, 0, 0, 0.14)))
                }
            }
    }
}

// MARK: - Mac permission row

struct SetupPermissionRow: View {
    let permission: MacPermission
    let state: MacPermissionState
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(permission.tile)
                .frame(width: 28, height: 28)
                .overlay(Icon(permission.icon, size: 14, weight: .semibold).foregroundStyle(Theme.onFill))
            VStack(alignment: .leading, spacing: 3) {
                Text(permission.name)
                    .font(SetupRowMetrics.Fonts.rowTitle)
                    .foregroundStyle(Theme.fg1)
                Text(permission.why)
                    .font(SetupRowMetrics.Fonts.rowSub)
                    .foregroundStyle(Theme.fg2)
                    .lineSpacing(1.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 10)
        .background(rowBackground)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(permission.name), \(statusLabel). \(permission.why)")
        .accessibilityIdentifier("onboarding.permission.\(permission.rawValue)")
    }

    private var statusLabel: String {
        switch state {
        case .notGranted: return "not granted"
        case .waiting: return OnboardingCopy.waiting
        case .granted: return OnboardingCopy.granted
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch state {
        case .notGranted:
            Button(action: onOpen) {
                HStack(spacing: 6) {
                    Icon(.ext, size: 11)
                    Text(OnboardingCopy.openSystemSettings)
                }
            }
            .buttonStyle(SetupButtonStyle(height: 26, radius: 7, horizontalPadding: 10, font: Theme.Fonts.buttonSmall))
            .fixedSize()
            .transition(.opacity)
        case .waiting:
            chip(OnboardingCopy.waiting, fill: Theme.accent.tint(10), ink: Theme.ink(\.primaryBlue)) {
                SetupSpinner()
            }
        case .granted:
            chip(OnboardingCopy.granted, fill: Theme.success.tint(14), ink: Theme.ink(\.success)) {
                Icon(.check, size: 11, weight: .semibold)
            }
        }
    }

    private func chip<I: View>(_ text: String, fill: Color, ink: Color, @ViewBuilder icon: () -> I) -> some View {
        HStack(spacing: 5) {
            icon()
            Text(text)
        }
        .font(SetupRowMetrics.Fonts.chip)
        .foregroundStyle(ink)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(fill))
        .fixedSize()
    }
}

// MARK: - Info row

struct SetupInfoRow: View {
    let icon: IconKey
    let tone: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(tone.tint(14))
                .frame(width: 28, height: 28)
                .overlay(Icon(icon, size: 14).foregroundStyle(tone))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(SetupRowMetrics.Fonts.rowTitle)
                    .foregroundStyle(Theme.fg1)
                Text(text)
                    .font(SetupRowMetrics.Fonts.infoText)
                    .foregroundStyle(Theme.fg2)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Risk row

/// Risk is colour + CAPS label + icon together (shared rule 2).
struct SetupRiskRow: View {
    let risk: Risk
    var isSelected = false

    static func text(for risk: Risk) -> String {
        switch risk {
        case .low: return OnboardingCopy.riskLowText
        case .medium: return OnboardingCopy.riskMediumText
        case .high: return OnboardingCopy.riskHighText
        }
    }

    static func label(for risk: Risk) -> String {
        switch risk {
        case .low: return "LOW"
        case .medium: return "MEDIUM"
        case .high: return "HIGH"
        }
    }

    static func icon(for risk: Risk) -> IconKey {
        switch risk {
        case .low: return .shield
        case .medium: return .warn
        case .high: return .fp
        }
    }

    private var tone: Color {
        switch risk {
        case .low: return Theme.accent
        case .medium: return Theme.warning
        case .high: return Theme.danger
        }
    }

    private var ink: Color {
        switch risk {
        case .low: return Theme.ink(\.primaryBlue)
        case .medium: return Theme.ink(\.warning)
        case .high: return Theme.ink(\.danger)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SetupRowMetrics.rowRadius, style: .continuous)
        HStack(spacing: 10) {
            Icon(Self.icon(for: risk), size: 14)
                .foregroundStyle(tone)
                .frame(width: 14)   // icon 14, gap 10, label 58: text at the same x on every row
            Text(Self.label(for: risk))
                .font(SetupRowMetrics.Fonts.riskLabel)
                .tracking(0.5)
                .foregroundStyle(ink)
                .frame(width: 58, alignment: .leading)
            Text(Self.text(for: risk))
                .font(SetupRowMetrics.Fonts.infoText)
                .foregroundStyle(Theme.fg1)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(shape.fill(tone.tint(8)))
        // Selected (the demo card below shows this risk): the stroke goes from 22% to full tone.
        .overlay(shape.strokeBorder(isSelected ? tone : tone.tint(22), lineWidth: isSelected ? 1 : Theme.Size.hairline))
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Self.label(for: risk).capitalized) risk. \(Self.text(for: risk))")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - Hotkey row

struct SetupHotkeyRow: View {
    let shortcut: OnboardingShortcut
    let tried: Bool
    let onChange: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(Array(shortcut.caps.enumerated()), id: \.offset) { _, cap in
                    keycap(cap)
                }
            }
            HStack(spacing: 6) {
                if tried { Icon(.ok, size: 13) }
                Text(tried ? OnboardingCopy.shortcutWorks : OnboardingCopy.shortcutPrompt(shortcut.label))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tried ? Theme.ink(\.success) : Theme.fg2)
            .accessibilityIdentifier("onboarding.shortcut.status")
            Button(OnboardingCopy.changeShortcut, action: onChange)
                .buttonStyle(SetupButtonStyle(height: 24, radius: 6, horizontalPadding: 9,
                                              font: Theme.Fonts.buttonSmall, transparent: true))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(tried ? Theme.success : Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Shortcut \(shortcut.label). \(tried ? OnboardingCopy.shortcutWorks : OnboardingCopy.shortcutPrompt(shortcut.label))")
    }

    /// Modifier caps are 44 pt wide at 17 pt; a letter cap matches them (the design's 100 pt
    /// 13 pt cap is the Space bar).
    private func keycap(_ cap: String) -> some View {
        let isWord = cap.count > 1
        return Text(cap)
            .font(isWord ? SetupRowMetrics.Fonts.capKey : SetupRowMetrics.Fonts.capModifier)
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, 10)
            .frame(minWidth: isWord ? 100 : 44, minHeight: 40, maxHeight: 40)
            .background {
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                ZStack {
                    // box-shadow: 0 2px 0 var(--glass-stroke)
                    shape.fill(Theme.glassStroke).offset(y: 2)
                    shape.fill(Theme.inputBackground)
                    shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline)
                }
            }
    }
}

// MARK: - Notice row

/// An honest unavailable or empty state in the row style.
struct SetupNoticeRow: View {
    let text: String
    var icon: IconKey = .info

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(icon, size: 14)
                .foregroundStyle(Theme.fg2)
                .padding(.top, 1)
            Text(text)
                .font(SetupRowMetrics.Fonts.infoText)
                .foregroundStyle(Theme.fg2)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 10)
        .background(rowBackground)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Shared

/// `card-bg` with the 0.5 hairline, radius 9.
@MainActor
private var rowBackground: some View {
    let shape = RoundedRectangle(cornerRadius: SetupRowMetrics.rowRadius, style: .continuous)
    return shape.fill(Theme.cardBackground)
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
}
#endif
