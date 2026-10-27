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

    /// Display cycles as AppKit runs them (the run loop turns between them).
    func cycles(_ count: Int) async -> (layouts: Int, cpuMs: Double) {
        let before = host.layouts
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for _ in 0..<count {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(8))
        }
        return (host.layouts - before, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1_000_000)
    }

    /// Settles, then measures ~0.6 s of nothing happening.
    func idle() async -> (layouts: Int, cpuMs: Double) {
        _ = await cycles(30)
        return await cycles(60)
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
        let idle = await live.idle()
        #expect(idle.layouts <= 4, "\(dark ? "dark" : "light") \(Int(width)) pt: layout passes while idle: \(idle.layouts)")
    }

    @Test func movingFromTheBoardToTheInboxSettlesToo() async {
        let live = LiveWindow(destination: .board(Workspace.generalID))
        defer { live.window.close() }
        _ = await live.idle()
        live.env.navigation.destination = .inbox
        let idle = await live.idle()
        #expect(idle.layouts <= 4, "layout passes while idle on the Inbox: \(idle.layouts)")
    }

    @Test func missionControlWithSevenLiveRowsIsQuietWhileIdle() async {
        let live = LiveWindow(destination: .mission, working: 7)
        defer { live.window.close() }
        let idle = await live.idle()
        #expect(idle.layouts <= 4, "layout passes while idle: \(idle.layouts)")
        // 60 cycles take about 600 ms of wall time; idle pulses must cost the main thread almost nothing.
        #expect(idle.cpuMs < 120, "main-thread CPU while idle: \(idle.cpuMs) ms")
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
