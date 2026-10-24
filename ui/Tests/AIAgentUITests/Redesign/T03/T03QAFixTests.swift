#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

/// Fix B · the T13-QA items routed to the command palette (03): Q-03-1, Q-03-2, Q-03-3 and
/// the card's white-on-fill (Q-QA-colour).
@Suite("T03 · QA fixes")
@MainActor
struct T03QAFixTests {
    static let uiRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIAgentUI")

    static func source(_ path: String) throws -> String {
        try String(contentsOf: uiRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// Height of `view` laid out at the card's content width (AppKit reports whole points,
    /// so the checks below allow 1 pt).
    static func height<V: View>(_ view: V, width: CGFloat = PaletteMetrics.cardWidth) -> CGFloat {
        let host = NSHostingView(rootView: view.frame(width: width))
        return host.fittingSize.height
    }

    // MARK: Q-03-1 · 24 pt above the card's buttons

    @Test func cardButtonsSitOneMoreGapBelowTheLastBlock() throws {
        let card = try Self.source("Views/Palette/PalettePreviewCard.swift")
        #expect(card.contains("Color.clear.frame(height: 0).accessibilityHidden(true)\n            buttons"))
        // The spacer adds exactly one 12 pt column gap.
        let withSpacer = Self.height(VStack(spacing: 12) {
            Color.red.frame(height: 20)
            Color.clear.frame(height: 0)
            Color.blue.frame(height: 28)
        })
        let expected: CGFloat = 20 + 12 + 12 + 28
        #expect(withSpacer == expected)
    }

    // MARK: Q-03-2 · `line-height:1` boxes

    @Test func lineHeightOneBoxesAreFontSizePlusPadding() throws {
        #expect(PaletteText.box(11, padding: 4) == 19)      // esc cap, card chip
        #expect(PaletteText.box(10.5, padding: 3) == 16.5)  // row chip, thumb label
        let overlay = try Self.source("Views/Palette/PaletteOverlay.swift")
        #expect(overlay.contains(".frame(height: PaletteText.box(11, padding: 4))"))
        #expect(overlay.contains(".frame(height: PaletteText.box(10.5, padding: 3))"))
        #expect(overlay.contains(".frame(height: note.isEmpty ? 10 : 10.5)"))
        let card = try Self.source("Views/Palette/PalettePreviewCard.swift")
        #expect(card.contains(".frame(height: PaletteText.box(11, padding: 4))"))
        #expect(card.contains(".frame(height: PaletteText.box(10.5, padding: 3))"))

        let chip = Self.height(
            Text(verbatim: "Running").font(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 6).frame(height: PaletteText.box(10.5, padding: 3)).fixedSize())
        #expect(abs(chip - 16.5) <= 1)
    }

    // MARK: Q-03-3 · single lines keep their CSS half-leading

    @Test func singleLinesKeepTheirHalfLeading() {
        // Facts `12px/1.4`: one line is 16.8 pt.
        let fact = Self.height(Text(verbatim: "Status").font(.system(size: 12)).paletteLineHeight(1.4, size: 12))
        #expect(abs(fact - 16.8) <= 1, "\(fact)")
        // Quote `13px/1.45` + padding 9: 36.85 pt.
        let quote = Self.height(Text(verbatim: "Clean up Downloads").font(.system(size: 13))
            .paletteLineHeight(1.45, size: 13).padding(.vertical, 9))
        #expect(abs(quote - 36.85) <= 1, "\(quote)")
        // List rows `12px/1.35` + padding 3: 22.2 pt (24.2 pitch with the 2 pt gap).
        let row = Self.height(Text(verbatim: "Searched files").font(.system(size: 12))
            .paletteLineHeight(1.35, size: 12).padding(.vertical, 3))
        #expect(abs(row - 22.2) <= 1, "\(row)")
        // Mono `11.5px/1.6`: two lines are 36.8 pt.
        let mono = Self.height(Text(verbatim: "du -sh ~\n12G  ~").font(.system(size: 11.5).monospaced())
            .paletteLineHeight(1.6, size: 11.5, monospaced: true).fixedSize())
        #expect(abs(mono - 36.8) <= 1, "\(mono)")
        // No negative leading where the CSS line is shorter than the natural one.
        #expect(PaletteText.extraLeading(1.0, size: 12) == 0)
    }

    // MARK: Q-QA-colour

    @Test func primaryButtonTextGoesThroughTheTheme() throws {
        let card = try Self.source("Views/Palette/PalettePreviewCard.swift")
        #expect(card.contains(".foregroundStyle(primary ? Theme.onFill : Theme.fg1)"))
    }
}
#endif
