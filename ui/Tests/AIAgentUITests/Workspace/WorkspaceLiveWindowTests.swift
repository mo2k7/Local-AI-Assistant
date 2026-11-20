#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

// The live window, not a static snapshot: WorkspaceRootView in a real (hidden) window with live
// runs and one waiting on an approval with a countdown, as the owner had it. Once idle, layout must
// stop and the main thread must go quiet. The owner's window went blank because a run card's whole
// content sat in a 1 s TimelineView with a repeating pulse inside it, so every live card was rebuilt
// and laid out again on every frame.

@MainActor
private final class CountingHost: NSHostingView<AnyView> {
    var layouts = 0
    override func layout() {
        layouts += 1
        super.layout()
    }
}

@MainActor
private struct LiveWindow {
    let store = RunStore()
    let env: WorkspaceEnvironment
    let host: CountingHost
    let window: NSWindow
    static let waiting = "run-" + String(repeating: "d", count: 32)

    init(destination: WorkspaceDestination, working: Int = 3, dark: Bool = true, width: CGFloat = 1400) {
        let nowMs = Int(Date().timeIntervalSince1970 * 1_000)
        for index in 0..<working {
            store.upsert(RunSnapshot(id: "run-" + String(format: "%032x", index + 1),
                                     spec: RunSpec(task: "Working agent \(index + 1) tidies the reports", workspaceID: Workspace.generalID),
                                     state: .working, step: "Reading the folder", startedMs: nowMs - (index + 1) * 60_000,
                                     tokens: 900, costUSD: 0.05, filesTouched: 1, approvalsWaiting: 0))
        }
        store.upsert(RunSnapshot(id: Self.waiting, spec: RunSpec(task: "Archive last year's invoices", workspaceID: Workspace.generalID),
                                 state: .needsYou, step: "Waiting for your approval", startedMs: nowMs - 300_000,
                                 tokens: 4_000, costUSD: 0.3, filesTouched: 0, approvalsWaiting: 1))
        store.apply(event: AgentRunEvent(id: Self.waiting, seq: 1, kind: .approval, payload: [
            "approval_id": .string("a-1"), "tool": .string("files"), "title": .string("Move 12 invoices to Archive"),
            "detail": .string(""), "risk": .string("medium"), "requires_owner_auth": .bool(false),
            "expires_at_ms": .int(nowMs + 120_000)], atMs: nowMs))
        _ = store.receiveApproval(ToolCall(name: "files", arguments: [
            "approval_id": .string("a-1"), "title": .string("Move 12 invoices to Archive"), "detail": .string("12 files"),
            "risk": .string("medium"), "reasons": .array([]), "offers_always": .bool(false),
            "requires_owner_auth": .bool(false), "expires_at_ms": .int(nowMs + 120_000)], status: .pending),
            requestID: Self.waiting)
        env = WorkspaceEnvironment(store: store, client: PreviewRunsClient(),
                                   workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: LiveAllowAuth()),
                                   grantFolder: { _ in })
        env.navigation.destination = destination
        env.reconcile()
        env.select(Self.waiting)
        host = CountingHost(rootView: AnyView(WorkspaceRootView(env: env)))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 900),
                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        HiddenTestWindow.orderIn(window)
    }

    /// Display cycles as AppKit runs them (the run loop turns between them). Returns the layout
    /// passes per second of wall time: the loop ran about 400 a second, while a settled board
    /// lays out only when a card's 1 s elapsed time ticks. Per second, because the parallel
    /// suite shares the main thread and stretches the same cycles over several seconds.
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
        let seconds = max(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18, 0.5)
        return Double(host.layouts - before) / seconds
    }

    /// Lets the window's appear animations finish (the inspector presenting, cards inserting: up
    /// to 3 s, until a quarter second passes almost without layout), then measures ~0.6 s of
    /// nothing happening. A loop never quiets down, so it still shows in the measurement.
    func idle() async -> Double {
        for _ in 0..<12 where await cycles(30) >= 10 {}
        return await cycles(60)
    }

    /// Every live dot in the window: a layer-backed pulse, never a SwiftUI animation.
    func pulsingDots() -> [PulsingDotView] {
        func walk(_ view: NSView) -> [PulsingDotView] {
            if let dot = view as? PulsingDotView { return [dot] }
            return view.subviews.flatMap(walk)
        }
        return walk(host)
    }
}

