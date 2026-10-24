//
//  UndoBackend.swift
//  AIAgentUI
//
//  Undo is a backend call (CONFLICTS C9): the backend's sandboxed engine checks the file,
//  puts it back (trash-based, never a hard delete) and owns the undo window. Swift never
//  moves, renames or trashes a file itself.
//

import Foundation

enum UndoEligibility: Hashable, Sendable {
    case canUndo
    case cantUndo(reason: String)
}

struct UndoResult: Hashable, Sendable {
    let operationID: FileOperation.ID
    let outcome: Outcome

    enum Outcome: Hashable, Sendable {
        case undone
        case cantUndo(reason: String)
    }
}

@MainActor
protocol UndoBackend: AnyObject {
    /// Whether the backend can still undo `operation` (file where the task left it, same
    /// inode, inside its undo window).
    func eligibility(of operation: FileOperation) async -> UndoEligibility
    /// One result per operation, in order.
    func undo(_ operations: [FileOperation]) async -> [UndoResult]
}

/// The live backend today. STUB(T01): there is no UI undo IPC yet (BACKEND.md R5
/// `files.undo {op_ids}`); undo tokens go to the model only. Every answer is "can't undo"
/// with an honest reason.
@MainActor
final class UnavailableUndoBackend: UndoBackend {
    static let reason = "Undo isn’t available from the app yet."

    init() {}

    func eligibility(of operation: FileOperation) async -> UndoEligibility {
        .cantUndo(reason: Self.reason)
    }

    func undo(_ operations: [FileOperation]) async -> [UndoResult] {
        operations.map { UndoResult(operationID: $0.id, outcome: .cantUndo(reason: Self.reason)) }
    }
}

#if DEBUG
/// In-memory undo for Previews and tests. Undoes every `.done` operation unless its id is
/// listed in `moved` (file no longer where the task left it). Touches no files.
@MainActor
final class InMemoryUndoBackend: UndoBackend {
    static let movedReason = "Can't undo: you moved it after this task"

    var moved: Set<FileOperation.ID>
    private(set) var undoCalls: [[FileOperation.ID]] = []

    init(moved: Set<FileOperation.ID> = []) {
        self.moved = moved
    }

    func eligibility(of operation: FileOperation) async -> UndoEligibility {
        moved.contains(operation.id) ? .cantUndo(reason: Self.movedReason) : .canUndo
    }

    func undo(_ operations: [FileOperation]) async -> [UndoResult] {
        undoCalls.append(operations.map(\.id))
        return operations.map { op in
            UndoResult(operationID: op.id,
                       outcome: moved.contains(op.id) ? .cantUndo(reason: Self.movedReason) : .undone)
        }
    }
}
#endif
