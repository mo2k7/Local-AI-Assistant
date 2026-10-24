//
//  Theme+Redesign.swift
//  AIAgentUI
//
//  Redesign (T00) design tokens: the exact light/dark values from
//  `foundations/tokens.md` §1, the derived tint/ink formulas (§2), type (§4)
//  and shape (§5). Extends the existing `BlueTheme.swift` palette without
//  renaming anything there.
//
//  Every redesign view takes its colors from `Theme` (or a shared control).
//  No literal colors outside this file.
//

import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Raw token values

/// One sRGB color token, channels 0–255 and alpha 0–1, exactly as written in
/// `foundations/tokens.md`. Kept as numbers so tests can check the values.
struct ThemeRGBA: Hashable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// `0xRRGGBB`.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF), alpha)
    }

    /// A static (non-adapting) SwiftUI color.
    var color: Color {
        Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255, opacity: alpha)
    }

    /// `color-mix(in srgb, self share, other (1 - share))`, premultiplied the way
    /// CSS mixes colors that carry alpha. Used for the "ink" (text on tint) color.
    func mixed(with other: ThemeRGBA, share: Double) -> ThemeRGBA {
        let p1 = min(max(share, 0), 1)
        let p2 = 1 - p1
        let alpha = alpha * p1 + other.alpha * p2
        guard alpha > 0 else { return ThemeRGBA(0, 0, 0, 0) }
        func channel(_ a: Double, _ b: Double) -> Double {
            (a * self.alpha * p1 + b * other.alpha * p2) / alpha
        }
        return ThemeRGBA(channel(red, other.red), channel(green, other.green), channel(blue, other.blue), alpha)
    }

    #if canImport(AppKit)
    var platformColor: NSColor {
        NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: alpha)
    }
    #elseif canImport(UIKit)
    var platformColor: UIColor {
        UIColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: alpha)
    }
    #endif
}

/// A CSS `box-shadow: 0 {y}px {blur}px {color}`. SwiftUI's shadow radius is
/// roughly half the CSS blur.
struct ThemeShadow: Hashable, Sendable {
    let y: CGFloat
    let blur: CGFloat
    let color: ThemeRGBA

    var radius: CGFloat { blur / 2 }
}

/// One full set of runtime tokens (`foundations/tokens.md` §1).
struct ThemePalette: Hashable, Sendable {
    let fg1: ThemeRGBA
    let fg2: ThemeRGBA
    let fg3: ThemeRGBA
    let panelBackground: ThemeRGBA
    let cardBackground: ThemeRGBA
    let inputBackground: ThemeRGBA
    let hoverBackground: ThemeRGBA
    let glassStroke: ThemeRGBA
    let glassHighlight: ThemeRGBA
    let primaryBlue: ThemeRGBA
    let success: ThemeRGBA
    let warning: ThemeRGBA
    let danger: ThemeRGBA
    /// `--info` (#5856D6, the system indigo): Deep Think.
    let info: ThemeRGBA
    let statusIdle: ThemeRGBA
    let statusThinking: ThemeRGBA
    let statusToolCall: ThemeRGBA
    let statusStreaming: ThemeRGBA
    let statusComplete: ThemeRGBA
    let depthBaseShadow: ThemeShadow
    let depthSurfaceShadow: ThemeShadow
    let depthFloatingShadow: ThemeShadow
    let depthSurfaceStroke: ThemeRGBA
    let depthFloatingStroke: ThemeRGBA
    /// Desk gradient behind windows in previews only (not shipped).
    let deskTop: ThemeRGBA
    let deskBottom: ThemeRGBA
}

// MARK: - Theme

enum Theme {

    // MARK: Palettes (exact, tokens.md §1)

