#if os(macOS) && DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Visual self-check (handoff brief): renders the 1b overlay states to PNG when
// `T07_RENDER_DIR` is set, e.g.
//   T07_RENDER_DIR="$PWD/handoff/diff/07" swift test --package-path ui --filter ComputerUseRender
// The overlay is drawn into an off-screen, transparent, mouse-transparent window
// (never ordered front, Ruling 46) and captured with `cacheDisplay`, so the AppKit
// parts (the correction field, scroll views) draw too. Without the variable the
// test only checks that each state lays out.

@MainActor
private func capture(_ demo: LiveOverlayPreviewFixtures.Demo, dark: Bool) async throws -> NSBitmapImageRep? {
    _ = NSApplication.shared
    let model = LiveOverlayPreviewFixtures.model(demo)
    let size = CGSize(width: 1280, height: 800)
    let root = LiveOverlayRootView(model: model, topInset: 26, onRegions: { _ in }, onSteerEditingEnded: {})
        .frame(width: size.width, height: size.height)
        .redesignPreviewCanvas()
        .forceReducedMotion()
        .environment(\.colorScheme, dark ? .dark : .light)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                          backing: .buffered, defer: true)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    defer { window.orderOut(nil); window.close() }
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    host.frame = CGRect(origin: .zero, size: size)
    window.contentView = host
    for _ in 0..<15 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
    }
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
}

@Test @MainActor func computerUseRenderStates() async throws {
    let dir = ProcessInfo.processInfo.environment["T07_RENDER_DIR"]
    let cases: [(LiveOverlayPreviewFixtures.Demo, Bool)] = [
        (.running, false), (.running, true), (.correction, false), (.approval, false), (.approval, true),
        (.shellApproval, false), (.takeover, false), (.takeover, true), (.paused, false),
        (.done, false), (.stopped, false), (.denied, false), (.denied, true), (.deniedContinuing, false),
    ]
    for (demo, dark) in cases {
        let rep = try await capture(demo, dark: dark)
        #expect(rep != nil, "\(demo)")
        guard let dir, let rep, let png = rep.representation(using: .png, properties: [:]) else { continue }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let name = "app-\(demo.rawValue)\(dark ? "-dark" : "").png"
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }
}
#endif
