//
//  TaskListing.swift
//  AIAgentUI
//
//  The owner's Task History and receipts (`task.list`, `task.receipt`; BACKEND.md R5). UI-only
//  methods the backend answers for the Mac's own app only.
//

import Foundation

@MainActor
protocol TaskListing: AnyObject {
    func taskList(sessionID: String?, beforeMs: Int64?, limit: Int) async throws -> IPCTaskListResult
    func taskReceipt(taskID: String, checkUndo: Bool) async throws -> IPCTaskReceipt
}

extension IPCClient: TaskListing {}

/// Whether the connected backend advertises the receipt methods (`auth.hello` features).
/// `AppState` wires these when it starts; tests and previews keep the false defaults, so nothing
/// claims a receipt the backend can't give.
@MainActor
enum ReceiptFeatures {
    static var taskReceipt: () -> Bool = { false }
    static var filesUndo: () -> Bool = { false }
    static var taskList: () -> Bool = { false }
}
