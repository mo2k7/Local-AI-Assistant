#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

// Renders the setup window (T12) for visual review into handoff/diff/12/app-<state>.png when
// AIAGENT_UI_RENDER_DIFF=1, otherwise into a temp folder so `swift test` leaves tracked files
// alone. Off screen only: never ordered in, transparent, click-through, never key, closed after.

@MainActor
private func renderPNG<V: View>(_ root: V, size: CGSize, dark: Bool) async throws -> Data {
    let view = NSHostingView(rootView: root
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, dark ? .dark : .light))
    view.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.hasShadow = false
    window.collectionBehavior = [.transient, .ignoresCycle]
    defer { window.orderOut(nil); window.close() }
    window.contentView = view
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(400))
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

private let diffDirectory: URL = {
    guard ProcessInfo.processInfo.environment["AIAGENT_UI_RENDER_DIFF"] == "1" else {
        return FileManager.default.temporaryDirectory.appendingPathComponent("ai-agent-onboarding-diff", isDirectory: true)
    }
    var url = URL(fileURLWithPath: #filePath)   // ui/Tests/AIAgentUITests/Redesign/T12/<file>
    for _ in 0..<6 { url.deleteLastPathComponent() }   // → repo
    return url.appendingPathComponent("handoff/diff/12", isDirectory: true)
}()

@Suite("T12 Onboarding render", .serialized)
@MainActor
struct OnboardingRenderTests {
    @Test func renderOnboardingForReview() async throws {
        try FileManager.default.createDirectory(at: diffDirectory, withIntermediateDirectories: true)
        let size = CGSize(width: 800, height: 600)
        let darkStates: Set<OnboardingPreviewState> = [.welcome, .geminiConnected, .macWaiting, .asksHigh, .done]
        for state in OnboardingPreviewState.allCases {
            let light = try await renderPNG(OnboardingPreviewWindow(state: state), size: size, dark: false)
            try light.write(to: diffDirectory.appendingPathComponent("app-\(state.rawValue).png"))
            #expect(light.count > 1_000)
            if darkStates.contains(state) {
                let dark = try await renderPNG(OnboardingPreviewWindow(state: state), size: size, dark: true)
                try dark.write(to: diffDirectory.appendingPathComponent("app-\(state.rawValue)-dark.png"))
            }
        }
    }
}
#endif
