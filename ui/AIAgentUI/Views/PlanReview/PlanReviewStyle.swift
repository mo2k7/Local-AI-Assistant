//
//  PlanReviewStyle.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): sizes, fonts and colours from
//  reference/PlanReview.anatomy.md (1 CSS px = 1 pt), and the small shared pieces
//  (checkbox, pill, hairline, scroll container).
//

import SwiftUI

enum PlanReviewMetrics {
    static let windowWidth: CGFloat = 1100
    static let windowHeight: CGFloat = 720
    static let minWidth: CGFloat = 960
    static let minHeight: CGFloat = 560
    static let headerHeight: CGFloat = 52
    static let filterBarHeight: CGFloat = 40
    static let columnHeaderHeight: CGFloat = 30
    static let sidebarWidth: CGFloat = 232
    static let inspectorWidth: CGFloat = 300
    static let footerButtonWidth: CGFloat = 200
    static let footerButtonHeight: CGFloat = 34
    static let footerButtonRadius: CGFloat = 9
    static let footerButtonGap: CGFloat = 8
    static let sheetWidth: CGFloat = 400
    static let windowControlsWidth: CGFloat = 52
    static let treeIndent: CGFloat = 16
    /// Sheet lift `0 30px 60px rgba(0,0,0,.18)` (anatomy:526), under `depth-floating-shadow`.
    static let sheetLiftShadow = ThemeShadow(y: 30, blur: 60, color: ThemeRGBA(0, 0, 0, 0.18))
    /// The on segment of the List / Tree toggle: `0 1px 2px rgba(0,0,0,.1)` (logic `views`).
    static let segmentShadow = ThemeShadow(y: 1, blur: 2, color: ThemeRGBA(0, 0, 0, 0.1))
    /// The traffic lights' inset ring `rgba(0,0,0,.15)` (anatomy:17-21, renders only).
    static let windowControlRing = ThemeRGBA(0, 0, 0, 0.15).color
    /// The sheet scrim's `backdrop-filter: blur(3px)` (anatomy:524).
    static let sheetScrimBlur: CGFloat = 3

    enum Fonts {
        static let title = Font.system(size: 14, weight: .semibold)
        static let subtitle = Font.system(size: 11.5, weight: .medium)
        static let step = Font.system(size: 11.5, weight: .semibold)
        static let segment = Font.system(size: 12, weight: .semibold)
        static let field = Font.system(size: 12.5, weight: .regular)
        static let chip = Font.system(size: 12, weight: .semibold)
        static let chipCount = Font.system(size: 11, weight: .medium, design: .monospaced)
        static let hint = Font.system(size: 11.5, weight: .regular)
        static let banner = Font.system(size: 12.5, weight: .medium)
        static let caps = Font.system(size: 10, weight: .semibold)
        static let capsNote = Font.system(size: 11, weight: .medium)
        static let sideLabel = Font.system(size: 12.5, weight: .medium)
        static let sideSub = Font.system(size: 11, weight: .regular)
        static let count = Font.system(size: 11, weight: .medium, design: .monospaced)
        static let foot = Font.system(size: 11.5, weight: .regular)
        static let rowName = Font.system(size: 13, weight: .medium)
        static let rowLine2 = Font.system(size: 11.5, weight: .regular)
        static let destButton = Font.system(size: 11, weight: .medium)
        static let size = Font.system(size: 11, weight: .regular, design: .monospaced)
        static let treeFile = Font.system(size: 12.5, weight: .regular)
        static let treeFolder = Font.system(size: 12.5, weight: .semibold)
        static let treeSub = Font.system(size: 11, weight: .regular, design: .monospaced)
        static let badge = Font.system(size: 10.5, weight: .semibold)
        static let pill = Font.system(size: 11, weight: .semibold)
        static let include = Font.system(size: 12, weight: .medium)
        static let thumb = Font.system(size: 10.5, weight: .medium, design: .monospaced)
        static let inspField = Font.system(size: 13, weight: .regular)
        static let was = Font.system(size: 11.5, weight: .regular)
        static let wasMono = Font.system(size: 11, weight: .regular, design: .monospaced)
        static let path = Font.system(size: 11.5, weight: .regular, design: .monospaced)
        static let pathLabel = Font.system(size: 11.5, weight: .regular)
        static let why = Font.system(size: 12.5, weight: .regular)
        static let fact = Font.system(size: 12, weight: .regular)
        static let empty = Font.system(size: 12.5, weight: .regular)
        static let emptyList = Font.system(size: 13, weight: .regular)
        static let riskText = Font.system(size: 12, weight: .regular)
        static let selSummary = Font.system(size: 12, weight: .medium)
        static let revise = Font.system(size: 13, weight: .regular)
        static let footerButton = Font.system(size: 13, weight: .semibold)
        static let sheetTitle = Font.system(size: 15, weight: .semibold)
        static let sheetText = Font.system(size: 12.5, weight: .regular)
        static let sheetNow = Font.system(size: 12, weight: .regular)
        static let sheetCount = Font.system(size: 12, weight: .medium, design: .monospaced)
        static let sheetButton = Font.system(size: 12.5, weight: .semibold)
    }
}

enum PlanReviewColors {
    /// `--info` (#5856D6 / #5E5CE6), F1's `Theme.info`.
    static let info = Theme.info
    static let dangerInk = Theme.ink(\.danger)
    static let accentInk = Theme.ink(\.primaryBlue)
    static let warningInk = Theme.ink(\.warning, share: 0.62)

