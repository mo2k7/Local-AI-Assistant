#if os(macOS)
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
final class FakeSkillSource: SkillRowSource {
    var skills: [SkillRow]
    var fail = false
    private(set) var calls: [String] = []
    struct Boom: Error {}
    init(_ skills: [SkillRow]) { self.skills = skills }
    func setEnabled(_ key: String, workspaceID: String, _ on: Bool) async throws {
        calls.append("\(key) \(workspaceID) \(on)")
        if fail { throw Boom() }
    }
}

private func skill(_ key: String, _ description: String, enabledIn: Set<String> = [], lastUsed: Int? = nil,
                   status: String = "enabled") -> SkillRow {
    SkillRow(id: key, name: key, description: description, scope: "global", modes: ["code"], status: status,
             enabledIn: enabledIn, uses: 3, lastUsedMs: lastUsed, hasScripts: false)
}

@Suite("Mission, skills and history")
@MainActor
struct MissionSkillsHistoryTests {
    @Test func skillSearchMatchesNameAndDescription() {
        let model = SkillsShelfModel(source: FakeSkillSource([skill("csv-tools", "Read and fix CSV files"),
                                                              skill("python-testing", "Run pytest well")]))
        model.query = "pytest"
        #expect(model.filtered.map(\.id) == ["python-testing"])
        model.query = "CSV"
        #expect(model.filtered.map(\.id) == ["csv-tools"])
        model.query = ""
        #expect(model.filtered.count == 2)
    }

    @Test func toggleFlipsEnabledForWorkspaceOnly() async {
        let source = FakeSkillSource([skill("csv-tools", "", enabledIn: ["general"])])
        let model = SkillsShelfModel(source: source)
        await model.toggle("csv-tools", workspaceID: "ledger-app")
        #expect(source.calls == ["csv-tools ledger-app true"])
        #expect(model.rows.first?.enabledIn == ["general", "ledger-app"])
    }

    @Test func failedToggleReverts() async {
        let source = FakeSkillSource([skill("csv-tools", "")])
        source.fail = true
        let model = SkillsShelfModel(source: source)
        await model.toggle("csv-tools", workspaceID: "ledger-app")
        #expect(model.rows.first?.enabledIn == [])
        #expect(model.lastError == "Couldn't change csv-tools. Try again.")
    }

    @Test func unreviewedSkillsCannotBeEnabled() async {
        for status in ["needs_review", "denied", "invalid"] {
            let source = FakeSkillSource([skill("x", "", status: status)])
            let model = SkillsShelfModel(source: source)
            await model.toggle("x", workspaceID: "ledger-app")
            #expect(source.calls.isEmpty, "\(status)")
            #expect(model.rows.first?.enabledIn == [], "\(status)")
            #expect(SkillsShelfModel.canToggle(status) == false)
        }
        #expect(SkillsShelfModel.canToggle("enabled"))
        #expect(SkillsShelfModel.canToggle("disabled"))
    }

    @Test func failedToggleRevertsTheRightRowAfterReload() async {
        let source = FakeSkillSource([skill("a", ""), skill("b", "")])
        source.fail = true
        let model = SkillsShelfModel(source: source)
        let pending = Task { await model.toggle("b", workspaceID: "w") }
        source.skills = [skill("b", ""), skill("a", "")]
        model.reload()
        await pending.value
        #expect(model.rows.first { $0.id == "b" }?.enabledIn == [])
        #expect(model.rows.first { $0.id == "a" }?.enabledIn == [])
    }

    @Test func lastUsedLabel() {
        let now = 10_000_000
        #expect(SkillsShelfModel.lastUsedLabel(nil, nowMs: now) == "Never used")
        #expect(SkillsShelfModel.lastUsedLabel(now - 30_000, nowMs: now) == "Used just now")
        #expect(SkillsShelfModel.lastUsedLabel(now - 60_000, nowMs: now) == "Used 1 minute ago")
        #expect(SkillsShelfModel.lastUsedLabel(now - 7_200_000, nowMs: now) == "Used 2 hours ago")
        #expect(SkillsShelfModel.lastUsedLabel(now - 3 * 86_400_000, nowMs: now) == "Used 3 days ago")
        #expect(SkillsShelfModel.statusTitle("needs_review") == "Needs Review")
        #expect(SkillsShelfModel.statusTitle("enabled") == nil)
    }

    @Test func missionOrderPutsNeedsYouFirstAcrossWorkspaces() {
        let store = RunStore()
        func add(_ id: String, _ ws: String, _ state: RunState, _ start: Int) {
            store.upsert(RunSnapshot(id: id, spec: RunSpec(task: id, workspaceID: ws), state: state, step: "",
                                     startedMs: start, tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0))
        }
        add("w1", "a", .working, 5); add("n1", "b", .needsYou, 9); add("q1", "a", .queued, 2); add("w0", "b", .working, 3)
        #expect(BoardIndex(store: store).missionOrder == ["n1", "w0", "w1", "q1"])
    }

    @Test func totalsRefreshPublishesOnlyChanges() {
        let store = RunFixtures.demoStore()
        let totals = MissionTotalsModel()
        totals.refresh(store: store)
        #expect(totals.tally.live == 7)
        #expect(totals.tally.needsYou == 2)
        let revision = totals.revision
        totals.refresh(store: store)
        #expect(totals.revision == revision)
    }

    @Test func viewsRender() throws {
        let store = RunFixtures.demoStore()
        let index = BoardIndex(store: store)
        let navigation = WorkspaceNavigation(steering: SteeringController(sender: PreviewSteerSender()))
        let totals = MissionTotalsModel()
        totals.refresh(store: store)
        let skills = SkillsShelfModel(source: FakeSkillSource([skill("csv-tools", "Read and fix CSV files", enabledIn: ["ledger-app"],
                                                                     lastUsed: RunFixtures.baseMs),
                                                               skill("deploy-notes", "Write release notes", status: "needs_review")]))
        let views: [(String, AnyView)] = [
            ("mission", AnyView(MissionControlView(index: index, store: store, totals: totals,
                                                   spend: SpendInfo(spentUSD: 1.35, limitUSD: nil, blocked: false),
                                                   workspaceName: { $0 }, navigation: navigation, onStop: { _ in }))),
            ("skills", AnyView(SkillsLibraryView(model: skills, workspaceID: "ledger-app", workspaceName: "Ledger App",
                                                 engineAvailable: true, actions: SkillsActions()))),
            ("history", AnyView(WorkspaceHistoryView(workspaceID: "general", index: BoardIndex(store: store), store: store,
                                                     legacySessions: [SessionListItem(sessionId: "s1", title: "Plan the trip",
                                                                                      memoryMode: .on, updatedAt: 0, status: "")],
                                                     onOpenRun: { _ in }, onContinueSession: { _ in }))),
        ]
        for (name, view) in views {
            let shots = WorkspaceRender.allModes(view.frame(width: 900, height: 600), name: name)
            let light = try #require(shots.light, "\(name)")
            let dark = try #require(shots.dark, "\(name)")
            #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light), "\(name)")
        }
    }
}
#endif
