#if os(macOS)
import AppKit
import SwiftUI

@MainActor
final class PresenceOverlayController {
    static let shared = PresenceOverlayController()
    private var panel: NSPanel?
    private let model = PresenceModel()

    // Throttle redraws to <=20 Hz and drop redundant identical states so a fast
    // step stream from the backend can't thrash the overlay (Plan 5 Task 7).
    private static let minInterval: TimeInterval = 1.0 / 20.0
    private var lastState: PresenceState = .idle
    private var lastUpdate: TimeInterval = 0

    func update(_ state: PresenceState) {
        if case .idle = state { applyHide(state); return }
        if case .done = state { applyHide(state); return }
        // Drop redundant identical states.
        if state == lastState { return }
        // Rate-limit visible updates to <=20 Hz; coalesce by keeping the latest.
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastUpdate < Self.minInterval { return }
        lastUpdate = now
        lastState = state
        ensurePanel()
        model.state = state
    }

    func hide() { applyHide(.idle) }

    private func applyHide(_ state: PresenceState) {
        lastState = state
        lastUpdate = ProcessInfo.processInfo.systemUptime
        panel?.orderOut(nil)
    }

    private func ensurePanel() {
        if panel != nil { panel?.orderFrontRegardless(); return }
        guard let screen = NSScreen.main else { return }
        let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = NSHostingView(rootView: PresenceOverlayView(model: model))
        p.setFrame(screen.frame, display: true)
        p.orderFrontRegardless()
        self.panel = p
    }
}
#endif
