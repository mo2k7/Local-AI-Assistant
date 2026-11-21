import Foundation
import Testing
@testable import AIAgentApp

@MainActor
struct ReceiptUndoTransportTests {
    @Test func undoDispatchRequiresItsOwnFeatureAndAnUnderstoodAuthContract() {
        #expect(!IPCClient.supportsReceiptUndo(features: ["task.list", "task.receipt"]))
        #expect(IPCClient.supportsReceiptUndo(features: ["task.receipt", "files.undo"]))
        for feature in OwnerAuthMethods.features {
            #expect(!IPCClient.supportsReceiptUndo(features: ["files.undo", feature]))
        }
    }

    @Test func decodesEachUndoOutcome() throws {
        let counts = Dictionary(uniqueKeysWithValues: [
            "planned", "performed", "moved", "renamed", "copied", "trashed", "created", "skipped",
            "locked", "kept", "folders", "undone", "undo_eligible", "commands", "commands_failed",
            "approvals", "approvals_denied", "notes_created", "problems", "failed_calls",
        ].map { ($0, 0) })
        let taskID = WireID.hex(UUID(), prefix: "task-")
        let ids = (0..<3).map { _ in WireID.hex(UUID(), prefix: "op-") }
        let payload: [String: Any] = [
            "task_id": taskID, "outcome": "succeeded", "counts": counts, "undone_at_ms": NSNull(),
            "results": [
                ["op_id": ids[2], "status": "failed", "error": "disk_full"],
                ["op_id": ids[1], "status": "cant_undo", "reason": "occupied"],
                ["op_id": ids[0], "status": "undone"],
            ],
        ]
        let bytes = try JSONSerialization.data(withJSONObject: payload)
        let reply = try JSONDecoder().decode(IPCFilesUndoResult.self, from: bytes)
        #expect(reply.taskID == taskID)
        #expect(reply.results.map(\.opID) == Array(ids.reversed()))
        #expect(reply.results.map(\.status) == ["failed", "cant_undo", "undone"])
        #expect(reply.results.first?.error == "disk_full")
        #expect(reply.results[1].reason == "occupied")
        #expect(reply.undoneAtMs == nil)
    }
}
