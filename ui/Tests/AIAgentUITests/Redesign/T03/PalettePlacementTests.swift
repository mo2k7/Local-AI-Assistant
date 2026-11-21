import Foundation
import Testing
@testable import AIAgentApp

#if os(macOS)
/// The preview card beside the panel: side, flip with the snapped edge, frame.
@Suite("T03 preview card placement")
struct PalettePlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
    let size = CGSize(width: 400, height: 600)

    func panel(x: CGFloat, y: CGFloat = 172) -> CGRect { CGRect(origin: CGPoint(x: x, y: y), size: size) }

    @Test func snappedRightFlipsTheCardLeft() {
        let frame = panel(x: screen.maxX - 400 - EdgeSnapping.edgeMargin)
        for edge in [EdgeSnapping.Edge.right, .topRight, .bottomRight] {
            #expect(PalettePreviewPlacement.side(panelFrame: frame, visibleFrame: screen, snappedEdge: edge) == .left)
        }
    }

    @Test func snappedLeftKeepsTheCardRight() {
        let frame = panel(x: EdgeSnapping.edgeMargin)
        for edge in [EdgeSnapping.Edge.left, .topLeft, .bottomLeft] {
            #expect(PalettePreviewPlacement.side(panelFrame: frame, visibleFrame: screen, snappedEdge: edge) == .right)
        }
    }

    @Test func floatingGoesRightWhenThereIsRoomElseLeft() {
        #expect(PalettePreviewPlacement.side(panelFrame: panel(x: 500), visibleFrame: screen, snappedEdge: .none) == .right)
        // 1512 - 1000 - 400 = 112 pt on the right: not enough for 12 + 318.
        #expect(PalettePreviewPlacement.side(panelFrame: panel(x: 1000), visibleFrame: screen, snappedEdge: .none) == .left)
        // A top/bottom snap decides by room only.
        #expect(PalettePreviewPlacement.side(panelFrame: panel(x: 556), visibleFrame: screen, snappedEdge: .top) == .right)
    }

    @Test func frameLinesUpWithTheListAndCapsAt560() {
        let p = panel(x: 500)
        let placed = PalettePreviewPlacement.frame(panelFrame: p, visibleFrame: screen, snappedEdge: .none,
                                                   contentHeight: 900)
        #expect(placed.side == .right)
        #expect(placed.frame.minX == p.maxX + 12)
        #expect(placed.frame.width == 318)
        #expect(placed.frame.maxY == p.maxY - 52)
        #expect(placed.frame.height == 560)

        let left = PalettePreviewPlacement.frame(panelFrame: panel(x: 1100), visibleFrame: screen,
                                                 snappedEdge: .right, contentHeight: 240)
        #expect(left.side == .left)
        #expect(abs(left.frame.maxX - 1088) < 0.001, "\(left.frame)")
        #expect(left.frame.height == 240)
    }

    @Test func frameStaysOnScreen() {
        // Panel near the bottom: the card can't run below the visible frame.
        let low = PalettePreviewPlacement.frame(panelFrame: panel(x: 500, y: -300), visibleFrame: screen,
                                                snappedEdge: .none, contentHeight: 500)
        #expect(low.frame.minY >= screen.minY)
        // A panel as wide as the screen: the card is clamped inside it.
        let wide = PalettePreviewPlacement.frame(
            panelFrame: CGRect(x: 0, y: 100, width: 1512, height: 700), visibleFrame: screen,
            snappedEdge: .none, contentHeight: 200)
        #expect(wide.frame.minX >= screen.minX && wide.frame.maxX <= screen.maxX)
    }

    @Test func compactPreviewKeepsResultsClearWhenNeitherSideFits() {
        let display = CGRect(x: -1024, y: 24, width: 1024, height: 744)
        let panel = CGRect(x: -720, y: 124, width: 420, height: 600)
        #expect(!PalettePreviewPlacement.fitsBesidePanel(panel, visibleFrame: display))
        #expect(!PalettePreviewPlacement.fitsBesidePanel(display, visibleFrame: display))

        let required = PaletteMetrics.cardWidth + PaletteMetrics.cardGap
        let onLeft = panel.offsetBy(dx: display.maxX - required - panel.maxX, dy: 0)
        let onRight = panel.offsetBy(dx: display.minX + required - panel.minX, dy: 0)
        #expect(PalettePreviewPlacement.fitsBesidePanel(onLeft, visibleFrame: display))
        #expect(PalettePreviewPlacement.fitsBesidePanel(onRight, visibleFrame: display))
        #expect(!PalettePreviewPlacement.fitsBesidePanel(onLeft.offsetBy(dx: 1, dy: 0), visibleFrame: display))
    }

    @Test func slideStartsEightPointsTowardThePanel() {
        let frame = CGRect(x: 912, y: 300, width: 318, height: 200)
        #expect(PalettePreviewPlacement.slideStart(frame, side: .right).minX == 904)
        #expect(PalettePreviewPlacement.slideStart(frame, side: .left).minX == 920)
    }
}
#endif
