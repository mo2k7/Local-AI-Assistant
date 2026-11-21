//
//  PalettePreviewWindow.swift
//  AIAgentUI
//
//  Redesign T03: the preview card's own window. A borderless, non-activating
//  child `NSPanel` of the floating panel, placed from the panel's frame and
//  `NSScreen.visibleFrame`: on the right of the panel, or on the left when the
//  panel is snapped to the right edge (or there's no room on the right).
//
//  The card never takes key focus, so typing stays in the palette's search field.
//  It shows nothing the list doesn't already show and runs only the selected
//  item's own actions.
//

#if os(macOS)
import AppKit
import SwiftUI

// MARK: - Placement (pure)

enum PalettePreviewSide: Equatable, Sendable {
    /// Left of the panel (the panel is on the right of the screen).
    case left
    /// Right of the panel.
    case right
}

enum PalettePreviewPlacement {
    /// Which side of the panel the card goes on. A panel snapped to the right edge (or a
    /// right corner) flips the card to the left, one snapped to the left keeps it on the
    /// right; otherwise the card goes right when there's room, else left, else the
    /// roomier side.
    static func side(panelFrame: CGRect, visibleFrame: CGRect, snappedEdge: EdgeSnapping.Edge,
                     cardWidth: CGFloat = PaletteMetrics.cardWidth,
                     gap: CGFloat = PaletteMetrics.cardGap) -> PalettePreviewSide {
        let need = gap + cardWidth
        let roomRight = visibleFrame.maxX - panelFrame.maxX
        let roomLeft = panelFrame.minX - visibleFrame.minX
        switch snappedEdge {
        case .right, .topRight, .bottomRight:
            if roomLeft >= need || roomLeft >= roomRight { return .left }
        case .left, .topLeft, .bottomLeft:
            if roomRight >= need || roomRight >= roomLeft { return .right }
        case .top, .bottom, .none:
            break
        }
        if roomRight >= need { return .right }
        if roomLeft >= need { return .left }
        return roomRight >= roomLeft ? .right : .left
    }

    /// Use an in-panel preview when a child card would cover the search results.
    static func fitsBesidePanel(_ panel: CGRect, visibleFrame: CGRect) -> Bool {
        let space = max(visibleFrame.maxX - panel.maxX, panel.minX - visibleFrame.minX)
        return space >= PaletteMetrics.cardWidth + PaletteMetrics.cardGap
    }

    /// The card's window frame (AppKit coordinates, origin bottom-left). Its top lines up
    /// with the palette list (52 pt below the panel's top); its height is the content's,
    /// capped at 560 pt and kept on screen.
    static func frame(panelFrame: CGRect, visibleFrame: CGRect, snappedEdge: EdgeSnapping.Edge,
                      contentHeight: CGFloat) -> (frame: CGRect, side: PalettePreviewSide) {
        let width = PaletteMetrics.cardWidth
        let side = side(panelFrame: panelFrame, visibleFrame: visibleFrame, snappedEdge: snappedEdge)
        var x = side == .right
            ? panelFrame.maxX + PaletteMetrics.cardGap
            : panelFrame.minX - PaletteMetrics.cardGap - width
        x = min(max(x, visibleFrame.minX), max(visibleFrame.minX, visibleFrame.maxX - width))

        let top = min(panelFrame.maxY - PaletteMetrics.listTop, visibleFrame.maxY)
        let available = max(0, top - visibleFrame.minY)
        let height = min(contentHeight, PaletteMetrics.cardMaxHeight, available)
        return (CGRect(x: x, y: top - height, width: width, height: height), side)
    }

    /// Where the card starts its slide in: 8 pt toward the panel (task spec MOTION).
    static let slideDistance: CGFloat = 8

    static func slideStart(_ frame: CGRect, side: PalettePreviewSide) -> CGRect {
        frame.offsetBy(dx: side == .right ? -slideDistance : slideDistance, dy: 0)
    }
}

// MARK: - Window

/// Never key, never main: the search field keeps the keyboard.
final class PaletteCardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Buttons on the card answer the first click although the window isn't key.
final class PaletteCardHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// What the card shows; rebuilt by the overlay on every change.
struct PalettePreviewWindowContent {
    let item: PaletteItem
    let options: PaletteMenu?
    let onRun: @MainActor (Bool) -> Void
}

@MainActor
final class PalettePreviewWindowController {
    private var panel: PaletteCardPanel?
    private var hosting: PaletteCardHostingView<AnyView>?
    private weak var parent: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var content: PalettePreviewWindowContent?
    private var snappedEdge: EdgeSnapping.Edge = .none
    private var reduceMotion = false
    var onCompactLayoutChange: (@MainActor (Bool) -> Void)?
    private var compactLayout = false
    private var generation = 0
    private(set) var isShown = false
    private(set) var side: PalettePreviewSide = .right

    /// Shows, updates or hides the card. `content == nil` hides it.
    func update(parent newParent: NSWindow?, content newContent: PalettePreviewWindowContent?,
                snappedEdge edge: EdgeSnapping.Edge, reduceMotion: Bool) {
        snappedEdge = edge
        self.reduceMotion = reduceMotion
        content = newContent
        guard let newParent else {
            hide(reduceMotion: reduceMotion)
            return
        }
        if parent !== newParent { attach(to: newParent) }
        refreshLayout()
    }

