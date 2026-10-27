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
                guard !permissions.isBlocked(URL(fileURLWithPath: path)) else { throw GrantRefused() }
                guard await auth.authorize(reason: grantReason) else { throw GrantRefused() }
                try await permissions.addFolder(path, mode: .readWrite, ownerAuthenticated: true)
            },
            spendLoader: {
                let status = try await missionClient.spendStatus()
                return SpendInfo(spentUSD: status.spentUSD, limitUSD: status.limitUSD, blocked: status.blocked)
            })
        env.approvalResponder = appState.approvalResponder
        env.legacySessions = appState.sessions
        return env
    }
}
