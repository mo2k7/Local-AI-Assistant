//
//  Journal.swift
//  AIAgentUI
//
//  Read model of the backend's per-task file journal (CONFLICTS C9). It only stores what
//  the backend reported; operations are appended, never removed or reordered. Undo goes
//  through `UndoBackend`, and an operation's status changes here only after the backend
//  says it was undone.
//
//  The undo window is the backend's: nothing here promises "no expiry".
//

import Foundation
import Observation

@MainActor
@Observable
final class Journal {
    static let alreadyUndoneReason = "Already undone."
    static let nothingChangedReason = "Nothing changed, so there’s nothing to undo."
    static let movedReason = "Can't undo: you moved it after this task"

    /// Task ids in the order their first operations arrived.
    private(set) var taskIDs: [UUID] = []
    private var log: [UUID: [FileOperation]] = [:]

    private let undoBackend: any UndoBackend

    init(undoBackend: any UndoBackend) {
        self.undoBackend = undoBackend
    }

    // MARK: Read model

    /// Appends operations the backend reported for `taskID`. An id already in the log is
    /// ignored (the log is append-only; a re-sent operation doesn't replace history).
    func append(_ operations: [FileOperation], toTask taskID: UUID) {
        var ops = log[taskID] ?? []
        if log[taskID] == nil { taskIDs.append(taskID) }
        let known = Set(ops.map(\.id))
        var added = Set<FileOperation.ID>()
        for op in operations where !known.contains(op.id) && added.insert(op.id).inserted {
            ops.append(op)
        }
        log[taskID] = ops
    }

    func operations(for taskID: UUID) -> [FileOperation] { log[taskID] ?? [] }

    // MARK: Undo

    /// Status first (only `.done` can be undone), then the backend's answer.
    func canUndo(_ operation: FileOperation) async -> UndoEligibility {
        if let reason = Self.localReason(for: current(operation)) {
            return .cantUndo(reason: reason)
        }
        return await undoBackend.eligibility(of: current(operation))
    }

    /// One result per operation, in the order given. Only `.done` operations go to the
    /// backend; a backend `.undone` marks the operation `.undone` in the read model.
    func undo(_ operations: [FileOperation]) async -> [UndoResult] {
        let latest = operations.map(current)
        let eligible = latest.filter { Self.localReason(for: $0) == nil }
        var backendResults: [UndoResult] = []
        if !eligible.isEmpty { backendResults = await undoBackend.undo(eligible) }
        var byID: [FileOperation.ID: UndoResult] = [:]
        for result in backendResults { byID[result.operationID] = result }

        return latest.map { op in
            if let reason = Self.localReason(for: op) {
                return UndoResult(operationID: op.id, outcome: .cantUndo(reason: reason))
            }
            guard let result = byID[op.id] else {
                return UndoResult(operationID: op.id, outcome: .cantUndo(reason: UnavailableUndoBackend.reason))
            }
            if result.outcome == .undone { markUndone(op.id) }
            return result
        }
    }

    // MARK: Helpers

    /// The read model's copy (a caller may hold a stale value).
    private func current(_ operation: FileOperation) -> FileOperation {
        for id in taskIDs {
            if let op = log[id]?.first(where: { $0.id == operation.id }) { return op }
        }
        return operation
    }

    private func markUndone(_ id: FileOperation.ID) {
        for taskID in taskIDs {
            guard var ops = log[taskID], let index = ops.firstIndex(where: { $0.id == id }) else { continue }
            ops[index].status = .undone
            log[taskID] = ops
            return
        }
    }

    static func localReason(for operation: FileOperation) -> String? {
        switch operation.status {
        case .done: return nil
        case .undone: return alreadyUndoneReason
        case .cantUndo: return operation.note ?? movedReason
        case .skipped, .locked, .kept: return nothingChangedReason
        }
    }
}
