#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
private struct GuardLayoutHost: View {
    @ObservedObject var model: LiveOverlayModel
    let fullOverlay: Bool

    var body: some View {
        if fullOverlay {
            LiveOverlayRootView(model: model, topInset: 24, onRegions: { _ in },
                                onSteerEditingEnded: {})
        } else if let card = model.guardCard {
            GuardCardView(model: model, card: card)
        }
    }
}

@MainActor
private func layoutWindow(_ model: LiveOverlayModel, fullOverlay: Bool) -> NSWindow {
    // Never ordered front or given focus; no input or approvals are posted.
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: GuardLayoutHost(model: model, fullOverlay: fullOverlay))
    host.sizingOptions = []
    window.contentView = host
    return window
}

@MainActor
private func settleLayout(_ window: NSWindow) async throws {
    for _ in 0..<10 {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
private func showDetails(_ model: LiveOverlayModel, text: String, id: String = "navigation-layout") {
    model.apply(kind: "guard", payload: [
        "guard_id": id, "category": "send_submit", "action": "navigate", "what": text,
        "why": "Open the site requested by the owner", "buttons": ["deny", "once", "task"],
        "timeout_s": 60,
    ])
}

@MainActor @Test(arguments: [false, true])
func shortGuardDetailsFitWithDirectChoices(fullOverlay: Bool) async throws {
    let model = LiveOverlayModel()
    showDetails(model, text: "Navigate to https://www.wikipedia.org/")
    let window = layoutWindow(model, fullOverlay: fullOverlay)
    defer { window.orderOut(nil); window.close() }
    try await settleLayout(window)

    let card = try #require(model.guardCard)
    let geometry = try #require(card.whatGeometry)
    #expect(geometry.isMeasured)
    #expect(geometry.fits, "short details must be fully visible: \(geometry)")
    #expect(card.whatEndInView)
    #expect(model.allowArmedShown)
    #expect(!card.answered) // Available choices are not automatic consent.
}

@MainActor @Test(arguments: [false, true])
func longGuardDetailsScrollWithoutDisablingChoices(fullOverlay: Bool) async throws {
    let model = LiveOverlayModel()
    showDetails(model, text: (1...60).map { "Detail line \($0)" }.joined(separator: "\n"))
    let window = layoutWindow(model, fullOverlay: fullOverlay)
    defer { window.orderOut(nil); window.close() }
    try await settleLayout(window)

    let card = try #require(model.guardCard)
    let geometry = try #require(card.whatGeometry)
    #expect(geometry.isMeasured)
    #expect(!geometry.fits)
    #expect(!geometry.endVisible)
    #expect(!card.whatEndInView)
    #expect(model.allowArmedShown)
    #expect(!card.answered)
}

@MainActor @Test(arguments: [false, true])
func replacementGuardGetsFreshLayoutAndNeedsNewDecision(fullOverlay: Bool) async throws {
    let model = LiveOverlayModel()
    showDetails(model, text: "Open the requested page", id: "first")
    let window = layoutWindow(model, fullOverlay: fullOverlay)
    defer { window.orderOut(nil); window.close() }
    try await settleLayout(window)
    #expect(model.guardCard?.whatEndInView == true)

    // Equal geometry still needs to reach the replacement card.
    showDetails(model, text: "Open the requested page", id: "second")
    try await settleLayout(window)
    let card = try #require(model.guardCard)
    #expect(card.guardId == "second")
    #expect(card.whatGeometry?.fits == true)
    #expect(card.whatEndInView)
    #expect(!card.pointerEntered)
    #expect(model.allowArmedShown)
    #expect(!card.answered)
}
#endif
