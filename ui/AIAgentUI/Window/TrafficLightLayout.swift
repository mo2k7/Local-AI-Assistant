#if os(macOS)
//
//  TrafficLightLayout.swift
//  AIAgentUI
//
//  Redesign T13 (T02 Q2): centres the window's own close / minimise / zoom buttons in the
//  panel's 52 pt header (TimelinePanelv2 anatomy: 14 pt inset, one button every 20 pt).
//
//  The buttons live in AppKit's title-bar container, which is 28 pt tall in a full-size
//  content window. The container is made as tall as the header (anchored to the window's
//  top) and the buttons are centred in it: the same approach as Electron's
//  `trafficLightPosition`. The container is transparent, so the header's own controls
//  beside the buttons keep receiving clicks. AppKit lays the title bar out again on resize
//  and key changes, so the controller re-applies this then.
//

import AppKit

enum TrafficLightLayout {
    /// The redesign header (TimelineHeaderView).
    static let headerHeight: CGFloat = 52
    /// Leading inset of the first button (anatomy 14 pt).
    static let leadingInset: CGFloat = 14
    /// Distance from one button's origin to the next (12 pt dots, 8 pt apart).
    static let pitch: CGFloat = 20

    /// The title-bar container's frame in its window (the window's top `headerHeight` points).
    static func containerFrame(windowSize: CGSize, current: CGRect) -> CGRect {
        let height = min(headerHeight, windowSize.height)
        return CGRect(x: current.minX, y: windowSize.height - height, width: current.width, height: height)
    }

    /// Each button's origin in the container: centred vertically, `pitch` apart.
    static func buttonOrigin(index: Int, buttonSize: CGSize, containerHeight: CGFloat) -> CGPoint {
        CGPoint(x: leadingInset + CGFloat(index) * pitch,
                y: ((containerHeight - buttonSize.height) / 2).rounded())
    }

    /// Applies the layout to `window` (no-op without standard buttons).
    @MainActor
    static func apply(to window: NSWindow) {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        guard let close = window.standardWindowButton(.closeButton),
              let titleBar = close.superview, let container = titleBar.superview else { return }
        let frame = containerFrame(windowSize: window.frame.size, current: container.frame)
        if container.frame != frame { container.frame = frame }
        if titleBar.frame.size.height != frame.height {
            titleBar.setFrameSize(NSSize(width: titleBar.frame.width, height: frame.height))
            titleBar.setFrameOrigin(.zero)
        }
        for (index, kind) in kinds.enumerated() {
            guard let button = window.standardWindowButton(kind) else { continue }
            let origin = buttonOrigin(index: index, buttonSize: button.frame.size, containerHeight: frame.height)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}
#endif
