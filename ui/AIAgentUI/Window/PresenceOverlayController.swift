#if os(macOS)
import AppKit
import SwiftUI

@MainActor
final class PresenceOverlayController {
    static let shared = PresenceOverlayController()
    private var panel: NSPanel?
    private let model = PresenceModel()

    func update(_ state: PresenceState) {
        if case .idle = state { hide(); return }
        if case .done = state { hide(); return }
        ensurePanel()
        model.state = state
    }
    func hide() { panel?.orderOut(nil) }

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
