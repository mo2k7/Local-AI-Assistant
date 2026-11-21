#if os(macOS)
//
//  NotesPanelController.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Notes drawer (Redesign T08 · Notes 1b)
//
//  The notes drawer is a child panel of the floating panel: 600 pt wide, 8 pt
//  off the panel's side, inset 12 pt top and bottom, ordered below it so it
//  slides out from behind (36 pt, scale .985 → 1, 300 ms; the fade 200 ms).
//  Reduce Motion: a 150 ms fade. It opens toward the side with room, so it
//  flips when the panel is snapped to a screen edge. While it is closed, a tab
//  on the same side of the panel opens it.
//
//  Public API is unchanged: `shared`, `setup(appState:)`, `show()`, `hide()`,
//  `toggle()`, `isVisible` (AppState, AppDelegate and the More menu use these).
//

import Foundation
import AppKit
import SwiftUI
import Combine

@MainActor
final class NotesPanelController: NSObject {

    // MARK: - Singleton

    static let shared = NotesPanelController()

    // MARK: - Geometry (anatomy: drawer left 32 / width 600 beside a panel at 640, top 22 vs 10)

    enum Side: Equatable, Sendable { case leading, trailing }

    static let drawerWidth: CGFloat = NotesDrawerStyle.drawerWidth
    static let gap: CGFloat = 8
    static let verticalInset: CGFloat = 12
    static let minDrawerHeight: CGFloat = 360
    static let slideDistance: CGFloat = 36
    static let closedScale: CGFloat = 0.985
    static let slideDuration: TimeInterval = 0.3
    static let fadeDuration: TimeInterval = 0.2
    static let reducedFadeDuration: TimeInterval = 0.15

    /// Which side of the panel the drawer opens on: the side with room for it,
    /// preferring the leading side (the prototype); if neither has room, the larger.
    static func side(parent: NSRect, screen: NSRect) -> Side {
        let needed = drawerWidth + gap
        let roomLeading = parent.minX - screen.minX
        let roomTrailing = screen.maxX - parent.maxX
        if roomLeading >= needed { return .leading }
        if roomTrailing >= needed { return .trailing }
        return roomLeading >= roomTrailing ? .leading : .trailing
    }

    /// The open drawer's frame beside `parent`.
    static func drawerFrame(parent: NSRect, side: Side) -> NSRect {
        let height = max(minDrawerHeight, parent.height - 2 * verticalInset)
        let y = parent.midY - height / 2
        let x = side == .leading ? parent.minX - gap - drawerWidth : parent.maxX + gap
        return NSRect(x: x, y: y, width: drawerWidth, height: height)
    }

    /// The closed (start / end of the slide) frame: 36 pt toward the panel, scaled .985.
    static func closedFrame(open frame: NSRect, side: Side) -> NSRect {
        let width = frame.width * closedScale
        let height = frame.height * closedScale
        let dx = side == .leading ? slideDistance : -slideDistance
        return NSRect(x: frame.midX - width / 2 + dx, y: frame.midY - height / 2, width: width, height: height)
    }

    /// The tab on the panel's edge, vertically centred.
    static func handleFrame(parent: NSRect, side: Side, size: NSSize) -> NSRect {
        let x = side == .leading ? parent.minX - size.width : parent.maxX
        return NSRect(x: x, y: parent.midY - size.height / 2, width: size.width, height: size.height)
    }

    // MARK: - Properties

    private var panel: NotesDrawerPanel?
    private var handlePanel: NotesDrawerPanel?
    private var handleHost: NSHostingView<NotesHandleHost>?
    private let handleModel = NotesHandleModel()
    private weak var appState: AppState?
    private weak var attachedParent: NSWindow?
    private var side: Side = .leading
    private var notesCountObserver: AnyCancellable?
    private var parentObservers: [NSObjectProtocol] = []
    private var visibilityObservers: [NSObjectProtocol] = []
    private(set) var isVisible: Bool = false

    /// Monotonic token bumped on every `show()`/`hide()`. The deferred
    /// `orderOut(nil)` in `hide()`'s animation completion captures the
    /// token and bails if it changed, so a `show()` mid-hide can't be
    /// order-out'd by the stale completion (M-11F).
    private var visibilityGeneration: Int = 0
    private let receiptSelection = ReceiptNoteSelection()
    private var receiptLoad: Task<Void, Never>?

    private static let standalonePositionKey = "notesPanelPosition"

    // MARK: - Initialization

    private override init() {
        super.init()
    }

    // MARK: - Setup

