//
//  WorkspaceEnvironment.swift
//  AIAgentUI
//
//  Session 4. The workspace window's composition root: Session 1's run store and client,
//  the board index, workspaces, navigation and steering, the layout provider, Inbox,
//  Mission Control totals, the Skills library and today's spend, plus the actions the views
//  call (stop, answer, rewind, retry, open, start, continue, add a workspace).
//
//  Engines not on main yet enter through seams: skills (Session 2) through `SkillRowSource`,
//  per-workspace access enforcement (Session 5) through `WorkspaceStore` only.
//

import Combine
import Foundation
import Observation

/// Runs the owner is comparing: two runs, or a Best-of-N group's variants.
struct RunReview: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let group: BestOfGroup?
    let comparisons: [RunComparison]

    static func == (lhs: RunReview, rhs: RunReview) -> Bool { lhs.id == rhs.id }
}

/// Whether the backend speaks `run.*`; until it does the window keeps the single-task view.
@MainActor
@Observable
final class RunsAvailability {
    private(set) var isAvailable = false
    private(set) var hasProbed = false

    func probe(_ list: () async throws -> Void) async {
        do {
            try await list()
            isAvailable = true
        } catch {
            isAvailable = false
        }
        hasProbed = true
    }
}

@MainActor
@Observable
final class WorkspaceEnvironment {
    static let addFolderFailed = "Couldn't add that folder. Nothing changed."

    let store: RunStore
    let index: BoardIndex
    let workspaces: WorkspaceStore
    let steering: SteeringController
    let navigation: WorkspaceNavigation
    let layout: any RunLayoutProviding
    let inbox = InboxListModel()
    let totals = MissionTotalsModel()
    let skills: SkillsShelfModel
    let availability = RunsAvailability()
    let skillsEngineAvailable: Bool

    var spend: SpendInfo = .none
    var newRunDraft = NewRunDraft()
    var isNewRunSheetPresented = false
    var toast: String?
    var legacySessions: [SessionListItem] = []
    /// The live `tool.confirm` path for approval cards (nil in previews).
    @ObservationIgnored var approvalResponder: (any ApprovalResponding)?

    /// Re-probes `run.*` whenever the backend connects (set by the live composition).
    @ObservationIgnored var connectionWatch: AnyCancellable?
    @ObservationIgnored let client: RunsClient
    @ObservationIgnored let sender: RunsSteeringSender
    @ObservationIgnored private let grantFolder: @MainActor (String) async throws -> Void
    /// Session 3's mission client (spend, layouts, Best-of-N, compare, report); nil in previews.
    @ObservationIgnored let mission: MissionClient?

    private(set) var spendStatus: SpendStatus?
    private(set) var bestOfGroups: [BestOfGroup] = []
    /// A comparison the owner opened (two runs, or a Best-of-N group's variants).
    var review: RunReview?

    init(store: RunStore, client: RunsClient, workspaces: WorkspaceStore,
         skillSource: SkillRowSource? = nil,
         grantFolder: @escaping @MainActor (String) async throws -> Void,
         mission: MissionClient? = nil) {
        self.store = store
        self.client = client
        self.workspaces = workspaces
        self.grantFolder = grantFolder
        self.mission = mission
        self.index = BoardIndex(store: store)
        self.layout = mission.map { MissionLayoutProvider(client: $0) } ?? LocalLayoutProvider()
        self.skills = SkillsShelfModel(source: skillSource ?? EmptySkillSource())
        self.skillsEngineAvailable = skillSource != nil
        let sender = RunsSteeringSender(client: client, store: store, currentWorkspace: { Workspace.generalID })
        self.sender = sender
        self.steering = SteeringController(sender: sender)
        self.navigation = WorkspaceNavigation(steering: steering)
        sender.currentWorkspace = { [weak self] in self?.currentWorkspaceID ?? Workspace.generalID }
        steering.workspaceName = workspaceName(Workspace.generalID)
    }

    // MARK: Where the owner is

    var currentWorkspaceID: String {
        switch navigation.destination {
        case .board(let id), .history(let id): return id
        default: return workspaces.selectedID
        }
    }

    func workspaceName(_ id: String) -> String {
        workspaces.workspace(id)?.name ?? id
    }

    // MARK: Sync

