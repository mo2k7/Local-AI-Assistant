#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// Every screen in live states, batch 2: surfaces outside the desktop window's destinations
/// (same checks as LiveStatesSmokeTests: not blank, calm when idle, within budget while live
/// data updates, light and dark).
@MainActor
private final class SmokeApprovingAuthenticator: ApprovalOwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func cancel() {}
}

/// A screen and its live data. `tick` (if any) advances the live data by one 60 Hz frame.
@MainActor
final class SmokeScreenFixture {
    let view: AnyView
    let tick: (() -> Void)?
    init(_ view: some View, tick: (() -> Void)? = nil) {
        self.view = AnyView(view)
        self.tick = tick
    }
}

struct SmokeScreen: Sendable, CustomStringConvertible {
    let name: String
    let size: CGSize
    /// Read on screen (case-insensitive substrings) with visible contrast.
    let labels: [String]
    var minReadable = 4
    var knownIdle: String?
    let make: @MainActor @Sendable () -> SmokeScreenFixture
    var description: String { name }
}

private let helperA = "run-" + String(repeating: "a", count: 32)
private let helperB = "run-" + String(repeating: "b", count: 32)

@MainActor
private func helperSnapshot(_ id: String, _ state: RunState, step: String) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: "Read the Q3 filings", workspaceID: "general"), state: state, step: step,
                startedMs: 1, tokens: 900, costUSD: 0.02, filesTouched: 0, approvalsWaiting: 0)
}

@MainActor
private func delegationTimeline() -> SmokeScreenFixture {
    // Session 3's live state: two delegate steps done with live agent cards, a collect step
    // running with its "1 working, 1 done" line (as DelegationTimelineTests builds it).
    let store = RunStore()
    store.upsert(helperSnapshot(helperA, .working, step: "Reading 10-Q"))
    var done = helperSnapshot(helperB, .done, step: "Done")
    done.endedMs = 5_000
    store.upsert(done)
    func delegate(_ id: String, _ task: String) -> TimelineToolNode {
        let call = ToolCall(name: "delegate", arguments: ["task": .string(task), "run_id": .string(id)],
                            status: .success, result: "Started agent: \(task)")
        return TimelineToolNode(call: call, presentation: .describe(call), status: .done, startedAt: nil,
                                duration: 1.2, liveDetail: "")
    }
    let collectCall = ToolCall(name: "collect", arguments: ["ids": .array([.string(helperA), .string(helperB)])],
                               status: .executing)
    let collect = TimelineToolNode(call: collectCall, presentation: .describe(collectCall), status: .running,
                                   startedAt: Date(), duration: nil, liveDetail: "")
    let view = ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            TimelineToolContent(node: delegate(helperA, "Read the Q3 filings"), stepIndex: 1)
            TimelineToolContent(node: delegate(helperB, "Summarize the board deck"), stepIndex: 2)
            TimelineToolContent(node: collect, stepIndex: 3)
        }
        .padding(16)
    }
    .environment(\.delegatedAgentStore, store)
    var tokens = 900
    return SmokeScreenFixture(view) {
        tokens += 20
        if var snapshot = store.entry(helperA)?.snapshot {
            snapshot.tokens = tokens
            snapshot.costUSD = Double(tokens) * 0.00002
            snapshot.step = "Reading page \(tokens / 100)"
            store.upsert(snapshot)
        }
    }
}

@MainActor
private func settings(_ pane: SettingsPane) -> SmokeScreenFixture {
    let store = RedesignFixtures.permissionStore()
    Task { await store.refresh() }
    return SmokeScreenFixture(SettingsWindowView(
        appState: .shared, permissions: store,
        toolModel: ToolPermissionsModel(store: store, gate: TouchIDGateModel(authenticator: SmokeApprovingAuthenticator())),
        capabilities: .inMemory, deepLink: .constant(nil), initialPane: pane))
}

@MainActor
private func palette(_ state: PalettePreviewState, busy: Bool) -> SmokeScreenFixture {
    // The palette over the panel with its preview card beside it (T03 1b), live (not the
    // previews' static snapshot), on the prototype's demo catalog.
    let cardSpace = PaletteMetrics.cardGap + PaletteMetrics.cardWidth
    return SmokeScreenFixture(
        PaletteOverlay(model: state.model(busy: busy), catalog: PaletteFixtures.catalog(busy: busy),
                       previewPresentation: .inline(.right))
            .frame(width: PalettePreviewPanel.panelSize.width, height: PalettePreviewPanel.panelSize.height)
            .background(Theme.panelBackground)
            .padding(.trailing, cardSpace)
            .padding(24))
}