    static func tone(_ category: PlanReviewCategory) -> Color {
        switch category {
        case .move: return Theme.fg2
        case .rename: return Theme.accent
        case .copy: return info
        case .trash: return Theme.danger
        }
    }

    static func icon(_ category: PlanReviewCategory) -> IconKey {
        switch category {
        case .move: return .arrowRight
        case .rename: return .pencil
        case .copy: return .copy
        case .trash: return .trash
        }
    }
}

// MARK: - Static layout (renders and snapshot tests)

private struct PlanReviewStaticLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Draws scroll areas and text fields as plain views, so `ImageRenderer` (which can't draw
    /// AppKit-backed views) can render the window. Off in the app.
    var planReviewStaticLayout: Bool {
        get { self[PlanReviewStaticLayoutKey.self] }
        set { self[PlanReviewStaticLayoutKey.self] = newValue }
    }
}

/// A vertical scroll area (a clipped stack under `planReviewStaticLayout`).
struct PlanReviewScroll<Content: View>: View {
    @Environment(\.planReviewStaticLayout) private var staticLayout
    @ViewBuilder var content: () -> Content

    var body: some View {
        if staticLayout {
            VStack(spacing: 0, content: content)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView(.vertical, content: content)
        }
    }
}

// MARK: - Pieces

/// A 0.5 pt `glass-stroke` rule.
struct PlanReviewHairline: View {
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(Theme.glassStroke)
            .frame(width: vertical ? Theme.Size.hairline : nil, height: vertical ? nil : Theme.Size.hairline)
    }
}

/// The 14 pt checkbox. Include/exclude has no IPC yet (BACKEND.md R4), so every checkbox is
/// drawn checked and disabled, with the reason as help.
/// STUB(T04): per-file and per-folder include/exclude — BACKEND.md R4 (`files.plan_update`).
struct PlanReviewCheckbox: View {
    enum State: Equatable { case on, off, mixed }

    var state: State = .on
    var help: String = PlanReviewCopy.includeUnavailable

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            shape.fill(state == .off ? Theme.inputBackground : Theme.accent)
            shape.strokeBorder(state == .off ? Theme.fg1.opacity(0.3) : Theme.accent, lineWidth: 1)
            if state != .off {
                Icon(state == .on ? .check : .minus, size: 10, weight: .semibold)
                    .foregroundStyle(Theme.onFill)
            }
        }
        .frame(width: 14, height: 14)
        .opacity(0.55)
        .help(help)
        .accessibilityElement()
        .accessibilityLabel(PlanReviewCopy.include)
        .accessibilityValue(state == .off ? "Off" : "On")
        .accessibilityHint(help)
        .accessibilityAddTraits(.isButton)
        .accessibilityRemoveTraits(.isSelected)
    }
}

/// A capsule label (op pill, risk pill, step pill).
struct PlanReviewPill: View {
    var icon: IconKey?
    var iconSize: CGFloat = 11
    var text: String
    var background: Color
    var foreground: Color
    var font: Font = PlanReviewMetrics.Fonts.pill
    var horizontalPadding: CGFloat = 8

    var body: some View {
        HStack(spacing: 5) {
            if let icon { Icon(icon, size: iconSize, weight: .semibold) }
            Text(text).lineLimit(1)
        }
        .font(font)
        .foregroundStyle(foreground)
        .padding(.horizontal, horizontalPadding)
        .frame(height: 22)
        .background(Capsule().fill(background))
        .fixedSize()
    }
}

/// A small tag (`600 10.5px/1`, radius 999, padding 3 × 6): 16.5 pt tall.
struct PlanReviewTag: View {
    var text: String
    var background: Color
    var foreground: Color

    var body: some View {
        Text(text)
            .font(PlanReviewMetrics.Fonts.badge)
            .foregroundStyle(foreground)
            .lineLimit(1)
            .planReviewLineBox(10.5)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(background))
            .fixedSize()
    }
}

/// A caps section label (`600 10px/1`, tracking .5, `fg-2`): a 10 pt line box.
struct PlanReviewCapsLabel: View {
    var text: String

    var body: some View {
        Text(text.uppercased())
            .font(PlanReviewMetrics.Fonts.caps)
            .tracking(Theme.Fonts.capsTracking)
            .foregroundStyle(Theme.fg2)
            .lineLimit(1)
            .planReviewLineBox(10)
    }
}

// MARK: - CSS line height

extension View {
    /// CSS `line-height: 1` on a one-line label: the line box is exactly the font size, and the
    /// glyphs overflow it evenly above and below, as in the browser.
    func planReviewLineBox(_ size: CGFloat) -> some View {
        frame(height: size)
    }

    /// CSS `line-height: <multiple>` for a single-size system font. SwiftUI's own line is about
    /// 1.19 × size; the rest goes between lines and, as CSS half-leading, above the first and
    /// below the last line.
    func planReviewLineHeight(_ multiple: CGFloat, size: CGFloat) -> some View {
        let extra = max(0, (multiple - 1.19) * size)
        return lineSpacing(extra).padding(.vertical, extra / 2)
    }
}

/// `repeating-linear-gradient(135deg, fg-1 4% 0 8px, transparent 8px 16px)`.
struct PlanReviewStripes: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 16 * 2.squareRoot()
            var x: CGFloat = -size.height
            var path = Path()
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += step
            }
            context.stroke(path, with: .color(Theme.fg1.opacity(0.04)), lineWidth: 8)
        }
    }
}