    /// Live runs this connection subscribed to (subscriptions end with the connection).
    @ObservationIgnored private var subscribed: Set<RunID> = []

    /// Probes `run.*`, then loads every run and subscribes the live ones.
    func connect() async {
        subscribed.removeAll()
        await availability.probe { _ = try await client.listRuns() }
        guard availability.isAvailable else { return }
        await sync()
    }

    func load() async { await sync() }

    /// Lists runs and subscribes each live one once, so runs started elsewhere (routines,
    /// background runs, another window) appear and stream.
    func sync() async {
        guard let runs = try? await client.listRuns() else { return }
        for snapshot in runs { store.upsert(snapshot) }
        for snapshot in runs where !snapshot.state.isTerminal && !subscribed.contains(snapshot.id) {
            subscribed.insert(snapshot.id)
            _ = try? await client.subscribeRun(snapshot.id, fromSeq: store.entry(snapshot.id)?.lastSeq ?? 0)
        }
        index.rebuild()
        reconcile()
    }

    /// Numbering, selection, the steer target's liveness and the Inbox, after any change
    /// of a run's column.
    func reconcile() {
        navigation.reconcile(liveIDs: index.liveIDs, existing: Set(index.allIDs))
        if let target = steering.target, let entry = store.entry(target.id) {
            let fresh = RunPresentation.targetInfo(entry.snapshot)
            if fresh != target { steering.select(fresh) }
        }
        steering.workspaceName = workspaceName(currentWorkspaceID)
        inbox.update(RunInboxSource.rows(store: store))
    }

    /// Opening a finished run's events (its timeline) needs a subscription replay.
    func ensureEvents(_ id: RunID) async {
        guard let entry = store.entry(id), entry.events.isEmpty else { return }
        _ = try? await client.subscribeRun(id, fromSeq: 0)
    }

    var bestOfAvailable: Bool { mission != nil }

    func refreshSpend() async {
        guard let mission, let status = try? await mission.spendStatus() else { return }
        apply(status)
    }

    private func apply(_ status: SpendStatus) {
        spendStatus = status
        let next = SpendInfo(spentUSD: status.spentUSD, limitUSD: status.limitUSD, blocked: status.blocked)
        if next != spend { spend = next }
    }

    /// Lowering applies at once; raising or removing the limit asks for Touch ID first.
    func setSpendLimit(_ usd: Double?) async {
        guard let mission else { return }
        if spendStatus == nil { await refreshSpend() }
        guard let current = spendStatus else { toast = "Spend isn't available right now."; return }
        do {
            apply(try await mission.setSpendLimit(usd, current: current))
            toast = usd.map { String(format: "Daily limit set to $%.2f.", $0) } ?? "Daily limit removed."
        } catch {
            toast = "Nothing changed. The limit stays as it was."
        }
    }

    /// Session 3's pushed notifications.
    func receiveMission(_ note: MissionNotification) {
        switch note {
        case .layout(let layout):
            (self.layout as? MissionLayoutProvider)?.apply(layout)
        case .changed(_, _, let change):
            let next = SpendInfo(spentUSD: change.spentUSD, limitUSD: change.limitUSD, blocked: change.blocked)
            if next != spend { spend = next }
        }
    }

    func refreshBestOf() async {
        guard let mission, let groups = try? await mission.bestOfList() else { return }
        if groups != bestOfGroups { bestOfGroups = groups }
    }

    func chooseVariant(group: String, run: RunID) async {
        guard let mission else { return }
        await perform {
            _ = try await mission.bestOfChoose(group, run: run)
            self.toast = "Kept that version. The others were stopped."
        }
        await refreshBestOf()
    }

    func cancelBestOf(_ group: String) async {
        guard let mission else { return }
        await perform { _ = try await mission.bestOfCancel(group) }
        await refreshBestOf()
    }

    func reviewBestOf(_ group: BestOfGroup) async {
        guard let mission else { return }
        await perform { self.review = RunReview(title: group.task, group: group, comparisons: try await mission.bestOfCompare(group.groupID)) }
    }

    func compare(_ a: RunID, with b: RunID) async {
        guard let mission else { return }
        await perform { self.review = RunReview(title: "Compare Runs", group: nil, comparisons: [try await mission.compare(a, b)]) }
    }