    static let light = ThemePalette(
        fg1: ThemeRGBA(0, 0, 0, 0.85),
        fg2: ThemeRGBA(0, 0, 0, 0.6),
        fg3: ThemeRGBA(0, 0, 0, 0.3),
        panelBackground: ThemeRGBA(246, 246, 248, 0.8),
        cardBackground: ThemeRGBA(255, 255, 255, 0.66),
        inputBackground: ThemeRGBA(255, 255, 255, 0.9),
        hoverBackground: ThemeRGBA(0, 122, 255, 0.08),
        glassStroke: ThemeRGBA(60, 60, 67, 0.2),
        glassHighlight: ThemeRGBA(255, 255, 255, 0.4),
        primaryBlue: ThemeRGBA(hex: 0x007AFF),
        success: ThemeRGBA(hex: 0x34C759),
        warning: ThemeRGBA(hex: 0xFF9500),
        danger: ThemeRGBA(hex: 0xFF3B30),
        info: ThemeRGBA(hex: 0x5856D6),
        statusIdle: ThemeRGBA(hex: 0x8E8E93),
        statusThinking: ThemeRGBA(hex: 0x007AFF),
        statusToolCall: ThemeRGBA(hex: 0xAF52DE),
        statusStreaming: ThemeRGBA(hex: 0x34C759),
        statusComplete: ThemeRGBA(hex: 0x34C759),
        depthBaseShadow: ThemeShadow(y: 12, blur: 32, color: ThemeRGBA(0, 0, 0, 0.22)),
        depthSurfaceShadow: ThemeShadow(y: 2, blur: 8, color: ThemeRGBA(0, 0, 0, 0.07)),
        depthFloatingShadow: ThemeShadow(y: 9, blur: 24, color: ThemeRGBA(0, 0, 0, 0.16)),
        depthSurfaceStroke: ThemeRGBA(60, 60, 67, 0.14),
        depthFloatingStroke: ThemeRGBA(60, 60, 67, 0.22),
        deskTop: ThemeRGBA(hex: 0xE7EAF0),
        deskBottom: ThemeRGBA(hex: 0xC9D0DB)
    )

    static let dark = ThemePalette(
        fg1: ThemeRGBA(255, 255, 255, 0.92),
        fg2: ThemeRGBA(235, 235, 245, 0.66),
        fg3: ThemeRGBA(235, 235, 245, 0.3),
        panelBackground: ThemeRGBA(34, 34, 37, 0.78),
        cardBackground: ThemeRGBA(66, 66, 70, 0.5),
        inputBackground: ThemeRGBA(44, 44, 47, 0.9),
        hoverBackground: ThemeRGBA(10, 132, 255, 0.16),
        glassStroke: ThemeRGBA(255, 255, 255, 0.13),
        glassHighlight: ThemeRGBA(255, 255, 255, 0.07),
        primaryBlue: ThemeRGBA(hex: 0x0A84FF),
        success: ThemeRGBA(hex: 0x30D158),
        warning: ThemeRGBA(hex: 0xFF9F0A),
        danger: ThemeRGBA(hex: 0xFF453A),
        info: ThemeRGBA(hex: 0x5E5CE6),  // systemIndigo, dark (tokens.md lists light only)
        statusIdle: ThemeRGBA(hex: 0x98989D),
        statusThinking: ThemeRGBA(hex: 0x0A84FF),
        statusToolCall: ThemeRGBA(hex: 0xBF5AF2),
        statusStreaming: ThemeRGBA(hex: 0x30D158),
        statusComplete: ThemeRGBA(hex: 0x30D158),
        depthBaseShadow: ThemeShadow(y: 18, blur: 44, color: ThemeRGBA(0, 0, 0, 0.55)),
        depthSurfaceShadow: ThemeShadow(y: 3, blur: 10, color: ThemeRGBA(0, 0, 0, 0.3)),
        depthFloatingShadow: ThemeShadow(y: 12, blur: 28, color: ThemeRGBA(0, 0, 0, 0.5)),
        depthSurfaceStroke: ThemeRGBA(255, 255, 255, 0.1),
        depthFloatingStroke: ThemeRGBA(255, 255, 255, 0.16),
        deskTop: ThemeRGBA(hex: 0x2B2F37),
        deskBottom: ThemeRGBA(hex: 0x141519)
    )

    static func palette(for scheme: ColorScheme) -> ThemePalette {
        scheme == .dark ? dark : light
    }

    // MARK: Adaptive colors (resolve per light/dark appearance)

