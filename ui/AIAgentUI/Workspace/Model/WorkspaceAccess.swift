//
//  WorkspaceAccess.swift
//  AIAgentUI
//
//  Session 4 on Session 5's access modes (`access.*`). The backend enforces a workspace's
//  mode for every run bound to it; the window's pill shows it and changes it through
//  `AccessModesModel` (loosening asks for Touch ID first). `access.changed` from another
//  window or launch reaches the pill here too, without taking the event from Session 5's
//  Full Access helper, which reads it as well.
//

import Foundation

/// The owner didn't confirm with Touch ID or the login password: nothing changes.
struct WorkspaceAccessDeclined: Error {}

@MainActor
enum WorkspaceAccessEvents {
    /// The workspace window's handler (set by its live composition).
    static var sink: (@MainActor ([String: Any]) -> Void)?

    /// Called for every system event; only `access.changed` goes on. Never consumes it.
    static func observe(_ event: IPCSystemEvent) {
        guard event.domain == "access", event.action == "changed" else { return }
        sink?(event.payload)
    }
}