    /// Sets up the drawer with the SwiftUI content view, and the tab on the panel's edge.
    func setup(appState: AppState) {
        self.appState = appState
        if panel == nil { panel = makePanel(width: Self.drawerWidth, height: 600) }
        let contentView = NotesPanelView(receiptSelection: receiptSelection, appState: appState, onClose: { NotesPanelController.shared.hide() })
        panel?.contentView = NSHostingView(rootView: AnyView(contentView))

        if handlePanel == nil {
            let handle = makePanel(width: NotesDrawerHandle.width, height: 100)
            let host = NSHostingView(rootView: NotesHandleHost(model: handleModel) {
                NotesPanelController.shared.toggle()
            })
            handle.contentView = host
            handlePanel = handle
            handleHost = host
        }
        handleModel.count = appState.notes.count
        notesCountObserver = appState.$notes
            .map(\.count)
            .removeDuplicates()
            .sink { [weak self] count in
                Task { @MainActor in self?.handleModel.count = count }
            }
        observeFloatingPanelVisibility()
        refreshHandle()
    }

    private func makePanel(width: CGFloat, height: CGFloat) -> NotesDrawerPanel {
        let panel = NotesDrawerPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.title = "Notes"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        return panel
    }

    // MARK: - Parent (the floating panel)

    /// The floating panel, when it's on screen.
    private var visibleParent: NSWindow? {
        guard let window = FloatingPanelController.shared.window, window.isVisible else { return nil }
        return window
    }

    private func attach(_ child: NSWindow, to parent: NSWindow) {
        if child.parent !== parent {
            child.parent?.removeChildWindow(child)
            parent.addChildWindow(child, ordered: .below)
        }
        child.level = parent.level
        observe(parent)
    }

    private func detach(_ child: NSWindow?) {
        guard let child, let parent = child.parent else { return }
        parent.removeChildWindow(child)
    }

    private func observe(_ parent: NSWindow) {
        guard attachedParent !== parent else { return }
        for observer in parentObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        attachedParent = parent
        let center = NotificationCenter.default
        parentObservers = [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didMoveNotification,
        ].map { name in
            center.addObserver(forName: name, object: parent, queue: .main) { _ in
                Task { @MainActor in NotesPanelController.shared.relayout() }
            }
        }
    }

