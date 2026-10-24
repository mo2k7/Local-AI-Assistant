import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

/// foundations/tokens.md §1, exactly.
@Suite("T00 · Theme tokens")
struct ThemeTokenTests {
    private typealias Token = (name: String, path: KeyPath<ThemePalette, ThemeRGBA>, light: ThemeRGBA, dark: ThemeRGBA)

    private static var tokens: [Token] { [
        ("fg-1", \.fg1, ThemeRGBA(0, 0, 0, 0.85), ThemeRGBA(255, 255, 255, 0.92)),
        ("fg-2", \.fg2, ThemeRGBA(0, 0, 0, 0.6), ThemeRGBA(235, 235, 245, 0.66)),
        ("fg-3", \.fg3, ThemeRGBA(0, 0, 0, 0.3), ThemeRGBA(235, 235, 245, 0.3)),
        ("panel-bg", \.panelBackground, ThemeRGBA(246, 246, 248, 0.8), ThemeRGBA(34, 34, 37, 0.78)),
        ("card-bg", \.cardBackground, ThemeRGBA(255, 255, 255, 0.66), ThemeRGBA(66, 66, 70, 0.5)),
        ("input-bg", \.inputBackground, ThemeRGBA(255, 255, 255, 0.9), ThemeRGBA(44, 44, 47, 0.9)),
        ("hover-bg", \.hoverBackground, ThemeRGBA(0, 122, 255, 0.08), ThemeRGBA(10, 132, 255, 0.16)),
        ("glass-stroke", \.glassStroke, ThemeRGBA(60, 60, 67, 0.2), ThemeRGBA(255, 255, 255, 0.13)),
        ("glass-highlight", \.glassHighlight, ThemeRGBA(255, 255, 255, 0.4), ThemeRGBA(255, 255, 255, 0.07)),
        ("primary-blue", \.primaryBlue, ThemeRGBA(0x00, 0x7A, 0xFF), ThemeRGBA(0x0A, 0x84, 0xFF)),
        ("success", \.success, ThemeRGBA(0x34, 0xC7, 0x59), ThemeRGBA(0x30, 0xD1, 0x58)),
        ("warning", \.warning, ThemeRGBA(0xFF, 0x95, 0x00), ThemeRGBA(0xFF, 0x9F, 0x0A)),
        ("danger", \.danger, ThemeRGBA(0xFF, 0x3B, 0x30), ThemeRGBA(0xFF, 0x45, 0x3A)),
        ("status-idle", \.statusIdle, ThemeRGBA(0x8E, 0x8E, 0x93), ThemeRGBA(0x98, 0x98, 0x9D)),
        ("status-thinking", \.statusThinking, ThemeRGBA(0x00, 0x7A, 0xFF), ThemeRGBA(0x0A, 0x84, 0xFF)),
        ("status-tool-call", \.statusToolCall, ThemeRGBA(0xAF, 0x52, 0xDE), ThemeRGBA(0xBF, 0x5A, 0xF2)),
        ("status-streaming", \.statusStreaming, ThemeRGBA(0x34, 0xC7, 0x59), ThemeRGBA(0x30, 0xD1, 0x58)),
        ("status-complete", \.statusComplete, ThemeRGBA(0x34, 0xC7, 0x59), ThemeRGBA(0x30, 0xD1, 0x58)),
        ("depth-surface-stroke", \.depthSurfaceStroke, ThemeRGBA(60, 60, 67, 0.14), ThemeRGBA(255, 255, 255, 0.1)),
        ("depth-floating-stroke", \.depthFloatingStroke, ThemeRGBA(60, 60, 67, 0.22), ThemeRGBA(255, 255, 255, 0.16)),
    ] }

    @Test("Every color token matches tokens.md in light and dark")
    func colorTokens() {
        for token in Self.tokens {
            #expect(Theme.light[keyPath: token.path] == token.light, "light \(token.name)")
            #expect(Theme.dark[keyPath: token.path] == token.dark, "dark \(token.name)")
        }
    }

