#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

@Test @MainActor
func renderSettingsForReview() async throws {
    let root = InlineSettingsView(appState: .shared, isPresented: .constant(true))
        .frame(width: 520, height: 740)
        .environment(\.colorScheme, .light)
    let view = NSHostingView(rootView: root)
    view.frame = NSRect(x: 0, y: 0, width: 520, height: 740)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    window.appearance = NSAppearance(named: .aqua)
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: "/tmp/ai-agent-settings-light.png"))
}
#endif