    static let fg1 = adaptive(\.fg1)
    static let fg2 = adaptive(\.fg2)
    static let fg3 = adaptive(\.fg3)
    static let panelBackground = adaptive(\.panelBackground)
    static let cardBackground = adaptive(\.cardBackground)
    static let inputBackground = adaptive(\.inputBackground)
    static let hoverBackground = adaptive(\.hoverBackground)
    static let glassStroke = adaptive(\.glassStroke)
    static let glassHighlight = adaptive(\.glassHighlight)
    /// `--primary-blue` (#007AFF / #0A84FF, the system blue): accent, links,
    /// focus, selection, LOW risk.
    static let accent = adaptive(\.primaryBlue)
    static let success = adaptive(\.success)
    static let warning = adaptive(\.warning)
    static let danger = adaptive(\.danger)
    /// `--info`: Deep Think (composer pill, user bubble chip).
    static let info = adaptive(\.info)
    /// Glyph or text drawn on a filled accent / state colour (send button, cursor ring, app tile).
    static let onFill = Color.white
    static let statusIdle = adaptive(\.statusIdle)
    static let statusThinking = adaptive(\.statusThinking)
    static let statusToolCall = adaptive(\.statusToolCall)
    static let statusStreaming = adaptive(\.statusStreaming)
    static let statusComplete = adaptive(\.statusComplete)
    static let depthSurfaceStroke = adaptive(\.depthSurfaceStroke)
    static let depthFloatingStroke = adaptive(\.depthFloatingStroke)

    // MARK: Derived (tokens.md §2)

    /// Neutral button fill: `fg-1` at 7%.
    static let neutralFill = fg1.opacity(0.07)
    /// Small (22–26 pt) button fill: `fg-1` at 6%.
    static let neutralFillSmall = fg1.opacity(0.06)
    /// Neutral button hover: `fg-1` at 12%.
    static let neutralFillHover = fg1.opacity(0.12)
    /// Segmented-control track: `fg-1` at 7%.
    static let segmentTrack = fg1.opacity(0.07)
    /// Not-run / empty progress track: `fg-1` at 12%.
    static let emptyTrack = fg1.opacity(0.12)
    /// Quiet inset well (Touch ID row): `fg-1` at 5%.
    static let insetFill = fg1.opacity(0.05)
    /// Keyboard focus ring: `primary-blue` at 52%.
    static let focusRing = accent.opacity(0.52)
    /// Selected segment shadow `0 1px 2px rgba(0,0,0,.13)`.
    static let selectedSegmentShadow = ThemeShadow(y: 1, blur: 2, color: ThemeRGBA(0, 0, 0, 0.13))
    /// Dimming scrim behind a centered sheet: `rgba(0,0,0,.18)`.
    static let scrim = ThemeRGBA(0, 0, 0, 0.18).color
    /// Flash ring (rule, passage): `rgba(0,122,255,.5)`.
    static let flashRing = ThemeRGBA(0, 122, 255, 0.5).color
    /// A fully clear stop for gradients.
    static let clear = ThemeRGBA(255, 255, 255, 0).color
    /// Switch knob shadow `0 1px 2px rgba(0,0,0,.25)` (Settings).
    static let knobShadow = ThemeShadow(y: 1, blur: 2, color: ThemeRGBA(0, 0, 0, 0.25))

    /// Settings icon tiles (Settings.logic.md). Fixed hex colors, the same in light and
    /// dark, so they are not palette tokens. `glyph` is the white tile glyph and switch knob.
    enum Tile {
        static let grayValue = ThemeRGBA(hex: 0x8E8E93)
        static let blueValue = ThemeRGBA(hex: 0x007AFF)
        static let graphiteValue = ThemeRGBA(hex: 0x48484A)
        static let greenValue = ThemeRGBA(hex: 0x34C759)
        static let tealValue = ThemeRGBA(hex: 0x5AC8FA)
        static let orangeValue = ThemeRGBA(hex: 0xFF9500)
        static let purpleValue = ThemeRGBA(hex: 0xAF52DE)
        static let glyphValue = ThemeRGBA(hex: 0xFFFFFF)

        static let gray = grayValue.color
        static let blue = blueValue.color
        static let graphite = graphiteValue.color
        static let green = greenValue.color
        static let teal = tealValue.color
        static let orange = orangeValue.color
        static let purple = purpleValue.color
        static let glyph = glyphValue.color
    }