    @Test("Depth shadows match tokens.md")
    func shadows() {
        #expect(Theme.light.depthBaseShadow == ThemeShadow(y: 12, blur: 32, color: ThemeRGBA(0, 0, 0, 0.22)))
        #expect(Theme.light.depthSurfaceShadow == ThemeShadow(y: 2, blur: 8, color: ThemeRGBA(0, 0, 0, 0.07)))
        #expect(Theme.light.depthFloatingShadow == ThemeShadow(y: 9, blur: 24, color: ThemeRGBA(0, 0, 0, 0.16)))
        #expect(Theme.dark.depthBaseShadow == ThemeShadow(y: 18, blur: 44, color: ThemeRGBA(0, 0, 0, 0.55)))
        #expect(Theme.dark.depthSurfaceShadow == ThemeShadow(y: 3, blur: 10, color: ThemeRGBA(0, 0, 0, 0.3)))
        #expect(Theme.dark.depthFloatingShadow == ThemeShadow(y: 12, blur: 28, color: ThemeRGBA(0, 0, 0, 0.5)))
        #expect(Theme.light.depthFloatingShadow.radius == 12)
        #expect(GlassDepth.base.shadow(in: Theme.dark) == Theme.dark.depthBaseShadow)
        #expect(GlassDepth.floating.shadow(in: Theme.light) == Theme.light.depthFloatingShadow)
    }

    @Test("Preview desk gradient values")
    func desk() {
        #expect(Theme.light.deskTop == ThemeRGBA(hex: 0xE7EAF0))
        #expect(Theme.light.deskBottom == ThemeRGBA(hex: 0xC9D0DB))
        #expect(Theme.dark.deskTop == ThemeRGBA(hex: 0x2B2F37))
        #expect(Theme.dark.deskBottom == ThemeRGBA(hex: 0x141519))
    }

    @Test("palette(for:) picks the scheme")
    func paletteForScheme() {
        #expect(Theme.palette(for: .light) == Theme.light)
        #expect(Theme.palette(for: .dark) == Theme.dark)
    }

    @Test("Shape and type constants match tokens.md §4–§5")
    func shapeAndType() {
        #expect(Theme.Radius.panel == 20)
        #expect(Theme.Radius.window == 12)
        #expect(Theme.Radius.card == 12)
        #expect(Theme.Radius.sheet == 14)
        #expect(Theme.Radius.notification == 16)
        #expect(Theme.Radius.button == 7)
        #expect(Theme.Radius.smallButton == 6)
        #expect(Theme.Size.button == 28)
        #expect(Theme.Size.sheetButton == 30)
        #expect(Theme.Size.keyField == 32)
        #expect(Theme.Size.segment == 22)
        #expect(Theme.Size.hairline == 0.5)
        #expect(Theme.Size.panelHeader == 48)
        #expect(Theme.Size.windowTitleBar == 52)
        #expect(Theme.Size.setupTitleBar == 46)
        #expect([Theme.Spacing.xs, Theme.Spacing.s, Theme.Spacing.m, Theme.Spacing.l, Theme.Spacing.xl] == [4, 8, 12, 16, 24])
        #expect(Theme.Fonts.capsTracking == 0.5)
    }

    // MARK: Derived colors

