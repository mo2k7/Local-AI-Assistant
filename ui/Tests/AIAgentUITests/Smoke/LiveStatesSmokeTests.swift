#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// Every screen in live states (owner, 2026-10-27: the Run Board and Inbox rendered blank in the
/// live app). Each surface is hosted in a real hidden window with live data (nine runs: working
/// ones streaming, questions, an approval waiting, queued, finished) and must be:
/// (a) not blank: ink on screen, readable text, its key labels, with readable contrast (read
///     from the drawn pixels: SwiftUI isn't in the in-process accessibility tree);
/// (b) calm when idle: no layout loop, little main-thread work over 2 s;
/// (c) within budget while three runs stream;
/// (d) all of that in light and dark.
/// A known failure is recorded as a known issue that names its owner and the bug; when the fix
/// lands the issue stops reproducing and the test fails until the known-issue mark is removed.
@MainActor
private final class SmokeAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@MainActor
private final class LiveWorkspace {
    let store: RunStore
    let env: WorkspaceEnvironment
    let streaming: [RunID]
    private var seq: [RunID: Int] = [:]
    private var tokens: [RunID: Double] = [:]
    private var applied: [RunID: Int] = [:]

    init(destination: WorkspaceDestination) {
        let store = RunFixtures.demoStore()
        self.store = store
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: SmokeAllowAuth())
        workspaces.addFolder("/Users/owner/Code/Ledger App")
        env = WorkspaceEnvironment(store: store, client: PreviewRunsClient(), workspaces: workspaces,
                                   grantFolder: { _ in })
        env.navigation.destination = destination
        env.reconcile()
        env.select("run-demo-1")
        streaming = Array((1...12).map { "run-demo-\($0)" }
            .filter { store.entry($0)?.snapshot.state == .working }.prefix(3))
        for id in streaming { seq[id] = 1_000; tokens[id] = 0; applied[id] = 0 }
    }

    /// One frame of streaming, as the backend sends it: a text delta per token (20 tokens/s per
    /// run) and a state snapshot (tokens, cost, step) every fourth token.
    func stream(frameSeconds: Double) {
        for id in streaming {
            tokens[id, default: 0] += 20 * frameSeconds
            while Double(applied[id] ?? 0) + 1 <= tokens[id] ?? 0 {
                applied[id, default: 0] += 1
                seq[id, default: 0] += 1
                let n = applied[id]!
                store.apply(event: AgentRunEvent(id: id, seq: seq[id]!, kind: .text,
                                                 payload: ["delta": .string(n % 30 == 0 ? "word\(n).\n\n" : "word\(n) ")],
                                                 atMs: RunFixtures.baseMs + n))
                if n % 4 == 0, var snapshot = store.entry(id)?.snapshot {
                    seq[id, default: 0] += 1
                    snapshot.tokens += 12
                    snapshot.costUSD += 0.0016
                    snapshot.step = "Writing section \(n / 20 + 1)"
                    snapshot.lastSeq = seq[id]!
                    store.apply(state: seq[id]!, snapshot: snapshot)
                }
            }
        }
    }
}

struct SmokeSurface: Sendable, CustomStringConvertible {
    let name: String
    let destination: WorkspaceDestination
    /// Read on screen (case-insensitive substrings); the sidebar's are checked for every surface.
    let labels: [String]
    /// Owner and bug of a known failure of the idle check, until its fix lands.
    var knownIdle: String?
    var knownFrames: String?
    var description: String { name }

    static let sidebar = ["Run Board", "Projects", "Settings"]
}

@Suite("Every screen in live states", .serialized)
@MainActor
struct LiveStatesSmokeTests {
    nonisolated static let surfaces: [SmokeSurface] = [
        SmokeSurface(name: "Run Board", destination: .board("ledger-app"),
                     labels: ["Fix failing", "Steer", "Stop"]),
        SmokeSurface(name: "Inbox", destination: .inbox, labels: ["Approve moving 48 files"]),
        SmokeSurface(name: "Mission Control", destination: .mission, labels: ["need you", "Fix failing invoice tests"]),
    ]

    static let minInk = 0.01            // a window of empty panes measures 0.000
    static let minReadable = 12
    /// A key label must be visible at all (white on white is ~1.0:1). Not a WCAG gate: the
    /// capture can't reproduce vibrancy (the sidebar's labels blend with a window-server
    /// material), so contrast is checked on each surface's own labels only.
    static let minContrast = 1.5
    static let idleLayoutLimit = 20       // layout passes in 2 s with nothing changing
    static let idleCPULimitMs = 300.0     // main-thread CPU in 2 s with nothing changing (15%)
    static let frameP95LimitMs = 50.0     // main-thread CPU per frame while 3 runs stream
    static let frameMaxLimitMs = 250.0
    /// Main-thread timing (idle CPU, per-frame CPU) is honest only with the process to itself: in
    /// the full parallel suite (2,600 tests share the main thread) other tests' work lands in the
    /// measured window. So, as the board's performance gate, timing runs alone:
    /// `AI_AGENT_PERF_GATE=1 swift test --package-path ui --filter LiveStatesSmokeTests`.
    /// Layout loops, blank screens and invisible labels are checked in every run.
    nonisolated static let timing = ProcessInfo.processInfo.environment["AI_AGENT_PERF_GATE"] == "1"