@MainActor
private final class LiveAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@Suite("The live Workspaces window settles")
@MainActor
struct WorkspaceLiveWindowTests {
    @Test(arguments: [(true, 1400), (false, 1400), (true, 2200)] as [(Bool, CGFloat)])
    func theRunBoardWithLiveCardsAndAPendingApprovalStopsLayingOut(dark: Bool, width: CGFloat) async {
        let live = LiveWindow(destination: .board(Workspace.generalID), dark: dark, width: width)
        defer { live.window.close() }
        let perSecond = await live.idle()
        #expect(perSecond < 100, "\(dark ? "dark" : "light") \(Int(width)) pt: layout passes per second while idle: \(perSecond)")
    }

    @Test func movingFromTheBoardToTheInboxSettlesToo() async {
        let live = LiveWindow(destination: .board(Workspace.generalID))
        defer { live.window.close() }
        _ = await live.idle()
        live.env.navigation.destination = .inbox
        let perSecond = await live.idle()
        #expect(perSecond < 100, "layout passes per second while idle on the Inbox: \(perSecond)")
    }

    @Test func missionControlWithSevenLiveRowsIsQuietWhileIdle() async {
        let live = LiveWindow(destination: .mission, working: 7)
        defer { live.window.close() }
        let perSecond = await live.idle()
        #expect(perSecond < 100, "layout passes per second while idle: \(perSecond)")
        // Each live row's dot pulses on its own layer (the render server animates it), so idle
        // rows cost the main thread nothing; a SwiftUI pulse redrew all seven every frame.
        let dots = live.pulsingDots()
        #expect(dots.count >= 7, "layer-backed live dots: \(dots.count)")
        #expect(dots.allSatisfy { $0.layer?.animation(forKey: PulsingDotView.pulseKey) != nil })
    }

    /// Source rule: nothing inside a TimelineView's content repeats on its own (a repeating symbol
    /// effect, a repeatForever animation or a LiveDot): the timeline would rebuild, and lay out,
    /// its whole content on every frame.
    @Test func noTimelineViewContainsARepeatingEffect() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../AIAgentUI").standardized
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for body in Self.timelineBodies(text) where ["options: .repeating", "repeatForever", "LiveDot("].contains(where: body.contains) {
                offenders.append(url.lastPathComponent)
            }
        }
        #expect(offenders.isEmpty, "a TimelineView's content repeats on its own in: \(offenders)")
    }

    /// The `{ ... }` content of every `TimelineView(...)` in a file (braces balanced).
    static func timelineBodies(_ text: String) -> [String] {
        var bodies: [String] = []
        var search = text.startIndex
        while let hit = text.range(of: "TimelineView(", range: search..<text.endIndex) {
            search = hit.upperBound
            guard let open = text[hit.upperBound...].firstIndex(of: "{") else { break }
            var depth = 0
            var index = open
            while index < text.endIndex {
                if text[index] == "{" { depth += 1 } else if text[index] == "}" { depth -= 1; if depth == 0 { break } }
                index = text.index(after: index)
            }
            bodies.append(String(text[open..<min(index, text.endIndex)]))
        }
        return bodies
    }

    @Test func theRuleFindsARepeatingEffectInsideATimeline() {
        let bad = "TimelineView(.periodic(from: .now, by: 1)) { c in VStack { LiveDot(color: .red, live: true) } }"
        let good = "TimelineView(.periodic(from: start, by: 1)) { c in Text(verbatim: x) }\nLiveDot(color: .red, live: true)"
        #expect(Self.timelineBodies(bad).contains { $0.contains("LiveDot(") })
        #expect(!Self.timelineBodies(good).contains { $0.contains("LiveDot(") })
    }
}
#endif