    @Test("Ink is color-mix(C 72%, fg-1), premultiplied like CSS")
    func inkMix() {
        let lightDanger = Theme.light.danger.mixed(with: Theme.light.fg1, share: 0.72)
        // alpha = .72·1 + .28·.85 = .958; red = 255·.72/.958
        #expect(abs(lightDanger.alpha - 0.958) < 1e-9)
        #expect(abs(lightDanger.red - 255 * 0.72 / 0.958) < 1e-9)
        #expect(abs(lightDanger.green - 59 * 0.72 / 0.958) < 1e-9)

        let darkBlue = Theme.dark.primaryBlue.mixed(with: Theme.dark.fg1, share: 0.72)
        // alpha = .72 + .28·.92 = .9776; channel = (C·.72 + 255·.92·.28) / .9776
        #expect(abs(darkBlue.alpha - 0.9776) < 1e-9)
        #expect(abs(darkBlue.red - (10 * 0.72 + 255 * 0.92 * 0.28) / 0.9776) < 1e-9)
        #expect(abs(darkBlue.blue - (255 * 0.72 + 255 * 0.92 * 0.28) / 0.9776) < 1e-9)
    }

    @Test("Mix extremes return the inputs")
    func mixExtremes() {
        let c = ThemeRGBA(10, 20, 30, 1)
        let fg = ThemeRGBA(200, 200, 200, 0.5)
        #expect(c.mixed(with: fg, share: 1) == c)
        let other = c.mixed(with: fg, share: 0)
        #expect(abs(other.red - 200) < 1e-9 && abs(other.alpha - 0.5) < 1e-9)
        #expect(Theme.inkShare == 0.72)
    }

    @Test("Hex initializer")
    func hex() {
        #expect(ThemeRGBA(hex: 0x0A84FF) == ThemeRGBA(10, 132, 255, 1))
        #expect(ThemeRGBA(hex: 0xFF3B30, alpha: 0.5) == ThemeRGBA(255, 59, 48, 0.5))
    }

    @Test("tint(P) is the color at P%")
    func tint() {
        #expect(Theme.danger.tint(14) == Theme.danger.opacity(0.14))
        #expect(Theme.accent.tint(9) == Theme.accent.opacity(0.09))
    }

    #if canImport(AppKit)
    @Test("Adaptive colors resolve to the light and dark token values")
    @MainActor
    func adaptiveResolution() throws {
        let color = NSColor(Theme.danger)
        let light = try #require(Self.resolve(color, in: .aqua))
        let dark = try #require(Self.resolve(color, in: .darkAqua))
        #expect(abs(light.redComponent * 255 - 255) < 0.01)
        #expect(abs(light.greenComponent * 255 - 59) < 0.01)
        #expect(abs(dark.greenComponent * 255 - 69) < 0.01)
        #expect(abs(dark.blueComponent * 255 - 58) < 0.01)

        let fg1Dark = try #require(Self.resolve(NSColor(Theme.fg1), in: .darkAqua))
        #expect(abs(fg1Dark.alphaComponent - 0.92) < 0.001)
    }

    @Test("Theme.ink resolves to the precomputed mix per appearance")
    @MainActor
    func themeInkResolution() throws {
        let ink = NSColor(Theme.ink(\.danger))
        let light = try #require(Self.resolve(ink, in: .aqua))
        let expected = Theme.light.danger.mixed(with: Theme.light.fg1, share: 0.72)
        #expect(abs(light.redComponent * 255 - expected.red) < 0.01)
        #expect(abs(light.alphaComponent - expected.alpha) < 0.001)
    }

    @Test("Color.ink mixes any color toward fg-1 for the appearance")
    @MainActor
    func colorInkResolution() throws {
        let ink = NSColor(Theme.warning.ink)
        let dark = try #require(Self.resolve(ink, in: .darkAqua))
        let expected = Theme.dark.warning.mixed(with: Theme.dark.fg1, share: 0.72)
        #expect(abs(dark.redComponent * 255 - expected.red) < 0.05)
        #expect(abs(dark.greenComponent * 255 - expected.green) < 0.05)
        #expect(abs(dark.alphaComponent - expected.alpha) < 0.001)
    }

    private static func resolve(_ color: NSColor, in name: NSAppearance.Name) -> NSColor? {
        guard let appearance = NSAppearance(named: name) else { return nil }
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return resolved
    }
    #endif
}
