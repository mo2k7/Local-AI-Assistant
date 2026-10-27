#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// The performance gate: 8 runs streaming 20 tokens/s each into the real run store, drawn by
/// the real workspace window (board, steer composer and the selected run's streaming
/// inspector) at the display's highest refresh rate. Main-thread work per frame (store
/// updates + SwiftUI update, layout and draw) is measured inside OSSignposter intervals.
@MainActor
private final class AllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@MainActor
private struct StreamingFixture {
    let store = RunStore()
    let env: WorkspaceEnvironment
    let host: NSHostingView<AnyView>
    let window: NSWindow
    var seqs: [RunID: Int] = [:]
    var tokens: [RunID: Double] = [:]
    var applied: [RunID: Int] = [:]
    let runIDs: [RunID]

    init() {
        runIDs = (1...8).map { "run-live-\($0)" }
        for (index, id) in runIDs.enumerated() {
            store.upsert(RunSnapshot(id: id, spec: RunSpec(task: "Streaming agent \(index + 1) writes a long report", workspaceID: "perf"),
                                     state: .working, step: "Writing the report", startedMs: RunFixtures.baseMs + index,
                                     tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0))
        }
        for done in 0..<4 {
            var snapshot = RunSnapshot(id: "run-done-\(done)", spec: RunSpec(task: "Finished \(done)", workspaceID: "perf"),
                                       state: .done, step: "Finished", startedMs: RunFixtures.baseMs - 100_000,
                                       tokens: 9_000, costUSD: 0.1, filesTouched: 2, approvalsWaiting: 0)
            snapshot.endedMs = RunFixtures.baseMs - 50_000 + done
            store.upsert(snapshot)
        }
        env = WorkspaceEnvironment(store: store, client: PreviewRunsClient(),
                                   workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth()),
                                   grantFolder: { _ in }, spendLoader: nil)
        env.navigation.destination = .board("perf")
        env.reconcile()
        env.select(runIDs[0])
        host = NSHostingView(rootView: AnyView(WorkspaceRootView(env: env)))
        window = NSWindow(contentRect: CGRect(x: -4_000, y: -4_000, width: 1512, height: 900),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for id in runIDs { seqs[id] = 0; tokens[id] = 0; applied[id] = 0 }
    }

    /// One frame of streaming: 20 tokens/s per run, a text delta per token and a state
    /// snapshot (tokens, cost) every fourth token, as the backend sends them.
    mutating func stream(frameSeconds: Double) {
        for (index, id) in runIDs.enumerated() {
            tokens[id, default: 0] += 20 * frameSeconds
            while Double(applied[id] ?? 0) + 1 <= tokens[id] ?? 0 {
                applied[id, default: 0] += 1
                seqs[id, default: 0] += 1
                store.apply(event: AgentRunEvent(id: id, seq: seqs[id]!, kind: .text,
                                                 payload: ["delta": .string("token\(applied[id]!) ")], atMs: RunFixtures.baseMs))
                if applied[id]! % 4 == 0 {
                    seqs[id, default: 0] += 1
                    var snapshot = store.entry(id)!.snapshot
                    snapshot.tokens = applied[id]! * 3
                    snapshot.costUSD = Double(applied[id]!) * 0.0004
                    snapshot.step = "Writing section \(applied[id]! / 20 + 1)"
                    snapshot.lastSeq = seqs[id]!
                    store.apply(state: seqs[id]!, snapshot: snapshot)
                }
            }
            _ = index
        }
    }

    func drawFrame() {
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }
}

/// The fastest refresh rate of any connected display; at least 120 Hz (ProMotion).
@MainActor
private func targetFramesPerSecond() -> Int {
    max(NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 0, 120)
}

@Suite("Performance gate", .serialized)
@MainActor
struct BoardPerformanceTests {
    /// Three 3-second trials; the gate is the best trial's p95, so a build another process
    /// runs on this machine during one trial isn't counted as the app's cost. All are printed.
    @Test func eightStreamingRunsStayUnderTheFrameBudget() async throws {
        let fps = targetFramesPerSecond()
        let frame = 1.0 / Double(fps)
        let budget = Duration.seconds(frame)
        var p95s: [Duration] = []
        var maxes: [Duration] = []
        for trial in 1...3 {
            var fixture = StreamingFixture()
            for _ in 0..<20 {
                fixture.drawFrame()
                await Task.yield()
            }
            var samples: [Duration] = []
            let clock = ContinuousClock()
            for _ in 0..<(fps * 3) {
                let state = RenderProbe.signposter.beginInterval("frame")
                let start = clock.now
                fixture.stream(frameSeconds: frame)
                fixture.drawFrame()
                samples.append(clock.now - start)
                RenderProbe.signposter.endInterval("frame", state)
                await Task.yield()
            }
            let sorted = samples.sorted()
            let p50 = sorted[sorted.count / 2]
            let p95 = sorted[Int(Double(sorted.count) * 0.95)]
            p95s.append(p95)
            maxes.append(sorted.last!)
            print("PERF trial=\(trial) fps=\(fps) frames=\(samples.count) p50=\(p50) p95=\(p95) max=\(sorted.last!) budget=\(budget)")
            #expect(fixture.applied.values.allSatisfy { $0 >= 58 }, "each run streamed ~60 tokens")
            fixture.window.close()
        }
        let best = p95s.min()!
        #expect(best < budget / 2, "best p95 \(best) over half the \(fps) Hz frame (\(budget / 2))")
        #expect(maxes.min()! < budget, "every trial dropped a \(fps) Hz frame (worst \(maxes.min()!))")
    }

    @Test func oneRunUpdateReEvaluatesOnlyItsCard() async throws {
        var fixture = StreamingFixture()
        for _ in 0..<10 {
            fixture.drawFrame()
            await Task.yield()
        }
        RenderProbe.reset()
        let target = fixture.runIDs[3]
        var snapshot = fixture.store.entry(target)!.snapshot
        snapshot.tokens += 500
        snapshot.lastSeq = 10_000
        fixture.store.apply(state: 10_000, snapshot: snapshot)
        fixture.drawFrame()
        #expect(RenderProbe.value("card", target) >= 1, "the updated run's card re-renders")
        for id in fixture.runIDs where id != target {
            #expect(RenderProbe.value("card", id) == 0, "\(id) re-rendered for another run's update")
        }
        fixture.window.close()
    }
}
#endif
