//
//  TaskEventRouter.swift
//  AIAgentUI
//
//  The backend's `task` lifecycle events (BACKEND.md R5, docs/redesign-protocol.md §15):
//  which request is which task, its live counts, and the receipt fetch when it finishes.
//  Events carry ids, enums and counts only. Each task's `task_seq` only rises: a repeat or an
//  older event is dropped. A receipt is shown only when the backend's own receipt arrives
//  (never a made-up one): a failed fetch leaves the run's `.runCompleted` as it is.
//

import Foundation

@MainActor
final class TaskEventRouter: ObservableObject {
    static let shared = TaskEventRouter()

    /// Published so the plan sheet re-renders when its task finishes.
    @Published private(set) var finishedTaskIDs: Set<UUID> = []
    private(set) var counts: [UUID: ReceiptCounts] = [:]

    private var lastSeq: [UUID: Int] = [:]
    private var order: [UUID] = []
    private var taskByRequest: [String: UUID] = [:]
    private var requests: [String] = []
    private var submittedRows: [(id: UUID, session: String)] = []
    private static let capacity = 256

    /// Whether the backend answers `task.receipt` (seams for tests).
    var receiptsAvailable: @MainActor () -> Bool = { AppState.shared.supportsBackendFeature("task.receipt") }
    var fetchFinished: @MainActor (UUID) async -> Void = { await ReceiptCenter.shared.fetchFinished(taskID: $0) }
    var refresh: @MainActor (UUID) async -> Void = { await ReceiptCenter.shared.refresh($0) }
    var noteStarted: @MainActor (UUID, UUID?) -> Void = { id, row in
        ReceiptCenter.shared.noteTaskStarted(taskID: id, runRowID: row)
    }

    init() {}

    /// The prompt RPC uses the owner's immutable message-row UUID as its request ID. Record
    /// it before the socket write, so a delayed start still finds its row after a chat switch.
    func noteSubmitted(rowID: UUID, session: String) {
        submittedRows.append((rowID, session))
        if submittedRows.count > Self.capacity { submittedRows.removeFirst() }
    }

    func forgetSubmitted(rowID: UUID) {
        submittedRows.removeAll { $0.id == rowID }
    }

    private func takeSubmittedRow(request: String?, session: String?) -> UUID? {
        guard let request, let rowID = UUID(uuidString: request),
              let index = submittedRows.firstIndex(where: { $0.id == rowID && $0.session == session })
        else { return nil }
        return submittedRows.remove(at: index).id
    }

    /// True when `event` was a task event (handled or dropped); everything else is left alone.
    @discardableResult
    func route(_ event: IPCSystemEvent) -> Bool {
        guard event.domain == "task" else { return false }
        guard JSONSerialization.isValidJSONObject(event.payload),
              let data = try? JSONSerialization.data(withJSONObject: event.payload),
              let wire = try? JSONDecoder().decode(IPCTaskEvent.self, from: data),
              let id = WireID.uuid(wire.taskID, prefix: "task-") else { return true }
        if let payloadRequest = wire.requestID, let envelopeRequest = event.requestID,
           payloadRequest != envelopeRequest { return true }
        guard wire.taskSeq > (lastSeq[id] ?? 0) else { return true }  // a repeat or an older one
        remember(id, seq: wire.taskSeq)
        if let counts = wire.counts { self.counts[id] = ReceiptWireMapper.counts(counts) }
        switch event.action {
        case "started":
            let request = wire.requestID ?? event.requestID
            if let request { rememberRequest(request, id) }
            noteStarted(id, takeSubmittedRow(request: request, session: wire.sessionID))
        case "updated":
            if wire.amended == true, finishedTaskIDs.contains(id) {
                let refresh = refresh
                Task { await refresh(id) }
            }
        case "finished":
            finishedTaskIDs.insert(id)
            if receiptsAvailable() {
                let fetch = fetchFinished
                Task { await fetch(id) }
            }
        default:
            break
        }
        return true
    }

    func taskID(forRequest requestID: String) -> UUID? { taskByRequest[requestID] }

    func isFinished(_ taskID: UUID) -> Bool { finishedTaskIDs.contains(taskID) }

    private func remember(_ id: UUID, seq: Int) {
        if lastSeq[id] == nil { order.append(id) }
        lastSeq[id] = seq
        while order.count > Self.capacity {
            let dropped = order.removeFirst()
            lastSeq[dropped] = nil
            counts[dropped] = nil
            finishedTaskIDs.remove(dropped)
        }
    }

    private func rememberRequest(_ request: String, _ id: UUID) {
        if taskByRequest[request] == nil { requests.append(request) }
        taskByRequest[request] = id
        while requests.count > Self.capacity { taskByRequest[requests.removeFirst()] = nil }
    }
}
