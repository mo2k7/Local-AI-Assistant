#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

// Text in the window's chips and on the Stop button meets WCAG AA (4.5:1) in light and dark.
// Session 2 measured the light-mode "2 need you" chip at 2.0:1 and the card's Stop at 2.9:1:
// both drew the raw risk color on its own wash.

@MainActor
private enum Contrast {
    static func rgba(_ color: Color, _ appearance: NSAppearance) -> (Double, Double, Double, Double) {
        var out = (0.0, 0.0, 0.0, 1.0)
        appearance.performAsCurrentDrawingAppearance {
            let c = NSColor(color).usingColorSpace(.sRGB) ?? .black
            out = (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), Double(c.alphaComponent))
        }
        return out
    }

    static func over(_ top: (Double, Double, Double, Double), _ bottom: (Double, Double, Double)) -> (Double, Double, Double) {
        (top.0 * top.3 + bottom.0 * (1 - top.3), top.1 * top.3 + bottom.1 * (1 - top.3), top.2 * top.3 + bottom.2 * (1 - top.3))
    }

    static func luminance(_ c: (Double, Double, Double)) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2)
    }

    static func ratio(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func window(_ appearance: NSAppearance) -> (Double, Double, Double) {
        let c = rgba(Color(nsColor: .windowBackgroundColor), appearance)
        return (c.0, c.1, c.2)
    }
}

@Suite("Window text contrast")
@MainActor
struct WorkspaceContrastTests {
    private static let appearances: [(String, NSAppearance)] = [("light", NSAppearance(named: .aqua)!),
                                                                 ("dark", NSAppearance(named: .darkAqua)!)]

    @Test func everyChipColorReadsAtAAOnItsWash() {
        let colors: [(String, Color)] = [("warning", Theme.warning), ("danger", Theme.danger), ("accent", Theme.accent),
                                         ("success", Theme.success), ("info", Theme.info)]
        for (mode, appearance) in Self.appearances {
            let window = Contrast.window(appearance)
            for (name, color) in colors {
                var wash = Contrast.rgba(color, appearance)
                wash.3 *= WorkspaceChip.washOpacity
                let background = Contrast.over(wash, window)
                let text = Contrast.over(Contrast.rgba(WorkspaceChip.ink(color), appearance), background)
                let ratio = Contrast.ratio(text, background)
                #expect(ratio >= 4.5, "\(mode) \(name) chip: \(ratio)")
            }
        }
    }

    @Test func theStopButtonsLabelReadsAtAAOnItsFill() {
        for (mode, appearance) in Self.appearances {
            let card = Contrast.over(Contrast.rgba(Theme.cardBackground, appearance), Contrast.window(appearance))
            let fill = Contrast.over(Contrast.rgba(Theme.neutralFill, appearance), card)
            let text = Contrast.over(Contrast.rgba(WorkspaceButtonStyle.labelColor(.danger), appearance), fill)
            let ratio = Contrast.ratio(text, fill)
            #expect(ratio >= 4.5, "\(mode) Stop: \(ratio)")
        }
    }
}
#endif