    /// Default share of the base color in "ink" (text on tint): 72%.
    static let inkShare = 0.72

    /// Ink for a palette token, computed exactly from the light and dark values
    /// (`color-mix(in srgb, C share, var(--fg-1))`). Works on macOS 14.
    static func ink(_ token: KeyPath<ThemePalette, ThemeRGBA>, share: Double = inkShare) -> Color {
        adaptive(
            light: light[keyPath: token].mixed(with: light.fg1, share: share),
            dark: dark[keyPath: token].mixed(with: dark.fg1, share: share)
        )
    }

    // MARK: Shape (tokens.md §5)

    enum Radius {
        static let panel: CGFloat = 20
        static let window: CGFloat = 12
        static let card: CGFloat = 12
        static let group: CGFloat = 10
        static let popover: CGFloat = 10
        static let toast: CGFloat = 10
        static let sheet: CGFloat = 14
        static let notification: CGFloat = 16
        static let button: CGFloat = 7
        static let smallButton: CGFloat = 6
        static let field: CGFloat = 8
        static let segmentTrack: CGFloat = 7
        static let segment: CGFloat = 5
        static let iconTile: CGFloat = 5
    }

    enum Size {
        static let button: CGFloat = 28
        static let sheetButton: CGFloat = 30
        static let keyField: CGFloat = 32
        static let segment: CGFloat = 22
        static let smallButton: CGFloat = 24
        static let row: CGFloat = 34
        static let formRow: CGFloat = 44
        static let panelHeader: CGFloat = 48
        static let windowTitleBar: CGFloat = 52
        static let setupTitleBar: CGFloat = 46
        static let hairline: CGFloat = 0.5
        static let panelIdealWidth: CGFloat = 400
        static let panelIdealHeight: CGFloat = 600
        static let panelMinWidth: CGFloat = 300
        static let panelMinHeight: CGFloat = 400
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    // MARK: Type (tokens.md §4)

    enum Fonts {
        static let windowTitle = Font.system(size: 22, weight: .bold)
        static let receiptTitle = Font.system(size: 20, weight: .semibold)
        static let greeting = Font.system(size: 19, weight: .bold)
        static let panelTitle = Font.system(size: 15, weight: .bold)
        static let paneTitle = Font.system(size: 14, weight: .semibold)
        static let sheetTitle = Font.system(size: 14, weight: .bold)
        static let rowTitle = Font.system(size: 13, weight: .semibold)
        static let body = Font.system(size: 13, weight: .medium)
        static let secondaryBody = Font.system(size: 12, weight: .medium)
        static let button = Font.system(size: 12, weight: .semibold)
        static let buttonSmall = Font.system(size: 11.5, weight: .semibold)
        static let buttonLarge = Font.system(size: 12.5, weight: .semibold)
        static let caption = Font.system(size: 11, weight: .medium)
        static let capsLabel = Font.system(size: 10.5, weight: .bold)
        /// Risk band label: 700 11 pt.
        static let bandLabel = Font.system(size: 11, weight: .bold)
        /// Risk band tool: 500 11.5 pt.
        static let bandDetail = Font.system(size: 11.5, weight: .medium)
        static let badge = Font.system(size: 10.5, weight: .bold)
        static let badgeSmall = Font.system(size: 9.5, weight: .bold)
        /// Toast text: 500 12.5 pt.
        static let toast = Font.system(size: 12.5, weight: .medium)
        /// Touch ID row detail: 400 11.5 pt.
        static let authDetail = Font.system(size: 11.5, weight: .regular)
        /// Sheet footnote: 500 11 pt (same as caption).
        static let footnote = Font.system(size: 11, weight: .medium)
        static let mono = Font.system(size: 11.5, weight: .medium).monospaced()
        static let monoTimer = Font.system(size: 11, weight: .medium).monospacedDigit()

        /// Tracking for CAPS labels (+0.5).
        static let capsTracking: CGFloat = 0.5
    }

    // MARK: Factory

    static func adaptive(_ token: KeyPath<ThemePalette, ThemeRGBA>) -> Color {
        adaptive(light: light[keyPath: token], dark: dark[keyPath: token])
    }

