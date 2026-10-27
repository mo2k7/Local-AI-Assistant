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

import Foundation
import Observation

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
    let layout: LocalLayoutProvider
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

    @ObservationIgnored let client: RunsClient
    @ObservationIgnored let sender: RunsSteeringSender
    @ObservationIgnored private let grantFolder: @MainActor (String) async throws -> Void
    @ObservationIgnored private let spendLoader: (@MainActor () async throws -> SpendInfo)?

    init(store: RunStore, client: RunsClient, workspaces: WorkspaceStore,
         skillSource: SkillRowSource? = nil,
         grantFolder: @escaping @MainActor (String) async throws -> Void,
         spendLoader: (@MainActor () async throws -> SpendInfo)?) {
        self.store = store
        self.client = client
        self.workspaces = workspaces
        self.grantFolder = grantFolder
        self.spendLoader = spendLoader
        self.index = BoardIndex(store: store)
        self.layout = LocalLayoutProvider()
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

    /// Probes `run.*`, then loads every run and subscribes the live ones.
    func connect() async {
        await availability.probe { _ = try await client.listRuns() }
        guard availability.isAvailable else { return }
        await load()
    }

    func load() async {
        guard let runs = try? await client.listRuns() else { return }
        for snapshot in runs { store.upsert(snapshot) }
        for snapshot in runs where !snapshot.state.isTerminal {
            let fromSeq = store.entry(snapshot.id)?.lastSeq ?? 0
            _ = try? await client.subscribeRun(snapshot.id, fromSeq: fromSeq)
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

    func refreshSpend() async {
        guard let spendLoader, let loaded = try? await spendLoader() else { return }
        if loaded != spend { spend = loaded }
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
