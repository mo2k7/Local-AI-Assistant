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

    /// A fetched receipt can amend existing statuses. A completed reversal cannot become pending again.
    func merge(_ operations: [FileOperation], toTask taskID: UUID) {
        append(operations, toTask: taskID)
        var updated: [UUID: FileOperation] = [:]
        for op in operations { updated[op.id] = op }
        log[taskID] = log[taskID]?.map { known in
            guard known.status != .undone else { return known }
            return updated[known.id] ?? known
        }
    }

    func check(_ operations: [FileOperation], inTask taskID: UUID) async -> UndoCheck {
        let scoped = current(operations, inTask: taskID)
        let done = scoped.filter { $0.status == .done }
        var check = await undoBackend.check(done, inTask: taskID)
        if let newer = check.receipt {
            merge(newer.operations, toTask: taskID)
        }
        for op in current(operations, inTask: taskID) {
            if let reason = Self.localReason(for: op) { check.answers[op.id] = .cantUndo(reason: reason) }
        }
        return check
    }

    /// Send only operations already recorded for this task. Apply only confirmed reversals.
    func undo(_ operations: [FileOperation], inTask taskID: UUID) async -> [UndoResult] {
        let latest = current(operations, inTask: taskID)
        let eligible = latest.filter { $0.status == .done }
        var byID: [UUID: UndoResult.Outcome] = [:]
        if !eligible.isEmpty {
            let results = await undoBackend.undo(eligible, inTask: taskID)
            for result in results { byID[result.operationID] = result.outcome }
        }
        let confirmed = Set(eligible.compactMap { byID[$0.id] == .undone ? $0.id : nil })
        if !confirmed.isEmpty {
            log[taskID] = log[taskID]?.map { op in
                guard confirmed.contains(op.id) else { return op }
                var undone = op
                undone.status = .undone
                return undone
            }
        }
        for op in latest {
            if let reason = Self.localReason(for: op) { byID[op.id] = .cantUndo(reason: reason) }
        }
        return operations.map { op in
            UndoResult(operationID: op.id, outcome: byID[op.id] ?? .cantUndo(reason: UnavailableUndoBackend.reason))
        }
    }

    private func current(_ operations: [FileOperation], inTask taskID: UUID) -> [FileOperation] {
        let byID = Dictionary(uniqueKeysWithValues: (log[taskID] ?? []).map { ($0.id, $0) })
        return operations.compactMap { byID[$0.id] }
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
