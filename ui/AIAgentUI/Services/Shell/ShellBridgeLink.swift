import Foundation

/// The app → backend path the `mac` bridge (Services/Bridge) uses to redeem a call:
/// `bridge.redeem {run_id, argv, ticket}`, plus the granted folders of the run a call came
/// from (re-checked at use). The shell's IPC handler sets both; the bridge lives outside
/// this folder (it imports AppKit and the VM runtime).
@MainActor
enum ShellBridgeLink {
    static weak var ipc: ShellIPCSending?
    /// The allowed roots of the chat that owns `runId` (nil once the run is gone).
    static var rootsForRun: ((String) -> [String]?)?
}

extension ShellIPCSending {
    /// Default for senders that predate the bridge (tests, the harness): no backend answer.
    func sendBridgeRedeem(_ params: [String: Any]) async throws -> String {
        throw CocoaError(.featureUnsupported)
    }
}
