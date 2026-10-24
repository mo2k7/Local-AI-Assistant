#if os(macOS) && DEBUG
import SwiftUI

// Redesign T07 previews (DEBUG only). Every prototype state of ComputerUse.dc.html
// variant b, built by feeding the overlay model the same `ui` events the backend
// sends (docs/computer-use-live-protocol.md). Fixture text is the prototype's
// "Budget from receipts" task. Nothing here is reachable from the live path.

enum LiveOverlayPreviewFixtures {
    enum Demo: String, CaseIterable {
        case running, correction, approval, shellApproval, takeover, paused, done, stopped
        /// The owner denied the send and the task stopped (prototype "denied").
        case denied
        /// The owner denied the send and the agent carries on another way.
        case deniedContinuing
    }

    static let task = "Budget from receipts"
    static let steps = [
        "Read 6 receipts in ~/Documents/Receipts",
        "Open the October sheet in Budget 2026",
        "Enter the 6 receipts",
        "Check the total: $412.63",
        "Email the sheet to Sam",
        "Write the receipt",
    ]

    @MainActor
    static func model(_ demo: Demo) -> LiveOverlayModel {
        let model = LiveOverlayModel()
        model.taskText = task
        let current: Int
        switch demo {
        case .approval, .denied, .deniedContinuing: current = 4
        case .shellApproval: current = 3
        case .done: current = 6
        case .stopped: current = 3
        default: current = 2
        }
        for (i, text) in steps.enumerated() {
            // Steps after the current one use a status that isn't open, so the
            // current step stays the last open one (`LiveOverlayModel.currentStep`).
            let status = i < current ? "done" : i == current ? "acting" : "pending"
            model.apply(kind: "step", payload: ["index": i, "text": text, "status": status])
        }
        model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
        model.apply(kind: "arrow_to", payload: ["x": 540.0, "y": 330.0, "label": "Typing"])
        switch demo {
        case .running:
            break
        case .correction:
            model.debugPreviewAddOwnerNote("Uniqlo is a gift, put it under Gifts")
        case .approval:
            sendGuard(model)
        case .denied, .deniedContinuing:
            // The backend reports the owner's Deny; the overlay shows the denied state.
            sendGuard(model)
            model.apply(kind: "guard_resolved", payload: ["guard_id": "preview-send", "decision": "deny"])
            if demo == .denied {
                model.apply(kind: "state", payload: ["state": "stopped"])
            } else {
                model.apply(kind: "step", payload: ["index": 4, "status": "planning"])
            }
        case .shellApproval:
            model.apply(kind: "guard", payload: [
                "guard_id": "preview-shell", "category": "shell", "action": "run_shell",
                "what": "Run shell command: open ~/Documents/Budget\\ 2026.numbers",
                "command": "open ~/Documents/Budget\\ 2026.numbers",
                "shell_rights": ["network": false, "extra_write_paths": ["/Users/sam/Documents/Budget 2026.numbers"],
                                 "allow_open": true],
                "why": "A shell command can change or delete anything on this Mac",
                "buttons": ["deny", "show_first", "once"], "timeout_s": 60,
                "frame": [400.0, 200.0, 600.0, 30.0], "owner_auth": true,
            ])
        case .takeover:
            model.apply(kind: "state", payload: ["state": "taken_over"])
        case .paused:
            model.apply(kind: "state", payload: ["state": "paused"])
        case .done:
            model.apply(kind: "done", payload: ["summary": "Sheet filled, total checked, sent to Sam"])
        case .stopped:
            model.apply(kind: "state", payload: ["state": "stopped"])
        }
        return model
    }

    @MainActor
    private static func sendGuard(_ model: LiveOverlayModel) {
        model.apply(kind: "arrow_to", payload: ["x": 806.0, "y": 169.0, "label": "Send"])
        model.apply(kind: "guard", payload: [
            "guard_id": "preview-send", "category": "send_submit", "action": "click",
            "what": "Click \"Send\" in Mail\nTo: sam.kim@hey.com · Subject: October budget",
            "why": "Submitting or sending can't be undone from here",
            "buttons": ["deny", "show_first", "once", "task"], "timeout_s": 60,
            "frame": [780.0, 156.0, 52.0, 26.0], "owner_auth": false,
        ])
    }
}

private struct LiveOverlayPreview: View {
    let demo: LiveOverlayPreviewFixtures.Demo
    @State private var model: LiveOverlayModel

    init(_ demo: LiveOverlayPreviewFixtures.Demo) {
        self.demo = demo
        _model = State(initialValue: LiveOverlayPreviewFixtures.model(demo))
    }

    var body: some View {
        LiveOverlayRootView(model: model, topInset: 26, onRegions: { _ in }, onSteerEditingEnded: {})
            .frame(width: 1280, height: 800)
            .redesignPreviewCanvas()
    }
}

#Preview("Running · light") { LiveOverlayPreview(.running) }
#Preview("Running · dark") { LiveOverlayPreview(.running).preferredColorScheme(.dark) }
#Preview("Running · Reduce Motion") { LiveOverlayPreview(.running).forceReducedMotion() }
#Preview("Correction sent · light") { LiveOverlayPreview(.correction) }
#Preview("Correction sent · dark") { LiveOverlayPreview(.correction).preferredColorScheme(.dark) }
#Preview("Approval · light") { LiveOverlayPreview(.approval) }
#Preview("Approval · dark") { LiveOverlayPreview(.approval).preferredColorScheme(.dark) }
#Preview("Approval · Reduce Motion") { LiveOverlayPreview(.approval).forceReducedMotion() }
#Preview("Shell approval · light") { LiveOverlayPreview(.shellApproval) }
#Preview("Shell approval · dark") { LiveOverlayPreview(.shellApproval).preferredColorScheme(.dark) }
#Preview("You're in control · light") { LiveOverlayPreview(.takeover) }
#Preview("You're in control · dark") { LiveOverlayPreview(.takeover).preferredColorScheme(.dark) }
#Preview("Paused · light") { LiveOverlayPreview(.paused) }
#Preview("Paused · dark") { LiveOverlayPreview(.paused).preferredColorScheme(.dark) }
#Preview("Done · light") { LiveOverlayPreview(.done) }
#Preview("Done · dark") { LiveOverlayPreview(.done).preferredColorScheme(.dark) }
#Preview("Stopped · light") { LiveOverlayPreview(.stopped) }
#Preview("Stopped · dark") { LiveOverlayPreview(.stopped).preferredColorScheme(.dark) }
#Preview("Denied · light") { LiveOverlayPreview(.denied) }
#Preview("Denied · dark") { LiveOverlayPreview(.denied).preferredColorScheme(.dark) }
#Preview("Denied · Reduce Motion") { LiveOverlayPreview(.denied).forceReducedMotion() }
#Preview("Denied, carrying on · light") { LiveOverlayPreview(.deniedContinuing) }
#Preview("Denied, carrying on · dark") { LiveOverlayPreview(.deniedContinuing).preferredColorScheme(.dark) }
#endif
