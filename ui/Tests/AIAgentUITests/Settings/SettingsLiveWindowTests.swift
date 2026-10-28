#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

// The live Settings window, not a snapshot: each pane, once idle, stops laying out.
// Session 2's smoke suite measured the Model pane at ~56 layout passes a second while idle.

@MainActor
private final class SettingsHost: NSHostingView<AnyView> {
    var layouts = 0
    override func layout() {
        layouts += 1
        super.layout()
    }
}

@MainActor
private struct LiveSettings {
    let host: SettingsHost
    let window: NSWindow

    init(_ pane: SettingsPane, dark: Bool) {
        let store = RedesignFixtures.permissionStore()
        let view = SettingsWindowView(appState: .shared, permissions: store,
                                      toolModel: ToolPermissionsModel(store: store, gate: TouchIDGateModel()),
                                      capabilities: .inMemory, initialPane: pane)
        host = SettingsHost(rootView: AnyView(view))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 660), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        HiddenTestWindow.orderIn(window)
    }

    func cycles(_ count: Int) async -> Double {
        let before = host.layouts
        let start = ContinuousClock.now
        for _ in 0..<count {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(8))
        }
        let elapsed = (ContinuousClock.now - start).components
        return Double(host.layouts - before) / max(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18, 0.5)
    }

    func idle() async -> Double {
        for _ in 0..<12 where await cycles(30) >= 10 {}
        return await cycles(60)
    }
}

@Suite("The live Settings window settles")
@MainActor
struct SettingsLiveWindowTests {
    @Test(arguments: [false, true])
    func theModelPaneStopsLayingOutWhileIdle(dark: Bool) async {
        let live = LiveSettings(.model, dark: dark)
        defer { live.window.close() }
        let perSecond = await live.idle()
        #expect(perSecond < 10, "\(dark ? "dark" : "light") Model pane: layout passes per second while idle: \(perSecond)")
    }
}
#endif
