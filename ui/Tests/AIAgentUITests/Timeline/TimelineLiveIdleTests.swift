#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

// The chat timeline's live states, in a real (hidden) window: a looping indicator must animate on
// a Core Animation layer, never by rebuilding (and laying out) the thread every frame. Session 3
// measured the breathing dots and the thinking wave at ~5k layout passes a second each.

@MainActor
private final class TimelineHost: NSHostingView<AnyView> {
    var layouts = 0
    override func layout() {
        layouts += 1
        super.layout()
    }
}

@MainActor
private struct LiveTimeline {
    let host: TimelineHost
    let window: NSWindow

    init(_ state: TimelinePreviewState, dark: Bool, items: [TimelineItem]? = nil, streaming: Bool = false) {
        var run = TimelineFixtures.runs(state)[0]
        if let items { run = TimelineRun(id: "run", anchorID: TimelineFixtures.userID, user: run.user, items: items, isLive: true) }
        let view = TimelineRunView(run: run, contentWidth: 620, environment: TimelineFixtures.environment(streaming: streaming))
            .padding(16)
            .frame(width: 660, height: 700, alignment: .top)
        host = TimelineHost(rootView: AnyView(view))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 700), styleMask: [.titled],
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

@Suite("The live chat timeline settles")
@MainActor
struct TimelineLiveIdleTests {
    // Running steps keep a 1 s-or-slower live timer at most; nothing in them loops per frame.
    @Test(arguments: [(TimelinePreviewState.thinking, false), (.thinking, true), (.running, false),
                      (.waiting, false), (.correction, false)] as [(TimelinePreviewState, Bool)])
    func aLiveTimelineStopsLayingOutWhileIdle(state: TimelinePreviewState, dark: Bool) async {
        let live = LiveTimeline(state, dark: dark)
        defer { live.window.close() }
        let perSecond = await live.idle()
        #expect(perSecond < 15, "\(state.rawValue) \(dark ? "dark" : "light"): layout passes per second while idle: \(perSecond)")
    }

    @Test func theHeadersLiveRingStopsLayingOutWhileIdle() async {
        let ring = TimelineRing(size: 28, color: Theme.statusThinking, isActive: true).padding(20)
        let host = TimelineHost(rootView: AnyView(ring))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 120, height: 120), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        HiddenTestWindow.orderIn(window)
        defer { window.close() }
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            await Task.yield(); try? await Task.sleep(for: .milliseconds(8))
        }
        let before = host.layouts
        for _ in 0..<60 {
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            await Task.yield(); try? await Task.sleep(for: .milliseconds(8))
        }
        #expect(host.layouts - before <= 2, "the live ring laid out \(host.layouts - before)× in 60 idle cycles")
    }
}
#endif
