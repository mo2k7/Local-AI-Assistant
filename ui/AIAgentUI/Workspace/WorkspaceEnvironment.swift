//
//  WorkspaceEnvironment.swift
//  AIAgentUI
//
//  Session 4. The workspace window's composition root: Session 1's run store and client,
//  the board index, workspaces, navigation and steering, the layout provider, Inbox,
//  Mission Control totals, the Skills library and today's spend, plus the actions the views
//  call (stop, answer, rewind, retry, open, start, continue, add a workspace).
//
//  Session 2's engines bind here: `inbox.*` feeds the Inbox (`InboxFeed`), `skill.*` the
//  Skills library (`LibrarySkillSource`), `run.background` New Run's switch and Move to
//  Background. Session 5's `access.*` enforces each workspace's mode for its runs: the pill
//  reads and sets it through `AccessModesModel`, and `WorkspaceStore` mirrors it.
//

import Combine
import Foundation
#if os(macOS)
import AppKit
#endif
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
    /// Session 2's `inbox.*` / `skill.*` / `run.background` answered on this connection.
    private(set) var skillsInboxAvailable = false
    var skillsEngineAvailable: Bool { skillsInboxAvailable }

    var spend: SpendInfo = .none
    var newRunDraft = NewRunDraft()
    var isNewRunSheetPresented = false {
        didSet { if !isNewRunSheetPresented { newRunStartError = nil } }
    }
    private(set) var isStartingRun = false
    private(set) var newRunStartError: String?
    var toast: String?
    var legacySessions: [SessionListItem] = []
    /// Session 6: the Usage page (its client is set by the live composition).
    var usage = UsagePageModel(client: nil)
    /// The live `tool.confirm` path for approval cards (nil in previews).
    @ObservationIgnored var approvalResponder: (any ApprovalResponding)?

    /// Re-probes `run.*` whenever the backend connects (set by the live composition).
    @ObservationIgnored var connectionWatch: AnyCancellable?
    @ObservationIgnored let client: RunsClient
    @ObservationIgnored let sender: RunsSteeringSender
    @ObservationIgnored private let grantFolder: @MainActor (String) async throws -> Void
    /// Session 3's mission client (spend, layouts, Best-of-N, compare, report); nil in previews.
    @ObservationIgnored let mission: MissionClient?
    /// Session 2's wire, its Inbox (reloaded on `inbox` hints) and its skills library; nil in previews.
    @ObservationIgnored let skillsInbox: SkillsInboxTransport?
    @ObservationIgnored let inboxFeed: InboxModel?
    @ObservationIgnored let skillsLibrary: SkillsLibraryModel?
    @ObservationIgnored private var backendItems: [InboxItemWire] = []
    @ObservationIgnored private var inboxWatch: AnyCancellable?
    /// Session 5's access modes (nil without the engine: the pill keeps the local mode).
    @ObservationIgnored let access: AccessModesModel?
    /// Projects (Session 4): the owner's projects (nil in previews; the window's workspaces stand in).
    @ObservationIgnored let projects: ProjectsModel?
    /// Chats hidden while their delete waits behind Undo.
    private(set) var hiddenChats: Set<String> = []
    /// The action Undo reverses (deletes wait until it passes; nothing is lost before).
    private(set) var undo: WorkspaceUndo?
    @ObservationIgnored var undoDelay: Duration = .seconds(8)
    @ObservationIgnored private var pendingUndo: PendingUndo?
    /// The window's undo manager (WorkspaceRootView sets it): the window's Undo is also Edit › Undo (⌘Z).
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Tells VoiceOver about the Undo toast (the button alone disappears after 8 s).
    @ObservationIgnored var announce: @MainActor (String) -> Void = { text in
        #if os(macOS)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        #endif
    }
    @ObservationIgnored private var pendingTask: Task<Void, Never>?
    @ObservationIgnored let pendingDeletes: PendingDeletePersisting?
    /// The folder grant's Touch ID, bound to the one add that follows it (same folder, same project).
    @ObservationIgnored let folderApproval: OneShotOwnerApproval?

    private(set) var spendStatus: SpendStatus?
    private(set) var bestOfGroups: [BestOfGroup] = []
    /// A comparison the owner opened (two runs, or a Best-of-N group's variants).
    var review: RunReview?
    /// Session 3, landing 2: the chosen version's exact changes, waiting for Land (Touch ID).
    var landReview: LandReview?

    init(store: RunStore, client: RunsClient, workspaces: WorkspaceStore,
         skillSource: SkillRowSource? = nil,
         grantFolder: @escaping @MainActor (String) async throws -> Void,
         mission: MissionClient? = nil,
         skillsInbox: SkillsInboxTransport? = nil, inboxFeed: InboxModel? = nil,
         skillsLibrary: SkillsLibraryModel? = nil,
         access: AccessModesModel? = nil,
         projects: ProjectsModel? = nil,
         pendingDeletes: PendingDeletePersisting? = nil,
         folderApproval: OneShotOwnerApproval? = nil) {
        self.store = store
        self.client = client
        self.workspaces = workspaces
        self.grantFolder = grantFolder
        self.mission = mission
        self.skillsInbox = skillsInbox
        self.inboxFeed = inboxFeed
        self.skillsLibrary = skillsLibrary
        self.access = access
        self.projects = projects
        self.pendingDeletes = pendingDeletes
        self.folderApproval = folderApproval
        self.index = BoardIndex(store: store)
        // The store resumes, rewinds and subscribes through the same client (Session 1).
        if store.client == nil { store.client = client }
        self.layout = mission.map { MissionLayoutProvider(client: $0) } ?? LocalLayoutProvider()
        var library: LibrarySkillSource?
        if skillSource == nil, let skillsLibrary, let skillsInbox {
            library = LibrarySkillSource(library: skillsLibrary, transport: skillsInbox,
                                         workspaceIDs: { workspaces.workspaces.map(\.id) })
        }
        let shelf = SkillsShelfModel(source: skillSource ?? library ?? EmptySkillSource())
        self.skills = shelf
        library?.onChange = { [weak shelf] in shelf?.reload() }
        let sender = RunsSteeringSender(client: client, store: store, currentWorkspace: { Workspace.generalID })
        self.sender = sender
        self.steering = SteeringController(sender: sender)
        self.navigation = WorkspaceNavigation(steering: steering)
        navigation.onSelectRun = { [weak self] id in
            guard let self, store.entry(id)?.snapshot.state.isTerminal == true else { return }
            subscribeIfNeeded(id)
        }
        sender.currentWorkspace = { [weak self] in self?.currentWorkspaceID ?? Workspace.generalID }
        steering.workspaceName = workspaceName(Workspace.generalID)
        // `@Published` sends the new list before it's stored, on the main actor that set it.
        inboxWatch = inboxFeed?.$items.dropFirst().sink { [weak self] items in
            MainActor.assumeIsolated {
                self?.backendItems = items
                self?.refreshInbox()
            }
        }
    }

    // MARK: Where the owner is

    var currentWorkspaceID: String {
        switch navigation.destination {
        case .board(let id), .history(let id), .project(let id): return id
        case .allChats(let id?): return id
        case .chat(let session):
            let workspace = chatProjects.workspace(for: session)
            return workspace == AgentWorkspace.general ? Workspace.generalID : workspace
        default: return workspaces.selectedID
        }
    }

    func workspaceName(_ id: String) -> String {
        workspaces.workspace(id)?.name ?? id
    }

    // MARK: Sync

    /// A live subscription ends when the run finishes. A terminal replay is complete through
    /// that snapshot's sequence. Concurrent callers share the same request, including its wait.
    private struct Subscription {
        var terminalSequence: Int?
        let token: UUID
        let request: Task<Void, Never>?
    }

    @ObservationIgnored private var subscriptions: [RunID: Subscription] = [:]

    /// RunStore already subscribed after a successful resume or a rewind of an ended run.
    private func recordEstablishedSubscription(_ id: RunID) {
        let snapshot = store.entry(id)?.snapshot
        let end = snapshot.flatMap { $0.state.isTerminal ? $0.lastSeq : nil }
        subscriptions[id] = Subscription(terminalSequence: end, token: UUID(), request: nil)
    }

    @discardableResult
    private func subscribeIfNeeded(_ id: RunID) -> Task<Void, Never>? {
        let entry = store.entry(id)
        let end: Int? = entry.flatMap { $0.snapshot.state.isTerminal ? $0.snapshot.lastSeq : nil }
        if let current = subscriptions[id], current.terminalSequence == end { return current.request }
        if let end, let entry, !entry.events.isEmpty, entry.lastSeq >= end { return nil }

        let from = entry?.lastSeq ?? 0
        let token = UUID()
        let request = Task { [weak self, client] in
            guard self?.subscriptions[id]?.token == token else { return }
            do {
                let snapshot = try await client.subscribeRun(id, fromSeq: from)
                guard let self, subscriptions[id]?.token == token else { return }
                if let known = store.entry(id) {
                    if snapshot.lastSeq > known.snapshot.lastSeq { known.update(snapshot) }
                } else {
                    store.upsert(snapshot)
                }
                if snapshot.state.isTerminal { subscriptions[id]?.terminalSequence = snapshot.lastSeq }
            } catch {
                // The next sync or selection can retry. A stale completion cannot clear a
                // newer subscription after a reconnect or resume.
                guard let self, subscriptions[id]?.token == token else { return }
                subscriptions[id] = nil
            }
        }
        subscriptions[id] = Subscription(terminalSequence: end, token: token, request: request)
        return request
    }

    /// Probes `run.*`, then loads every run and subscribes the live ones.
    func connect() async {
        subscriptions.removeAll()
        await availability.probe { _ = try await client.listRuns() }
        await connectSkillsInbox()
        await connectAccess()
        await connectProjects()
        guard availability.isAvailable else { return }
        await sync()
    }

    // MARK: Projects (Session 4)

    /// Loads the projects and makes every workspace the window knows a project once.
    private func connectProjects() async {
        guard let projects else { return }
        await projects.load()
        await projects.migrate(workspaces: workspaces.workspaces)
        // Deletes the owner made before a quit or crash (mid-Undo) are finished now, once. Either
        // way the id is forgotten: a failed retry brings the chat back and says so (it must never
        // vanish on a later launch without Undo), and a chat that's gone is dropped quietly.
        for id in pendingDeletes?.load() ?? [] where pendingUndo == nil || !hiddenChats.contains(id) {
            let deleted = await projects.deleteChat(id)
            forgetPendingDelete(id)
            if !deleted, let title = legacySessions.first(where: { $0.sessionId == id })?.title {
                toast = "Couldn\u{2019}t delete \u{201C}\(title)\u{201D}. It\u{2019}s back in the list."
            }
        }
    }

    static let maxPendingDeletes = 200

    private func rememberPendingDelete(_ id: String) {
        guard let pendingDeletes else { return }
        var ids = pendingDeletes.load()
        if !ids.contains(id) { ids.append(id) }
        if ids.count > Self.maxPendingDeletes { ids.removeFirst(ids.count - Self.maxPendingDeletes) }
        pendingDeletes.save(ids)
    }

    private func forgetPendingDelete(_ id: String) {
        guard let pendingDeletes else { return }
        pendingDeletes.save(pendingDeletes.load().filter { $0 != id })
    }

    /// The sidebar: projects with their chats, and Recents (normal chats).
    var sidebarSections: SidebarSections { sidebarSections(matching: "") }

    func sidebarSections(matching query: String) -> SidebarSections {
        let infos: [SidebarProjectInfo]
        if let projects, projects.isAvailable || !projects.projects.isEmpty {
            // Keep the last known project list on a failed reload. Falling back to local
            // workspace folders here would put trashed projects and their chats back in view.
            infos = projects.live.map { SidebarProjectInfo(id: $0.projectID, name: $0.name) }
        } else {
            infos = workspaces.workspaces.filter { $0.id != Workspace.generalID }
                .map { SidebarProjectInfo(id: $0.id, name: $0.name) }
        }
        return SidebarModel.sections(projects: infos, chats: sidebarChats, query: query)
    }

    /// Every chat the sidebar can show (a delete waiting behind Undo is hidden).
    var sidebarChats: [SidebarChat] {
        legacySessions.filter { !hiddenChats.contains($0.sessionId) }.map {
            SidebarChat(id: $0.sessionId, title: $0.title, projectID: $0.projectID, lastActivity: $0.updatedAt)
        }
    }

    func projectName(_ id: String) -> String {
        projects?.project(id)?.name ?? workspaces.workspace(id)?.name ?? id
    }

    /// A new chat in a project (or a normal chat), opened in the chat surface.
    func newChat(in projectID: String?) async {
        guard let projects else { return }
        guard let id = await projects.newChat(in: projectID) else {
            toast = projects.lastError ?? "Couldn't start a chat. Try again."
            return
        }
        chatProjects.set(id, project: projectID)
        navigation.destination = .chat(id)
    }

    func openChat(_ sessionID: String) {
        navigation.destination = .chat(sessionID)
    }

    func moveChat(_ sessionID: String, to projectID: String?) async {
        guard let projects else { return }
        if await projects.move(chat: sessionID, to: projectID) {
            chatProjects.set(sessionID, project: projectID)
            toast = projectID.map { "Moved to \(projectName($0))." } ?? "Moved to Recents."
        } else {
            toast = projects.lastError
        }
    }

    func renameChat(_ sessionID: String, to title: String) async {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let projects else { return }
        if !(await projects.renameChat(sessionID, to: cleaned)) { toast = projects.lastError }
    }

    /// The chat hides at once; it's deleted only after the Undo window passes.
    func deleteChat(_ sessionID: String, title: String) {
        guard let projects else { return }
        hiddenChats.insert(sessionID)
        rememberPendingDelete(sessionID)
        if case .chat(sessionID) = navigation.destination { navigation.destination = .board(Workspace.generalID) }
        offerUndo("Deleted \u{201C}\(title)\u{201D}.", actionName: "Delete Chat",
                  restore: { [weak self] in
                      self?.hiddenChats.remove(sessionID)
                      self?.forgetPendingDelete(sessionID)
                  },
                  commit: { [weak self] in
                      let deleted = await projects.deleteChat(sessionID)
                      guard let self else { return }
                      self.forgetPendingDelete(sessionID)
                      self.hiddenChats.remove(sessionID)
                      // It never silently vanishes: a failed delete brings the chat back.
                      if !deleted { self.toast = "Couldn\u{2019}t delete \u{201C}\(title)\u{201D}. It\u{2019}s back in the list." }
                  })
    }

    /// The project goes to the Trash at once (its chats hide with it); Undo restores it.
    func trashProject(_ id: String) async {
        guard let projects else { return }
        let name = projectName(id)
        guard await projects.trash(id) else { toast = projects.lastError; return }
        switch navigation.destination {
        case .project(id), .board(id), .history(id), .allChats(.some(id)):
            navigation.destination = .board(Workspace.generalID)
        case .chat(let sessionID):
            let owner = chatProjects.isKnown(sessionID) ? chatProjects.project(for: sessionID)
                : legacySessions.first { $0.sessionId == sessionID }?.projectID
            if owner == id { navigation.destination = .board(Workspace.generalID) }
        default:
            break
        }
        offerUndo("Moved \u{201C}\(name)\u{201D} to the Trash.", actionName: "Move Project to Trash",
                  undoWork: { await projects.restore(id) })
    }

    func undoLast() {
        guard let pending = pendingUndo else { return }
        if undoManager?.isUndoing != true { undoManager?.removeAllActions(withTarget: self) }
        pendingTask?.cancel()
        pendingUndo = nil
        undo = nil
        pending.restore?()
        if let work = pending.undoWork { pendingTask = Task { @MainActor in await work() } }
    }

    /// Tests and quit: finish whatever the Undo window is waiting on.
    func settlePendingUndo() async {
        await pendingTask?.value
    }

    /// The window closes: whatever waits behind Undo goes through now.
    func flushPendingUndo() async {
        guard let pending = pendingUndo else { return }
        undoManager?.removeAllActions(withTarget: self)
        pendingTask?.cancel()
        pendingUndo = nil
        undo = nil
        await pending.commit?()
    }

    private func offerUndo(_ message: String, actionName: String, restore: (@MainActor () -> Void)? = nil,
                           undoWork: (@MainActor () async -> Void)? = nil,
                           commit: (@MainActor () async -> Void)? = nil) {
        if let previous = pendingUndo {  // a newer action: the previous one goes through now
            pendingTask?.cancel()
            if let commit = previous.commit { Task { @MainActor in await commit() } }
        }
        undo = WorkspaceUndo(message: message)
        pendingUndo = PendingUndo(restore: restore, undoWork: undoWork, commit: commit)
        registerWindowUndo(actionName)
        announce("\(message) Undo with Command-Z.")
        let delay = undoDelay
        pendingTask = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let pending = self.pendingUndo else { return }
            self.pendingUndo = nil
            self.undo = nil
            self.undoManager?.removeAllActions(withTarget: self)
            await pending.commit?()
        }
    }

    /// ⌫ / ⌘⌫ on View all's selected row: the same delete (with Undo) as its menu.
    func deleteSelectedChat(_ id: String?) {
        guard let id, let chat = sidebarChats.first(where: { $0.id == id }) else { return }
        deleteChat(chat.id, title: chat.title)
    }

    /// Edit › Undo <action> (⌘Z) runs the same Undo as the toast, only while it's on offer.
    private func registerWindowUndo(_ actionName: String) {
        guard let undoManager else { return }
        undoManager.removeAllActions(withTarget: self)
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { env in MainActor.assumeIsolated { env.undoLast() } }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    // MARK: Project folders (Session 5's multi-folder access)

    /// A project's folders in the order they were added (the first is the primary). Until the
    /// backend enforces the project, its own folder from this window.
    func projectFolders(_ projectID: String) -> [AccessFolder] {
        if let access, access.entry(projectID).enforced { return access.entry(projectID).folders }
        return [workspaces.workspace(projectID)?.folderPath].compactMap { $0 }
            .map { AccessFolder(path: $0, readOnly: false, mode: .edit) }
    }

    /// Grant the folder (blocked check, Touch ID, the permission path), then add it to the project.
    /// A project the backend doesn't enforce yet first binds its own folder (one confirmation), so
    /// that folder stays the primary and the added one joins it.
    func addProjectFolder(_ projectID: String, path: String) async {
        guard let access else { return }
        if !access.entry(projectID).enforced, workspaces.workspace(projectID)?.folderPath != nil {
            do {
                try await bindProject(projectID)
            } catch {
                toast = ProjectFolderCopy.message(for: error, projectName: projectName)
                return
            }
        }
        do {
            try await grantFolder(path)
        } catch let failure as WorkspaceFolderGrantFailure {
            toast = failure.message
            return
        } catch {
            toast = Self.addFolderFailed
            return
        }
        folderApproval?.arm(path: path, project: projectID)
        folderApproval?.begin(path: path, project: projectID)
        defer { folderApproval?.end() }
        do {
            try await access.addFolder(path, to: projectID)
            toast = "Added \((path as NSString).abbreviatingWithTildeInPath) to \(projectName(projectID))."
        } catch {
            toast = ProjectFolderCopy.message(for: error, projectName: projectName)
        }
    }

    /// Project instructions being edited, per project (the page reads it on load).
    var instructionDrafts = InstructionsDraftBook()

    /// Which project each chat belongs to (the composer's `ChatProjects.shared` in the app).
    @ObservationIgnored private(set) var chatProjects = ChatProjects.shared

    /// A project's chats send it as their workspace only once the backend enforces it.
    func bindChatProjects(_ chats: ChatProjects) {
        chatProjects = chats
        chats.enforced = { [weak self] id in self?.accessEnforced(id) ?? false }
    }

    /// The owner's explicit Enforce on a project the backend doesn't enforce yet: binds its
    /// folder and mode with one confirmation (binding a folder loosens, Session 5 slice A).
    func enforceProject(_ projectID: String) async {
        do {
            try await bindProject(projectID)
        } catch is WorkspaceAccessDeclined {
            toast = "Nothing changed. Touch ID didn\u{2019}t go through."
        } catch {
            toast = "Nothing changed. " + error.skillsInboxMessage
        }
    }

    /// Registers a project's own folder and its mode from this window (never Full) with the backend.
    private func bindProject(_ projectID: String) async throws {
        guard let access, let workspace = workspaces.workspace(projectID), let folder = workspace.folderPath,
              let mode = AgentAccessMode(rawValue: (workspace.mode == .full ? workspace.lastNonFullMode : workspace.mode).rawValue)
        else { return }
        try await access.set(mode, workspaceID: projectID, folder: folder)
        mirror(access.entry(projectID).mode, projectID)
    }

    /// Removing an editable folder is instant; a Read Only one asks the owner (in AccessModesModel),
    /// because the folder stays granted app-wide and General could then change it.
    func removeProjectFolder(_ projectID: String, path: String) async {
        guard let access else { return }
        do {
            try await access.removeFolder(path, from: projectID)
            toast = "Removed \((path as NSString).abbreviatingWithTildeInPath) from the project."
        } catch {
            toast = ProjectFolderCopy.message(for: error, projectName: projectName, action: .remove)
        }
    }

    /// Read Only tightens at once; clearing it asks the owner (in AccessModesModel).
    func setProjectFolderReadOnly(_ projectID: String, path: String, _ readOnly: Bool) async {
        guard let access else { return }
        do {
            try await access.setFolderReadOnly(path, in: projectID, readOnly)
        } catch {
            toast = ProjectFolderCopy.message(for: error, projectName: projectName, action: .change)
        }
    }

    /// Loads every workspace's mode. A workspace the backend knows (and General, which the
    /// chat shares) shows the backend's. Connecting never asks: a project the backend doesn't
    /// know stays unbound (today's cards apply) until the owner's first act on it binds it
    /// (Enforce, a mode choice or Add Folder), since binding a folder needs the owner.
    private func connectAccess() async {
        guard let access, (try? await access.refresh()) != nil else { return }
        for workspace in workspaces.workspaces {
            let entry = access.entry(workspace.id)
            if entry.enforced || workspace.id == Workspace.generalID {
                mirror(entry.mode, workspace.id)
            }
        }
    }

    /// The mode the pill shows: the backend's when it enforces modes, else the local one.
    func accessMode(_ id: String) -> WorkspaceAccessMode {
        if let access { return WorkspaceAccessMode(rawValue: access.entry(id).mode.rawValue) ?? .edit }
        return workspaces.workspace(id)?.mode ?? .readOnly
    }

    func accessEnforced(_ id: String) -> Bool { access?.entry(id).enforced ?? false }

    /// `access.changed` from another window or launch.
    func receiveAccess(_ payload: [String: Any]) {
        guard let access, let id = payload["workspace_id"] as? String else { return }
        access.apply(changed: payload)
        mirror(access.entry(id).mode, id)
    }

    private func mirror(_ mode: AgentAccessMode, _ id: String) {
        if let local = WorkspaceAccessMode(rawValue: mode.rawValue) { workspaces.mirror(local, for: id) }
    }

    /// Probes Session 2's engine, then loads its Inbox and skills library.
    private func connectSkillsInbox() async {
        guard let skillsInbox else { return }
        do {
            _ = try await skillsInbox.listInbox()
            skillsInboxAvailable = true
        } catch {
            skillsInboxAvailable = false
        }
        if skillsInboxAvailable {
            await inboxFeed?.reload()
            await skillsLibrary?.reload()
        }
        refreshInbox()
    }

    func load() async { await sync() }

    /// Lists runs and subscribes each live one once, so runs started elsewhere (routines,
    /// background runs, another window) appear and stream.
    func sync() async {
        guard let runs = try? await client.listRuns() else { return }
        for snapshot in runs {
            let entry = store.upsert(snapshot)
            if entry.snapshot.state.isTerminal, subscriptions[snapshot.id]?.terminalSequence == nil {
                // The existing live stream delivers its final events and then closes.
                subscriptions[snapshot.id]?.terminalSequence = entry.snapshot.lastSeq
            }
        }
        for snapshot in runs where !snapshot.state.isTerminal || snapshot.id == navigation.selectedRunID {
            await subscribeIfNeeded(snapshot.id)?.value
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
        refreshInbox()
    }

    /// The Inbox: Session 2's list when it answers (local rows fill its gaps), else the runs.
    func refreshInbox() {
        let backend = skillsInboxAvailable && inboxFeed != nil ? backendItems : nil
        inbox.update(InboxFeed.rows(backend: backend, local: RunInboxSource.rows(store: store)))
    }

    /// A child agent the chat delegated (Session 3's Lead + workers) that this window hasn't
    /// synced yet: subscribe it once, so the chat's step shows its live state.
    func follow(_ id: RunID) async {
        guard availability.isAvailable else { return }
        await subscribeIfNeeded(id)?.value
        index.rebuild()
        reconcile()
    }

    /// The chat's Open in Run Board: follows the run if needed, then selects it on its board.
    func reveal(_ id: RunID) async -> Bool {
        guard availability.isAvailable else { return false }
        if store.entry(id) == nil { await follow(id) }
        guard store.entry(id) != nil else { return false }
        openRun(id)
        return true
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
        case .bestOfDiscarded(_, let ids):
            // Session 3: the backend checks these copies are gone (its clones_left).
            Task { await AgentVMRunner.shared.discardWorkspaces(ids) }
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
        if let edits = bestOfGroups.first(where: { $0.groupID == group }), edits.edits {
            // Session 3: a version that changed files lands only after its changes are reviewed.
            await perform {
                let diff = try await mission.bestOfDiff(group, run: run)
                let label = edits.variants.first { $0.runID == run }?.label ?? "This version"
                self.landReview = LandReview(groupID: group, runID: run, label: label, task: edits.task, diff: diff)
            }
            return
        }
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

    /// Session 1's store rewinds and, when the run had ended, follows it again.
    func rewind(_ id: RunID, checkpoint: String) async {
        let wasEnded = store.entry(id)?.snapshot.state.isTerminal ?? false
        await perform {
            let undone = try await self.store.rewind(id, checkpoint: checkpoint)
            if wasEnded { self.recordEstablishedSubscription(id) }
            self.toast = undone == 1 ? "Rewound: 1 file change put back." : "Rewound: \(undone) file changes put back."
        }
        index.rebuild()
        reconcile()
    }

    /// A stopped or failed run goes on with its whole history (`run.resume`); the window
    /// follows it again.
    func resume(_ id: RunID) async {
        await perform {
            try await self.store.resume(id)
            self.recordEstablishedSubscription(id)
            self.toast = "Resumed. It goes on from where it stopped."
        }
        index.rebuild()
        reconcile()
    }

    /// Session 1's one pause control: Pause after this step, Don't Pause while it's about to,
    /// Continue once it waits.
    func togglePause(_ id: RunID) async {
        await perform { try await self.store.togglePause(id) }
    }

    /// ⌘⌥P: the agent the composer steers.
    func togglePauseOfTarget() async {
        guard let id = steering.target?.id else { return }
        await togglePause(id)
    }

    /// A legacy `request_permission` note: `tool.confirm` by approval id (Session 1).
    func confirm(approvalID: String, approved: Bool) async {
        await perform { try await self.client.confirmRunApproval(approvalID, approved: approved) }
    }

    // MARK: Inbox actions (`inbox.act` for the list's rows, the run's own path otherwise)

    func answerInbox(_ row: InboxRow, choice: String) async {
        if row.inboxBacked, let inboxFeed {
            await inboxFeed.answer(id: row.id, choice: choice)
            if let message = inboxFeed.errorMessage { toast = message }
        } else if let runID = row.runID, let question = row.questionID {
            await answer(runID, questionID: question, choice: choice)
        }
        inbox.resolved(row.id)
    }

    func dismissInbox(_ row: InboxRow) async {
        inbox.dismiss(row)
        guard row.inboxBacked, let inboxFeed else { return }
        await inboxFeed.dismiss(id: row.id)
        if let message = inboxFeed.errorMessage { toast = message }
    }

    /// A result's Run Again: Session 2 starts the same task in the background; without it,
    /// a retry of the run (`retry_of`).
    /// Session 2's Resume: the same task goes on with its history, back in the Running group.
    func resumeInbox(_ row: InboxRow) async {
        guard row.inboxBacked, let inboxFeed else { return }
        if await inboxFeed.resume(id: row.id) != nil {
            toast = "Resumed. It's back in Running."
            await sync()
        } else {
            toast = inboxFeed.errorMessage ?? "That didn't go through. Try again."
        }
    }

    func runAgain(_ row: InboxRow) async {
        if row.inboxBacked, let inboxFeed {
            if await inboxFeed.runAgain(id: row.id) != nil {
                toast = "Started again in the background. Its result lands here."
                await sync()
            } else {
                toast = inboxFeed.errorMessage ?? "That didn't go through. Try again."
            }
        } else if let runID = row.runID {
            await retry(runID)
        }
    }

    /// A `request_permission` note's plain Allow / Deny, by its approval id.
    func confirmInbox(_ row: InboxRow, approved: Bool) async {
        guard let note = row.approvalNote else { return }
        await confirm(approvalID: note.approvalID, approved: approved)
        inbox.resolved(row.id)
    }

    /// The run keeps working without the window; its questions, approvals (24 hours each)
    /// and result wait in the Inbox (Session 2).
    func moveToBackground(_ id: RunID) async {
        guard let skillsInbox else { return }
        await perform {
            try await skillsInbox.setRunBackground(id: id, on: true)
            self.toast = "Moved to the background. Its questions and result land in the Inbox."
        }
        await sync()
    }

    /// New Skill: the owner's SKILL.md goes through the import preview like any skill.
    func previewNewSkill(_ draft: SkillDraft) async {
        guard draft.problem == nil, let skillsLibrary else { return }
        await skillsLibrary.preview(zip: draft.zip())
        if let message = skillsLibrary.errorMessage { toast = message }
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

    /// The menus' Inbox and Skills land in this window's sidebar once `run.*` answers (the
    /// window shows); before that, Session 2's own windows open instead.
    @discardableResult
    func open(_ destination: WorkspaceDestination) -> Bool {
        guard availability.isAvailable else { return false }
        navigation.destination = destination
        return true
    }

    func openRun(_ id: RunID) {
        guard let entry = store.entry(id) else { return }
        let workspace = entry.snapshot.spec.workspaceID
        navigation.destination = .board(workspace)
        navigation.selectRun(id, workspaceID: workspace, info: RunPresentation.targetInfo(entry.snapshot))
    }

    func select(_ id: RunID) {
        guard let entry = store.entry(id) else { return }
        navigation.selectRun(id, workspaceID: entry.snapshot.spec.workspaceID, info: RunPresentation.targetInfo(entry.snapshot))
    }

    func commandNumber(_ number: Int) {
        navigation.commandNumber(number) { id in
            guard let entry = self.store.entry(id) else { return nil }
            return (workspaceID: entry.snapshot.spec.workspaceID, info: RunPresentation.targetInfo(entry.snapshot))
        }
    }

    func startNewRun(_ draft: NewRunDraft) async {
        guard draft.validate() == nil, !isStartingRun else { return }
        newRunStartError = nil
        isStartingRun = true
        defer { isStartingRun = false }
        let spec = draft.spec(workspaceID: currentWorkspaceID)

        do {
            if draft.bestOf > 1 {
                guard let mission else {
                    newRunStartError = "Best of N is unavailable. Choose one version or reconnect."
                    return
                }
                let group = try await mission.bestOfStart(task: spec.task, n: draft.bestOf, workspaceID: spec.workspaceID,
                                                          mode: spec.mode, deepThink: spec.deepThink, edits: draft.bestOfEdits)
                finishNewRun(draft)
                toast = "Started \(group.variants.count) versions. Compare them in Mission Control."
                await load()
                await refreshBestOf()
                return
            }

            if draft.background && skillsInbox == nil {
                newRunStartError = "Background runs are unavailable. Turn off Run in Background or reconnect."
                return
            }
            let id = try await sender.start(spec)
            if draft.background, let skillsInbox {
                do {
                    try await skillsInbox.setRunBackground(id: id, on: true)
                } catch {
                    // The start was acknowledged. Retry only the background change on this run.
                    finishNewRun(draft)
                    openRun(id)
                    toast = "Run started. Check its background status here. To retry, choose More → Move to Background."
                    return
                }
            }
            finishNewRun(draft)
        } catch IPCRequestError.disconnected, IPCRequestError.timeout, IPCRequestError.invalidPayload,
                RunsClientError.malformedReply, MissionClientError.malformedReply {
            newRunStartError = "The start wasn't confirmed. Check the Run Board before trying again."
        } catch {
            newRunStartError = error.skillsInboxMessage
        }
    }

    private func finishNewRun(_ submitted: NewRunDraft) {
        if newRunDraft == submitted { newRunDraft = NewRunDraft() }
        isNewRunSheetPresented = false
    }

    func continueSession(_ sessionID: String, title: String) async {
        await perform { _ = try await self.sender.startFollowUp(ofSession: sessionID, task: "Continue: \(title)") }
    }

    /// Grants the folder (owner auth happens in `grantFolder`), then adds its workspace.
    func addWorkspace(folder path: String, name: String? = nil) async -> Workspace? {
        do {
            try await grantFolder(path)
        } catch let failure as WorkspaceFolderGrantFailure {
            toast = failure.message
            return nil
        } catch {
            toast = Self.addFolderFailed
            return nil
        }
        let workspace = workspaces.addFolder(path, name: name)
        // The backend binds the granted folder, so the new workspace's mode holds for its runs.
        if let access {
            // The grant's Touch ID covers binding exactly this folder to this new project, never a
            // loosening. The baseline is the id's own entry, else General's mode capped at Edit
            // (what an unregistered workspace runs under, Session 5 slice B), so an id held tighter
            // or a Read Only General still asks.
            let general = access.entry(AgentWorkspace.general).mode
            let baseline = access.modes[workspace.id]?.mode ?? (general == .full ? .edit : general)
            if !AccessModesModel.isLoosening(baseline, .edit) {
                folderApproval?.arm(path: path, project: workspace.id)
                folderApproval?.begin(path: path, project: workspace.id)
            }
            defer { folderApproval?.end() }
            do {
                try await access.set(.edit, workspaceID: workspace.id, folder: path)
            } catch {
                workspaces.remove(workspace.id)
                toast = ProjectFolderCopy.message(for: error, projectName: projectName)
                return nil
            }
        }
        // Projects (Session 4): a new workspace is a new project with the same id and name.
        if let projects, projects.isAvailable { _ = await projects.create(name: workspace.name, id: workspace.id) }
        navigation.destination = .board(workspace.id)
        reconcile()
        return workspace
    }

    /// Loosening asks for Touch ID first (in `AccessModesModel`); tightening applies at once.
    func setMode(_ mode: WorkspaceAccessMode) async {
        let id = currentWorkspaceID
        guard let access else {
            let changed = await workspaces.setMode(mode, for: id)
            if !changed { toast = "Nothing changed. Touch ID didn’t go through." }
            return
        }
        guard let target = AgentAccessMode(rawValue: mode.rawValue), access.entry(id).mode != target else { return }
        let folder = id == Workspace.generalID ? nil : workspaces.workspace(id)?.folderPath
        do {
            try await access.set(target, workspaceID: id, folder: folder)
            mirror(access.entry(id).mode, id)
        } catch is WorkspaceAccessDeclined {
            toast = "Nothing changed. Touch ID didn’t go through."
        } catch {
            toast = "Nothing changed. " + error.skillsInboxMessage
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) async {
        do { try await work() } catch { toast = "That didn't go through. Try again." }
    }
}