@Suite("Every screen in live states (batch 2)", .serialized)
@MainActor
struct LiveScreensSmokeTests {
    nonisolated static let screens: [SmokeScreen] = [
        SmokeScreen(name: "Chat timeline with helpers", size: CGSize(width: 620, height: 520),
                    labels: ["Read the Q3 filings"], make: { delegationTimeline() }),
        SmokeScreen(name: "Palette · idle", size: CGSize(width: 860, height: 740),
                    labels: ["Summarize This Page", "Read My Screen"], minReadable: 8,
                    make: { palette(.default, busy: false) }),
        SmokeScreen(name: "Palette · while a task runs", size: CGSize(width: 860, height: 740),
                    labels: ["Stop Task", "Pause After This Step"], minReadable: 8,
                    make: { palette(.default, busy: true) }),
        SmokeScreen(name: "Palette · a sentence", size: CGSize(width: 860, height: 740),
                    labels: ["tax return"], minReadable: 4,
                    make: { palette(.sentence, busy: false) }),
    ] + SettingsPane.allCases.map { pane in
        SmokeScreen(name: "Settings · \(pane.rawValue)", size: CGSize(width: 980, height: 660),
                    labels: [pane.title], minReadable: 8, make: { settings(pane) })
    }

    @Test(arguments: screens, [ColorScheme.light, .dark])
    func isLiveCalmAndWithinBudget(_ screen: SmokeScreen, _ scheme: ColorScheme) async {
        let fixture = screen.make()
        let smoke = SmokeHost(fixture.view, size: screen.size, scheme: scheme)
        defer { smoke.close() }
        await smoke.settle(1.0)

        // (a) Not blank.
        let ink = smoke.inkRatio() ?? 0
        let read = smoke.readText()
        let found = screen.labels.map { label in (label, read.first { $0.string.localizedCaseInsensitiveContains(label) }) }
        let missing = found.filter { $0.1 == nil }.map { $0.0 }
        let faint = found.compactMap { label, text in
            text.flatMap { $0.contrast < LiveStatesSmokeTests.minContrast ? "\(label) \(String(format: "%.1f", $0.contrast)):1" : nil }
        }
        print("SMOKE2 \(screen.name) \(scheme): ink=\(String(format: "%.3f", ink)) readable=\(read.count) missing=\(missing) faint=\(faint) read=\(read.prefix(16).map { $0.string })")
        #expect(ink >= LiveStatesSmokeTests.minInk, "\(screen.name) (\(scheme)) is blank: ink \(ink)")
        #expect(read.count >= screen.minReadable, "\(screen.name) (\(scheme)) shows \(read.count) readable strings")
        #expect(missing.isEmpty, "\(screen.name) (\(scheme)) doesn't show \(missing); read: \(read.prefix(30).map { $0.string })")
        #expect(faint.isEmpty, "\(screen.name) (\(scheme)) labels drawn invisibly: \(faint)")

        // (b) Calm when idle.
        let idle = await smoke.idle(2)
        print("SMOKE2 \(screen.name) \(scheme): idle layouts=\(idle.layouts) cpu=\(String(format: "%.0f", idle.cpuMs))ms")
        let calm = {
            #expect(idle.layouts <= LiveStatesSmokeTests.idleLayoutLimit,
                    "\(screen.name) (\(scheme)) laid out \(idle.layouts)× in 2 s idle (layout loop)")
            if LiveStatesSmokeTests.timing {  // main-thread CPU only when run alone (as batch 1)
                #expect(idle.cpuMs <= LiveStatesSmokeTests.idleCPULimitMs,
                        "\(screen.name) (\(scheme)) used \(Int(idle.cpuMs)) ms of main-thread CPU in 2 s idle")
            }
        }
        if let known = screen.knownIdle { withKnownIssue(Comment(rawValue: known)) { calm() } } else { calm() }

        // (c) Within budget while its live data updates (timed only when run alone).
        guard let tick = fixture.tick, LiveStatesSmokeTests.timing else { return }
        var frames: [Double] = []
        for _ in 0..<120 {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            tick()
            smoke.host.layoutSubtreeIfNeeded()
            smoke.host.displayIfNeeded()
            frames.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000)
            try? await Task.sleep(for: .milliseconds(16))
        }
        let sorted = frames.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], worst = sorted.last ?? 0
        print("SMOKE2 \(screen.name) \(scheme): frames p95=\(String(format: "%.1f", p95))ms max=\(String(format: "%.1f", worst))ms")
        #expect(p95 <= LiveStatesSmokeTests.frameP95LimitMs, "\(screen.name) (\(scheme)) p95 \(p95) ms per frame")
        #expect(worst <= LiveStatesSmokeTests.frameMaxLimitMs, "\(screen.name) (\(scheme)) worst frame \(worst) ms")
    }
}
#endif
