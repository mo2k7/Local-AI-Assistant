//
//  WorkspaceFolderGrant.swift
//  AIAgentUI
//
//  Session 4. New Workspace grants its folder first: the app's early Always Blocked check
//  (mirroring the backend; `_path_security.py` stays the enforcement), then the owner's
//  Touch ID or password, then the backend's own checks. Each way it can fail says which, in
//  plain words, instead of one "Couldn't add that folder".
//

import Foundation

enum WorkspaceFolderGrantFailure: Error, Equatable {
    /// Inside ~/Library (other than iCloud Drive and cloud provider folders), ~/.ssh or Keychains.
    case blocked
    /// Touch ID or the login password was cancelled or failed.
    case approvalCancelled
    /// The backend refused, with its own reason.
    case refused(String)

    var message: String {
        switch self {
        case .blocked:
            return "That folder is inside a protected location (~/Library, ~/.ssh or Keychains), so the agent can never use it. Pick a folder outside it."
        case .approvalCancelled:
            return "Not added. Approval was cancelled."
        case .refused(let reason):
            return "Not added. " + reason
        }
    }
}

@MainActor
enum WorkspaceFolderGrant {
    static func grant(_ path: String, permissions: PermissionStore,
                      authorize: () async -> Bool) async throws {
        guard !permissions.isBlocked(URL(fileURLWithPath: path)) else { throw WorkspaceFolderGrantFailure.blocked }
        guard await authorize() else { throw WorkspaceFolderGrantFailure.approvalCancelled }
        do {
            try await permissions.addFolder(path, mode: .readWrite, ownerAuthenticated: true)
        } catch {
            throw WorkspaceFolderGrantFailure.refused(reason(error))
        }
    }

    /// The backend's own words when it gave any.
    static func reason(_ error: Error) -> String {
        switch LivePermissionBackend.permissionError(for: error) {
        case .backend(let message), .unavailable(let message):
            return message
        case .needsTouchID:
            return "It needs your approval first."
        case .highRiskCannotBeAllow, .unknownAction:
            return "The backend didn't accept it."
        }
    }
}