    /// Watches for the floating panel coming on screen, so the tab appears with it.
    private func observeFloatingPanelVisibility() {
        guard visibilityObservers.isEmpty else { return }
        let center = NotificationCenter.default
        visibilityObservers = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didBecomeKeyNotification,
        ].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard note.object is FloatingPanel else { return }
                Task { @MainActor in NotesPanelController.shared.refreshHandle() }
            }
        }
    }

    /// Keeps the drawer and the tab beside the panel after it resizes or moves,
    /// flipping sides when the panel moves to the other screen edge.
    private func relayout() {
        guard let parent = attachedParent, parent.isVisible,
              let screen = (parent.screen ?? NSScreen.main)?.visibleFrame else { return }
        side = Self.side(parent: parent.frame, screen: screen)
        if isVisible, let panel, panel.parent === parent {
            let frame = Self.drawerFrame(parent: parent.frame, side: side)
            if !Self.nearlyEqual(panel.frame, frame) {
                panel.setFrame(frame, display: true)
                panel.invalidateShadow()
            }
        }
        refreshHandle()
    }

    static func nearlyEqual(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
            && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    // MARK: - Tab on the panel's edge

    private func refreshHandle() {
        guard let handlePanel, let handleHost else { return }
        guard !isVisible, let parent = visibleParent,
              let screen = (parent.screen ?? NSScreen.main)?.visibleFrame else {
            detach(handlePanel)
            handlePanel.orderOut(nil)
            return
        }
        side = Self.side(parent: parent.frame, screen: screen)
        handleModel.side = side == .leading ? .leading : .trailing
        let size = handleHost.fittingSize
        handlePanel.setFrame(Self.handleFrame(parent: parent.frame, side: side,
                                              size: NSSize(width: NotesDrawerHandle.width, height: max(60, size.height))),
                             display: true)
        attach(handlePanel, to: parent)
        handlePanel.orderFront(nil)
        handlePanel.invalidateShadow()
    }

    // MARK: - Visibility

    func show(selectingNote id: String, in session: String?) {
        guard let appState else { return }
        receiptLoad?.cancel()
        receiptSelection.clear()
        guard !DesktopTaskPresentation.hasPendingApproval else {
            // Keep the exact pending card visible; switching chats would park its surface.
            if DesktopTaskPresentation.shared.surface == .workspace {
                AgentWindowController.shared.bringForward()
            } else {
                FloatingPanelController.shared.show()
            }
            return
        }
        show()
        let target = ReceiptNoteSelection.Target(id: id, session: session ?? appState.activeSessionId)
        receiptLoad = Task { @MainActor in
            await receiptSelection.resolve(target, activeSession: { appState.activeSessionId },
                                           showChat: { session in
                                               let previous = appState.activeSessionId
                                               await appState.showChat(session, while: {
                                                   !DesktopTaskPresentation.hasPendingApproval
                                               })
                                               let window = AgentWindowController.shared
                                               if !Task.isCancelled, appState.activeSessionId == session,
                                                  window.isVisible, window.workspace.availability.isAvailable,
                                                  window.workspace.navigation.destination == .chat(previous) {
                                                   window.workspace.openChat(session)
                                               }
                                           },
                                           contains: { id in appState.notes.contains { $0.id == id } },
                                           refresh: { await appState.refreshNotes(for: $0) })
        }
    }

    func show() {
        guard let panel else { return }
        // Invalidate any in-flight hide completion (M-11F).
        visibilityGeneration &+= 1
        if !isVisible {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let finalFrame: NSRect
            let startFrame: NSRect
            if let parent = visibleParent, let screen = (parent.screen ?? NSScreen.main)?.visibleFrame {
                side = Self.side(parent: parent.frame, screen: screen)
                finalFrame = Self.drawerFrame(parent: parent.frame, side: side)
                startFrame = reduceMotion ? finalFrame : Self.closedFrame(open: finalFrame, side: side)
                panel.alphaValue = 0
                panel.setFrame(startFrame, display: false)
                attach(panel, to: parent)
            } else {
                // The floating panel is hidden: show the drawer on its own, where it was last.
                detach(panel)
                finalFrame = standaloneFrame()
                startFrame = finalFrame
                panel.alphaValue = 0
                panel.setFrame(finalFrame, display: false)
            }
            detach(handlePanel)
            handlePanel?.orderOut(nil)

            NSApp.activate(ignoringOtherApps: true)
            panel.orderFront(nil)
            panel.makeKey()

            if reduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.reducedFadeDuration
                    panel.animator().alphaValue = 1
                }
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.slideDuration
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1)
                    panel.animator().setFrame(finalFrame, display: true)
                }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.fadeDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    panel.animator().alphaValue = 1
                }
            }
            panel.invalidateShadow()
        }
        isVisible = true
    }

    func hide() {
        receiptLoad?.cancel()
        receiptSelection.clear()
        guard let panel, isVisible else { return }

        // Bump + capture the generation so the deferred order-out below
        // is skipped if a `show()` runs before the animation completes (M-11F).
        visibilityGeneration &+= 1
        let hideGeneration = visibilityGeneration
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let originalFrame = panel.frame
        let attachedSide = side
        let targetFrame = (reduceMotion || panel.parent == nil)
            ? originalFrame
            : Self.closedFrame(open: originalFrame, side: attachedSide)

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? Self.reducedFadeDuration : Self.slideDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1)
            panel.animator().alphaValue = 0
            if !reduceMotion { panel.animator().setFrame(targetFrame, display: true) }
        }, completionHandler: { [weak self, panel, originalFrame] in
            Task { @MainActor in
                // Stale completion guard: if `show()` ran in the meantime,
                // leave the just-shown drawer visible.
                guard let self, self.visibilityGeneration == hideGeneration else { return }
                if panel.parent == nil { self.saveStandalonePosition(originalFrame) }
                self.detach(panel)
                panel.orderOut(nil)
                panel.setFrame(originalFrame, display: false)
                self.refreshHandle()
            }
        })
        isVisible = false
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
            if let appState, appState.notes.isEmpty { appState.loadNotes() }
        }
        Task { @MainActor in
            AppState.shared.isNotesPanelVisible = isVisible
        }
    }

    // MARK: - Standalone position (floating panel hidden)

    private func standaloneFrame() -> NSRect {
        let size = NSSize(width: Self.drawerWidth, height: 600)
        if let saved = UserDefaults.standard.string(forKey: Self.standalonePositionKey) {
            let frame = NSRectFromString(saved)
            if frame.width > 0, frame.height > 0,
               NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                return NSRect(origin: frame.origin, size: size)
            }
        }
        guard let screen = NSScreen.main?.visibleFrame else { return NSRect(origin: .zero, size: size) }
        return NSRect(x: screen.maxX - size.width - 20, y: screen.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    private func saveStandalonePosition(_ frame: NSRect) {
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: Self.standalonePositionKey)
    }
}

// MARK: - NSWindowDelegate

extension NotesPanelController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        isVisible = false
        Task { @MainActor in
            AppState.shared.isNotesPanelVisible = false
        }
    }
}

// MARK: - Window

/// Borderless panel that can still take keyboard focus (search, edit).
final class NotesDrawerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Tab host

@MainActor
final class NotesHandleModel: ObservableObject {
    @Published var count = 0
    @Published var side: NotesDrawerHandle.Side = .leading
}

struct NotesHandleHost: View {
    @ObservedObject var model: NotesHandleModel
    let open: () -> Void

    var body: some View {
        NotesDrawerHandle(count: model.count, side: model.side, open: open)
            .fixedSize()
    }
}
#endif