    /// A color that resolves to `light` or `dark` with the view's appearance.
    static func adaptive(light: ThemeRGBA, dark: ThemeRGBA) -> Color {
        #if canImport(AppKit)
        let lightColor = light.platformColor
        let darkColor = dark.platformColor
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.isThemeDark ? darkColor : lightColor
        })
        #elseif canImport(UIKit)
        let lightColor = light.platformColor
        let darkColor = dark.platformColor
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? darkColor : lightColor
        })
        #endif
    }
}

#if canImport(AppKit)
extension NSAppearance {
    /// True for every dark appearance (incl. vibrant and high contrast).
    var isThemeDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
#endif

// MARK: - Tint and ink helpers

extension Color {
    /// Tint fill: this color at `pct` percent (`color-mix(in srgb, C P%, transparent)`).
    /// Band 8–10, chip/capsule 12–16, icon disc 14–16, selection 12.
    func tint(_ pct: Double) -> Color {
        opacity(pct / 100)
    }

    /// Tinted ink (text on a tint): 72% of this color mixed toward `fg-1`.
    var ink: Color { ink(share: Theme.inkShare) }

    /// Tinted ink with a custom share of this color (DocViewer and Computer Use use 0.75).
    /// Computed the same way on every macOS version (no `Color.mix`, which is macOS 15+).
    func ink(share: Double) -> Color {
        #if canImport(AppKit)
        let base = NSColor(self)
        return Color(nsColor: NSColor(name: nil) { appearance in
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = base.usingColorSpace(.sRGB)
            }
            guard let rgb = resolved else { return base }
            let palette = appearance.isThemeDark ? Theme.dark : Theme.light
            let mixed = ThemeRGBA(Double(rgb.redComponent) * 255, Double(rgb.greenComponent) * 255,
                                  Double(rgb.blueComponent) * 255, Double(rgb.alphaComponent))
                .mixed(with: palette.fg1, share: share)
            return mixed.platformColor
        })
        #elseif canImport(UIKit)
        let base = UIColor(self)
        return Color(uiColor: UIColor { traits in
            let rgb = base.resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard rgb.getRed(&r, green: &g, blue: &b, alpha: &a) else { return rgb }
            let palette = traits.userInterfaceStyle == .dark ? Theme.dark : Theme.light
            return ThemeRGBA(Double(r) * 255, Double(g) * 255, Double(b) * 255, Double(a))
                .mixed(with: palette.fg1, share: share).platformColor
        })
        #endif
    }
}

// MARK: - Depth

/// The three glass depths: shell deepest, cards middle, popovers lightest
/// (shared rule 9).
enum GlassDepth: Sendable, CaseIterable {
    case base
    case surface
    case floating

    func shadow(in palette: ThemePalette) -> ThemeShadow {
        switch self {
        case .base: return palette.depthBaseShadow
        case .surface: return palette.depthSurfaceShadow
        case .floating: return palette.depthFloatingShadow
        }
    }

    var stroke: Color {
        switch self {
        case .base: return Theme.glassStroke
        case .surface: return Theme.depthSurfaceStroke
        case .floating: return Theme.depthFloatingStroke
        }
    }

    var material: Material {
        switch self {
        case .base: return .ultraThinMaterial
        case .surface: return .thinMaterial
        case .floating: return .regularMaterial
        }
    }
}

private struct ThemeShadowModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let shadow: (ThemePalette) -> ThemeShadow

    func body(content: Content) -> some View {
        let value = shadow(Theme.palette(for: colorScheme))
        content.shadow(color: value.color.color, radius: value.radius, x: 0, y: value.y)
    }
}

extension View {
    /// Applies a depth shadow with the light or dark token values.
    func themeShadow(_ depth: GlassDepth) -> some View {
        modifier(ThemeShadowModifier { depth.shadow(in: $0) })
    }

    /// Applies a fixed token shadow (e.g. `Theme.selectedSegmentShadow`).
    func themeShadow(_ shadow: ThemeShadow) -> some View {
        modifier(ThemeShadowModifier { _ in shadow })
    }
}