    func report(_ run: RunID) async -> RunReportDocument? {
        guard let mission else { return nil }
        do { return try await mission.report(run) } catch {
            toast = "The report isn't available for this run."
            return nil
        }
    }

    // MARK: Actions

    func stop(_ id: RunID) async {
        await perform { if let snapshot = try? await self.client.stopRun(id) { self.store.upsert(snapshot) } }
    }

    func answer(_ id: RunID, questionID: String, choice: String) async {
        await perform { try await self.client.answerRun(id, questionID: questionID, choice: choice) }
    }

    func rewind(_ id: RunID, checkpoint: String) async {
        await perform {
            let result = try await self.client.rewindRun(id, checkpoint: checkpoint)
            self.store.upsert(result.run)
            self.toast = result.undone == 1 ? "Rewound: 1 file change put back." : "Rewound: \(result.undone) file changes put back."
        }
    }

    /// A legacy `request_permission` note: `tool.confirm` by approval id (Session 1).
    func confirm(approvalID: String, approved: Bool) async {
        await perform { try await self.client.confirmRunApproval(approvalID, approved: approved) }
    }

    func unpin(_ id: RunID, ruleID: String) async {
        await perform { try await self.client.unpinRule(id, ruleID: ruleID) }
    }

    /// Retries a failed run with the same task in the same workspace (`retry_of`).
    func retry(_ id: RunID) async {
        guard let original = store.entry(id)?.snapshot.spec else { return }
        var spec = RunSpec(task: original.task, workspaceID: original.workspaceID, mode: original.mode)
        spec.skills = original.skills
        spec.skillMode = original.skillMode
        spec.budget = original.budget
        spec.retryOf = id
        await perform { _ = try await self.sender.start(spec) }
    }

    func openRun(_ id: RunID) {
        guard let entry = store.entry(id) else { return }
        let workspace = entry.snapshot.spec.workspaceID
        navigation.destination = .board(workspace)
        navigation.selectRun(id, workspaceID: workspace, info: RunPresentation.targetInfo(entry.snapshot))
        Task { await ensureEvents(id) }
    }

    func select(_ id: RunID) {
        guard let entry = store.entry(id) else { return }
        navigation.selectRun(id, workspaceID: entry.snapshot.spec.workspaceID, info: RunPresentation.targetInfo(entry.snapshot))
        Task { await ensureEvents(id) }
    }

    func commandNumber(_ number: Int) {
        navigation.commandNumber(number) { id in
            guard let entry = self.store.entry(id) else { return nil }
            return (workspaceID: entry.snapshot.spec.workspaceID, info: RunPresentation.targetInfo(entry.snapshot))
        }
    }

    func startNewRun(_ draft: NewRunDraft) async {
        guard draft.validate() == nil else { return }
        isNewRunSheetPresented = false
        if draft.bestOf > 1, let mission {
            let spec = draft.spec(workspaceID: currentWorkspaceID)
            await perform {
                let group = try await mission.bestOfStart(task: spec.task, n: draft.bestOf, workspaceID: spec.workspaceID,
                                                          mode: spec.mode, deepThink: spec.deepThink)
                self.toast = "Started \(group.variants.count) versions. Compare them in Mission Control."
                self.newRunDraft = NewRunDraft()
                await self.load()
            }
            await refreshBestOf()
            return
        }
        await perform {
            _ = try await self.sender.start(draft.spec(workspaceID: self.currentWorkspaceID))
            self.newRunDraft = NewRunDraft()
        }
    }

    func continueSession(_ sessionID: String, title: String) async {
        await perform { _ = try await self.sender.startFollowUp(ofSession: sessionID, task: "Continue: \(title)") }
    }

    /// Grants the folder (owner auth happens in `grantFolder`), then adds its workspace.
    func addWorkspace(folder path: String) async -> Workspace? {
        do {
            try await grantFolder(path)
        } catch {
            toast = Self.addFolderFailed
            return nil
        }
        let workspace = workspaces.addFolder(path)
        navigation.destination = .board(workspace.id)
        reconcile()
        return workspace
    }

    func setMode(_ mode: WorkspaceAccessMode) async {
        let id = currentWorkspaceID
        let changed = await workspaces.setMode(mode, for: id)
        if !changed { toast = "Nothing changed. Touch ID didn’t go through." }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) async {
        do { try await work() } catch { toast = "That didn't go through. Try again." }
    }
}
