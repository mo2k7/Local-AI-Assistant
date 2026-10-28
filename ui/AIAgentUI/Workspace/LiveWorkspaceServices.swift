//
//  LiveWorkspaceServices.swift
//  AIAgentUI
//
//  Session 4. The production workspace environment: Session 1's shared run store and the
//  app's IPC client, workspaces saved in the app's support folder, folder grants through the
//  same PermissionStore path as Settings › Folders (owner authentication first), and today's
//  spend from Session 3's mission client.
//

import Foundation
#if os(macOS)
import AppKit
#endif

/// Touch ID or the login password, through the approval card's authenticator.
@MainActor
final class LiveOwnerAuthorizer: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool {
        let authenticator = ApprovalOwnerAuthenticators.live()
        return await withCheckedContinuation { continuation in
            authenticator.authenticate(reason: reason) { continuation.resume(returning: $0) }
        }
    }
}

extension WorkspaceEnvironment {
    static let grantReason = "Give the agent access to this folder"

    struct GrantRefused: Error {}

    static func workspacesURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("AIAgent", isDirectory: true).appendingPathComponent("workspaces.json")
    }

    @MainActor
    static func live(appState: AppState) -> WorkspaceEnvironment {
        let auth = LiveOwnerAuthorizer()
        // Session 4: a folder grant's Touch ID covers the access.add_folder right after it, once.
        let folderApproval = OneShotOwnerApproval()
        RunStore.shared.client = appState.runsClient
        let missionClient = MissionClient(transport: appState.missionTransport, ownerAuth: {
            guard await auth.authorize(reason: WorkspaceStore.authReason) else { throw GrantRefused() }
        })
        let env = WorkspaceEnvironment(
            store: .shared,
            client: appState.runsClient,
            workspaces: WorkspaceStore(persistence: FileWorkspacePersistence(url: workspacesURL()), auth: auth),
            grantFolder: { path in
                let permissions = PermissionStore(backend: LivePermissionBackend(shell: appState.shellAllowListService))
                try await WorkspaceFolderGrant.grant(path, permissions: permissions,
                                                     authorize: { await auth.authorize(reason: grantReason) })
            },
            mission: missionClient,
            // Session 2: the same shared Inbox and library the menu bar and Settings use.
            skillsInbox: appState.ipcClientForSkillsInbox,
            inboxFeed: .shared,
            skillsLibrary: .shared,
            // Session 5: access modes, enforced by the backend for every run in a workspace.
            access: AccessModesModel(transport: appState.accessTransport, ownerAuth: {
                if folderApproval.consume() { return }
                guard await auth.authorize(reason: WorkspaceStore.authReason) else { throw WorkspaceAccessDeclined() }
            }),
            // Projects (Session 4): projects, chats in them, instructions (docs/projects-protocol.md).
            projects: ProjectsModel(client: appState.ipcClientForSkillsInbox),
            pendingDeletes: UserDefaultsPendingDeletes(),
            folderApproval: folderApproval)
        MissionEvents.sink = { [weak env] note in env?.receiveMission(note) }
        // Session 6: the Usage page reads the usage ledger (usage.summary).
        env.usage = UsagePageModel(client: UsageClient(transport: appState.ipcClientForSkillsInbox))
        // Session 7: a run's usage in its inspector (arch.run_usage).
        RunUsageSource.client = appState.ipcClientForSkillsInbox
        WorkspaceAccessEvents.sink = { [weak env] payload in env?.receiveAccess(payload) }
        ProjectEvents.sink = { [weak env] in Task { await env?.projects?.load() } }
        env.bindChatProjects(ChatProjects.shared)
        // Session 3's delegated agents in the chat: live rows and Open in Run Board.
        DelegatedAgentLinks.follow = { [weak env] id in Task { await env?.follow(id) } }
        DelegatedAgentLinks.open = { id in Task { _ = await AgentWindowController.shared.revealRun(id) } }
        // ...and the owner's controls on them (mission-protocol §10).
        DelegatedAgentLinks.stop = { [weak env] ids, withChat in
            Task { await env?.stopHelpers(ids, withChat: withChat) }
        }
        DelegatedAgentLinks.steer = { [weak env] id, text in await env?.steerHelper(id, text: text) ?? false }
        DelegatedAgentLinks.togglePause = { [weak env] id in Task { await env?.togglePause(id) } }
        DelegatedAgentLinks.continueWithout = { [weak env] ids in Task { await env?.continueWithoutHelpers(ids) } }
        DelegatedAgentLinks.messages = { [weak env] ids in
            guard let mission = env?.mission else { return [] }
            return (try? await mission.agentMessages(ids)) ?? []
        }
        // The panel (⌥Space) and the window both read availability, so it follows the
        // connection itself rather than whichever window opened first.
        env.connectionWatch = ConnectionState.shared.$isConnected
            .removeDuplicates()
            .sink { [weak env] connected in
                guard connected else { return }
                Task { @MainActor in await env?.connect() }
            }
        env.approvalResponder = appState.approvalResponder
        env.legacySessions = appState.sessions
        return env
    }
}
