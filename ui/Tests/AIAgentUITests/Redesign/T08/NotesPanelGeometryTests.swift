import Foundation
import Testing
@testable import AIAgentApp

#if os(macOS)
import AppKit

/// The drawer is a child of the floating panel: 600 wide, 8 off its side,
/// inset 12 top and bottom, opening toward the side with room.
@Suite("T08 drawer geometry")
@MainActor
struct NotesPanelGeometryTests {
    let screen = NSRect(x: 0, y: 0, width: 1728, height: 1080)

    @Test func opensLeadingWhenThereIsRoom() {
        let parent = NSRect(x: 1200, y: 200, width: 420, height: 680)
        #expect(NotesPanelController.side(parent: parent, screen: screen) == .leading)
        let frame = NotesPanelController.drawerFrame(parent: parent, side: .leading)
        #expect(frame == NSRect(x: 1200 - 8 - 600, y: 212, width: 600, height: 656))
    }

    @Test func flipsWhenThePanelIsSnappedToTheLeftEdge() {
        let parent = NSRect(x: 10, y: 200, width: 420, height: 680)
        #expect(NotesPanelController.side(parent: parent, screen: screen) == .trailing)
        let frame = NotesPanelController.drawerFrame(parent: parent, side: .trailing)
        #expect(frame.minX == parent.maxX + 8)
    }

    @Test func picksTheRoomierSideWhenNeitherFits() {
        let narrow = NSRect(x: 0, y: 0, width: 1280, height: 800)
        let parent = NSRect(x: 500, y: 100, width: 420, height: 600)
        #expect(NotesPanelController.side(parent: parent, screen: narrow) == .leading)
    }

    @Test func closedFrameSlidesTowardThePanel() {
        let open = NSRect(x: 592, y: 212, width: 600, height: 656)
        let closed = NotesPanelController.closedFrame(open: open, side: .leading)
        #expect(abs(closed.midX - (open.midX + 36)) < 0.001)
        #expect(abs(closed.width - 600 * 0.985) < 0.001)
        let mirrored = NotesPanelController.closedFrame(open: open, side: .trailing)
        #expect(abs(mirrored.midX - (open.midX - 36)) < 0.001)
    }

    @Test func handleSitsOnThePanelEdgeCentred() {
        let parent = NSRect(x: 1200, y: 200, width: 420, height: 680)
        let size = NSSize(width: 34, height: 100)
        let leading = NotesPanelController.handleFrame(parent: parent, side: .leading, size: size)
        #expect(leading == NSRect(x: 1166, y: 490, width: 34, height: 100))
        let trailing = NotesPanelController.handleFrame(parent: parent, side: .trailing, size: size)
        #expect(trailing.minX == parent.maxX)
    }

    @Test func shortPanelsKeepAUsableDrawer() {
        let parent = NSRect(x: 1200, y: 200, width: 300, height: 360)
        let frame = NotesPanelController.drawerFrame(parent: parent, side: .leading)
        #expect(frame.height == NotesPanelController.minDrawerHeight)
        #expect(abs(frame.midY - parent.midY) < 0.001)
    }
}
#endif