    private func refreshLayout() {
        guard let parent else { return }
        let visible = (parent.screen ?? NSScreen.main)?.visibleFrame ?? parent.frame
        let compact = !PalettePreviewPlacement.fitsBesidePanel(parent.frame, visibleFrame: visible)
        if compact != compactLayout {
            compactLayout = compact
            onCompactLayoutChange?(compact)
        }
        guard !compact, let content else {
            hide(reduceMotion: reduceMotion)
            return
        }
        let panel = ensurePanel()
        panel.appearance = parent.effectiveAppearance
        let (frame, newSide) = layout(content)
        side = newSide
        if isShown {
            // Selection moves instantly: no animation on arrow keys.
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
            return
        }
        isShown = true
        generation += 1
        panel.level = parent.level
        if panel.parent !== parent {
            parent.addChildWindow(panel, ordered: .above)
        }
        panel.alphaValue = 0
        panel.setFrame(reduceMotion ? frame : PalettePreviewPlacement.slideStart(frame, side: newSide), display: true)
        panel.orderFront(nil)
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { context in
            if reduceMotion {
                context.duration = Motion.fastDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            } else {
                context.duration = Motion.riseDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            }
            panel.animator().alphaValue = 1
            panel.animator().setFrame(frame, display: true)
        }
    }

    func hide(reduceMotion: Bool = true) {
        guard isShown, let panel else { return }
        isShown = false
        generation += 1
        let token = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.fastDuration
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == token, let panel = self.panel else { return }
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
        }
    }

    /// Removes the window now (the overlay went away).
    func tearDown() {
        generation += 1
        isShown = false
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel = nil
        hosting = nil
        parent = nil
    }

    // MARK: Private

    private func attach(to window: NSWindow) {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        parent = window
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeScreenNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshLayout() }
            })
        }
    }

    private func ensurePanel() -> PaletteCardPanel {
        if let panel { return panel }
        let panel = PaletteCardPanel(
            contentRect: NSRect(x: 0, y: 0, width: PaletteMetrics.cardWidth, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace, .ignoresCycle]
        panel.animationBehavior = .none
        let hosting = PaletteCardHostingView(rootView: AnyView(EmptyView()))
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        return panel
    }

    /// Measures the content at 318 pt, lays out the root view and returns the frame.
    private func layout(_ content: PalettePreviewWindowContent) -> (CGRect, PalettePreviewSide) {
        let body = PalettePreviewCardBody(item: content.item, options: content.options, onRun: content.onRun)
            .frame(width: PaletteMetrics.cardWidth)
        let measure = NSHostingView(rootView: body)
        let contentHeight = ceil(measure.fittingSize.height)
        guard let parent else { return (.zero, .right) }
        let visible = (parent.screen ?? NSScreen.main)?.visibleFrame ?? parent.frame
        let placed = PalettePreviewPlacement.frame(
            panelFrame: parent.frame, visibleFrame: visible, snappedEdge: effectiveEdge(parent, visible),
            contentHeight: contentHeight)
        let scrolls = contentHeight > placed.frame.height + 0.5
        hosting?.rootView = AnyView(
            PalettePreviewWindowRoot(content: content, scrolls: scrolls)
                .frame(width: placed.frame.width, height: placed.frame.height))
        return placed
    }

    /// The edge the host reports, else the edge the panel is sitting against.
    private func effectiveEdge(_ parent: NSWindow, _ visible: CGRect) -> EdgeSnapping.Edge {
        if snappedEdge != .none { return snappedEdge }
        return EdgeSnapping.detectNearestEdge(frame: parent.frame, screen: visible)
    }
}

/// The card as its window draws it: the window supplies the shadow.
private struct PalettePreviewWindowRoot: View {
    let content: PalettePreviewWindowContent
    let scrolls: Bool

    var body: some View {
        let body = PalettePreviewCardBody(item: content.item, options: content.options, onRun: content.onRun)
        Group {
            if scrolls {
                ScrollView(.vertical) { body }
            } else {
                body
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PaletteCardBackground(radius: PaletteMetrics.cardRadius, showsShadow: false))
        .clipShape(RoundedRectangle(cornerRadius: PaletteMetrics.cardRadius, style: .continuous))
    }
}

/// Puts the preview card's window beside the panel window this view lives in.
struct PalettePreviewWindowHost: NSViewRepresentable {
    var content: PalettePreviewWindowContent?
    var snappedEdge: EdgeSnapping.Edge
    var reduceMotion: Bool
    var onCompactLayoutChange: @MainActor (Bool) -> Void

    func makeCoordinator() -> PalettePreviewWindowController { PalettePreviewWindowController() }

    func makeNSView(context: Context) -> PaletteWindowProbeView {
        let view = PaletteWindowProbeView()
        view.onWindowChange = { [weak controller = context.coordinator] in
            controller?.tearDown()
        }
        return view
    }

    func updateNSView(_ view: PaletteWindowProbeView, context: Context) {
        let controller = context.coordinator
        controller.onCompactLayoutChange = onCompactLayoutChange
        let content = content
        let edge = snappedEdge
        let reduceMotion = reduceMotion
        // After layout, so the panel's window and frame are current.
        DispatchQueue.main.async { [weak view] in
            controller.update(parent: view?.window, content: content, snappedEdge: edge, reduceMotion: reduceMotion)
        }
    }

    static func dismantleNSView(_ view: PaletteWindowProbeView, coordinator: PalettePreviewWindowController) {
        coordinator.tearDown()
    }
}

/// An empty view that reports when it leaves its window.
final class PaletteWindowProbeView: NSView {
    var onWindowChange: (@MainActor () -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window { onWindowChange?() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
