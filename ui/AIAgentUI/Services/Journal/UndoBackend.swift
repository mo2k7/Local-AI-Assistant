// The backend alone checks eligibility and reverses file changes.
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
        case failed(reason: String)
    }
}

struct UndoCheck {
    var receipt: TaskReceipt?
    var answers: [UUID: UndoEligibility]
}

@MainActor
protocol UndoBackend: AnyObject {
    func check(_ operations: [FileOperation], inTask taskID: UUID) async -> UndoCheck
    func undo(_ operations: [FileOperation], inTask taskID: UUID) async -> [UndoResult]
}

@MainActor
final class UnavailableUndoBackend: UndoBackend {
    static let reason = "Undo isn’t available from the app yet."

    func check(_ operations: [FileOperation], inTask taskID: UUID) async -> UndoCheck {
        var answers: [UUID: UndoEligibility] = [:]
        for op in operations { answers[op.id] = .cantUndo(reason: Self.reason) }
        return UndoCheck(answers: answers)
    }

    func undo(_ operations: [FileOperation], inTask taskID: UUID) async -> [UndoResult] {
        operations.map { UndoResult(operationID: $0.id, outcome: .cantUndo(reason: Self.reason)) }
    }
}

@MainActor
final class LiveUndoBackend: UndoBackend {
    static let unchecked = "Couldn’t check this change. Reopen the receipt to try again."
    static let unknownResult = "Couldn’t confirm the result. Reopen the receipt to check."
    private let service: @MainActor () -> (any ReceiptUndoService)?

    init(service: @escaping @MainActor () -> (any ReceiptUndoService)?) {
        self.service = service
    }

    /// One bounded eligibility request for the entire receipt.
    func check(_ operations: [FileOperation], inTask taskID: UUID) async -> UndoCheck {
        guard let service = service() else {
            return await UnavailableUndoBackend().check(operations, inTask: taskID)
        }
        let id = WireID.hex(taskID, prefix: "task-")
        guard let wire = try? await service.taskReceipt(taskID: id, checkUndo: true),
              wire.taskID == id, let receipt = ReceiptWireMapper.receipt(wire, builder: ReceiptBuilder()) else {
            var answers: [UUID: UndoEligibility] = [:]
            for op in operations { answers[op.id] = .cantUndo(reason: Self.unchecked) }
            return UndoCheck(answers: answers)
        }
        var answers: [UUID: UndoEligibility] = [:]
        for op in receipt.operations where op.status == .done {
            switch op.undo?.state {
            case .available: answers[op.id] = .canUndo
            case .unavailable: answers[op.id] = .cantUndo(reason: op.undo?.reason?.cantUndoText ?? Self.unchecked)
            case .undone: answers[op.id] = .cantUndo(reason: Journal.alreadyUndoneReason)
            case .unknown, nil: answers[op.id] = .cantUndo(reason: Self.unchecked)
            }
        }
        return UndoCheck(receipt: receipt, answers: answers)
    }

    func undo(_ operations: [FileOperation], inTask taskID: UUID) async -> [UndoResult] {
        func failed(_ reason: String) -> [UndoResult] {
            operations.map { UndoResult(operationID: $0.id, outcome: .failed(reason: reason)) }
        }
        guard let service = service() else { return failed(UnavailableUndoBackend.reason) }
        let task = WireID.hex(taskID, prefix: "task-")
        let ids = operations.map { WireID.hex($0.id, prefix: "op-") }
        guard !ids.isEmpty, ids.count <= 2000, Set(ids).count == ids.count,
              zip(operations, ids).allSatisfy({ $0.wireID == $1 }) else {
            return failed(Self.unknownResult)
        }
        do {
            let reply = try await service.filesUndo(taskID: task, opIDs: ids)
            guard reply.taskID == task else { return failed(Self.unknownResult) }
            // Results arrive newest first. Missing or ambiguous entries never imply success.
            let byID = Dictionary(grouping: reply.results, by: \.opID)
            return zip(operations, ids).map { op, id in
                guard let entries = byID[id], entries.count == 1, let row = entries.first else {
                    return UndoResult(operationID: op.id, outcome: .failed(reason: Self.unknownResult))
                }
                let outcome: UndoResult.Outcome
                switch row.status {
                case "undone", "already_undone": outcome = .undone
                case "cant_undo":
                    outcome = .cantUndo(reason: row.reason.flatMap(UndoReason.init(rawValue:))?.cantUndoText ?? Self.unchecked)
                case "not_applicable": outcome = .cantUndo(reason: Journal.nothingChangedReason)
                case "not_found": outcome = .cantUndo(reason: "This change is no longer in the receipt.")
                case "failed":
                    switch row.error {
                    case "permission": outcome = .failed(reason: "macOS didn’t allow this change.")
                    case "disk_full": outcome = .failed(reason: "The disk is full.")
                    default: outcome = .failed(reason: "The change couldn’t be reversed.")
                    }
                default: outcome = .failed(reason: Self.unknownResult)
                }
                return UndoResult(operationID: op.id, outcome: outcome)
            }
        } catch let error as IPCRequestError where error.reason == "busy" {
            return failed("The task is busy. Try again when it finishes.")
        } catch {
            return failed(Self.unknownResult)
        }
    }
}

#if DEBUG
/// In-memory, file-free undo for previews and unit tests.
@MainActor
final class InMemoryUndoBackend: UndoBackend {
    static let movedReason = "Can't undo: you moved it after this task"

    var moved: Set<FileOperation.ID>
    private(set) var undoCalls: [[FileOperation.ID]] = []

    init(moved: Set<FileOperation.ID> = []) {
        self.moved = moved
    }

    func check(_ operations: [FileOperation], inTask taskID: UUID) async -> UndoCheck {
        var answers: [UUID: UndoEligibility] = [:]
        for op in operations {
            answers[op.id] = moved.contains(op.id) ? .cantUndo(reason: Self.movedReason) : .canUndo
        }
        return UndoCheck(answers: answers)
    }

    func undo(_ operations: [FileOperation], inTask taskID: UUID) async -> [UndoResult] {
        undoCalls.append(operations.map(\.id))
        return operations.map { op in
            UndoResult(operationID: op.id,
                       outcome: moved.contains(op.id) ? .cantUndo(reason: Self.movedReason) : .undone)
        }
    }
}
#endif