    @Test(arguments: surfaces, [ColorScheme.light, .dark])
    func isLiveCalmAndWithinBudget(_ surface: SmokeSurface, _ scheme: ColorScheme) async {
        let live = LiveWorkspace(destination: surface.destination)
        let smoke = SmokeHost(WorkspaceRootView(env: live.env), scheme: scheme)
        defer { smoke.close() }
        await smoke.settle(1.0)

        // (a) Not blank.
        let ink = smoke.inkRatio() ?? 0
        let read = smoke.readText()
        let labels = SmokeSurface.sidebar + surface.labels
        let found = labels.map { label in (label, read.first { $0.string.localizedCaseInsensitiveContains(label) }) }
        let missing = found.filter { $0.1 == nil }.map { $0.0 }
        let own = found.filter { surface.labels.contains($0.0) }
        let faint = own.compactMap { label, text in
            text.flatMap { $0.contrast < Self.minContrast ? "\(label) \(String(format: "%.1f", $0.contrast)):1" : nil }
        }
        let shown = own.compactMap { label, text in text.map { "\(label) \(String(format: "%.1f", $0.contrast)):1" } }
        print("SMOKE \(surface.name) \(scheme): ink=\(String(format: "%.3f", ink)) readable=\(read.count) missing=\(missing) contrast=\(shown)")
        #expect(ink >= Self.minInk, "\(surface.name) (\(scheme)) is blank: ink \(ink)")
        #expect(read.count >= Self.minReadable, "\(surface.name) (\(scheme)) shows \(read.count) readable strings")
        #expect(missing.isEmpty, "\(surface.name) (\(scheme)) doesn't show \(missing); read: \(read.prefix(30).map { $0.string })")
        #expect(faint.isEmpty, "\(surface.name) (\(scheme)) key labels drawn invisibly: \(faint)")

        // (b) Calm when idle.
        let idle = await smoke.idle(2)
        print("SMOKE \(surface.name) \(scheme): idle layouts=\(idle.layouts) cpu=\(String(format: "%.0f", idle.cpuMs))ms")
        Self.check(surface.knownIdle) {
            #expect(idle.layouts <= Self.idleLayoutLimit,
                    "\(surface.name) (\(scheme)) laid out \(idle.layouts)× in 2 s idle (layout loop)")
            if Self.timing {
                #expect(idle.cpuMs <= Self.idleCPULimitMs,
                        "\(surface.name) (\(scheme)) used \(Int(idle.cpuMs)) ms of main-thread CPU in 2 s idle")
            }
        }

        // (c) Within budget while three runs stream (timing: alone only).
        guard Self.timing else { return }
        let frames = await Self.streamFrames(live, smoke, seconds: 2)
        let sorted = frames.sorted()
        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let worst = sorted.last ?? 0
        print("SMOKE \(surface.name) \(scheme): frames=\(frames.count) p95=\(String(format: "%.1f", p95))ms max=\(String(format: "%.1f", worst))ms streaming=\(live.streaming)")
        Self.check(surface.knownFrames) {
            #expect(p95 <= Self.frameP95LimitMs, "\(surface.name) (\(scheme)) p95 \(p95) ms per frame while streaming")
            #expect(worst <= Self.frameMaxLimitMs, "\(surface.name) (\(scheme)) worst frame \(worst) ms while streaming")
        }
    }

    /// Main-thread CPU (ms) of each 60 Hz frame: the store updates plus SwiftUI update, layout, draw.
    private static func streamFrames(_ live: LiveWorkspace, _ smoke: SmokeHost, seconds: Double) async -> [Double] {
        var frames: [Double] = []
        for _ in 0..<Int(seconds * 60) {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            live.stream(frameSeconds: 1.0 / 60)
            smoke.host.layoutSubtreeIfNeeded()
            smoke.host.displayIfNeeded()
            frames.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000)
            try? await Task.sleep(for: .milliseconds(16))
        }
        return frames
    }

    private static func check(_ known: String?, _ body: () -> Void) {
        if let known { withKnownIssue(Comment(rawValue: known)) { body() } } else { body() }
    }
}
#endif
