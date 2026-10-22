#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor @Test(arguments: ["running", "paused", "taken_over", "awaiting_guard"])
func controlBarClearsAgentTargetAndStaysStillForOwner(state: String) async throws {
    let model = LiveOverlayModel()
    model.apply(kind: "state", payload: ["state": state])
    var regions: [String: CGRect] = [:]
    // Layout only: invisible, mouse transparent, never ordered front.
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    defer { window.orderOut(nil); window.close() }
    let host = NSHostingView(rootView: LiveOverlayRootView(
        model: model, topInset: 24, onRegions: { regions = $0 }, onSteerEditingEnded: {}))
    host.sizingOptions = []
    window.contentView = host
    func layout() async throws {
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    try await layout()
    let initial = try #require(regions[LiveOverlayRegion.bar])
    let target = CGPoint(x: initial.midX, y: initial.midY)
    model.apply(kind: "arrow_to", payload: ["x": target.x, "y": target.y])
    try await layout()
    let placed = try #require(regions[LiveOverlayRegion.bar])
    if state == "running" {
        #expect(!placed.contains(target))
        #expect(CGRect(x: 0, y: 24, width: 1440, height: 876).contains(placed))
        if let panel = regions[LiveOverlayRegion.panel] {
            #expect(!placed.intersects(panel))
        }
        // A further layout pass must not bounce the bar back onto the target.
        try await layout()
        #expect(regions[LiveOverlayRegion.bar] == placed)
    } else {
        #expect(placed == initial)
    }
}
#endif
