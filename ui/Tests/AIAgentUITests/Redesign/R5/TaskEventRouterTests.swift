import Foundation
import Testing
@testable import AIAgentApp

@MainActor
final class FakeTaskService: TaskListing {
    var receipt: IPCTaskReceipt?
    var list: IPCTaskListResult?
    private(set) var receiptCalls: [String] = []
    private(set) var listCalls: [(sessionID: String?, beforeMs: Int64?, limit: Int)] = []

    func taskList(sessionID: String?, beforeMs: Int64?, limit: Int) async throws -> IPCTaskListResult {
        listCalls.append((sessionID, beforeMs, limit))
        guard let list else { throw URLError(.badServerResponse) }
        return list
    }

    func taskReceipt(taskID: String, checkUndo: Bool) async throws -> IPCTaskReceipt {
        receiptCalls.append(taskID)
        guard let receipt else { throw URLError(.badServerResponse) }
        return receipt
    }
}

/// `task` lifecycle events (BACKEND.md R5): ids and counts only, each task's `task_seq` only
/// rises, and the receipt shown at run end is the backend's own, never a made-up one.
@MainActor
@Suite struct TaskEventRouterTests {
    static let task = "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b"
    static var taskID: UUID { WireID.uuid(task, prefix: "task-")! }

    static func event(_ action: String, seq: Int, _ extra: [String: Any] = [:]) -> IPCSystemEvent {
        IPCSystemEvent(domain: "task", action: action, payload: ["task_id": task, "task_seq": seq].merging(extra) { $1 },
                       seq: nil, requestID: "request-1")
    }

    final class Calls { var fetched: [UUID] = []; var refreshed: [UUID] = []; var started: [UUID] = [] }

    static func router(receipts: Bool = true) -> (TaskEventRouter, Calls) {
        let router = TaskEventRouter()
        let calls = Calls()
        router.receiptsAvailable = { receipts }
        router.fetchFinished = { calls.fetched.append($0) }
        router.refresh = { calls.refreshed.append($0) }
        router.noteStarted = { calls.started.append($0) }
        return (router, calls)
    }

    @Test func staleSeqIsDropped() async {
        let (router, calls) = Self.router()
        #expect(router.route(Self.event("started", seq: 2, ["request_id": "request-1"])))
        #expect(router.route(Self.event("started", seq: 2)))   // a repeat: consumed, ignored
        #expect(router.route(Self.event("finished", seq: 1)))  // older: consumed, ignored
        #expect(calls.started == [Self.taskID])
        #expect(!router.isFinished(Self.taskID))
        #expect(router.taskID(forRequest: "request-1") == Self.taskID && router.latestTaskID == Self.taskID)
    }

    @Test func finishedFetchesReceiptAndYields() async {
        let (router, calls) = Self.router()
        router.route(Self.event("started", seq: 1))
        router.route(Self.event("finished", seq: 4, ["outcome": "succeeded", "ending": "completed"]))
        await Task.yield(); await Task.yield()
        #expect(router.isFinished(Self.taskID))
        #expect(calls.fetched == [Self.taskID])
    }

    @Test func withoutTaskReceiptNothingIsFetched() async {
        let (router, calls) = Self.router(receipts: false)
        router.route(Self.event("finished", seq: 1))
        await Task.yield(); await Task.yield()
        #expect(router.isFinished(Self.taskID) && calls.fetched.isEmpty)
    }

    @Test func amendedRefreshes() async {
        let (router, calls) = Self.router()
        router.route(Self.event("finished", seq: 1))
        router.route(Self.event("updated", seq: 2, ["amended": true]))
        router.route(Self.event("updated", seq: 3, ["amended": false]))
        await Task.yield(); await Task.yield()
        #expect(calls.refreshed == [Self.taskID])
    }

    @Test func nonTaskDomainIsNotConsumed() {
        let (router, _) = Self.router()
        #expect(!router.route(IPCSystemEvent(domain: "session", action: "updated", payload: [:], seq: 3)))
        #expect(router.route(IPCSystemEvent(domain: "task", action: "started", payload: ["task_id": "nope"], seq: nil)))
    }

    @Test func fetchFailureYieldsNothing() async throws {
        let center = ReceiptCenter()
        let service = FakeTaskService()
        var delivered: [TaskReceipt] = []
        center.service = { service }
        center.deliverFinished = { delivered.append($0) }
        await center.fetchFinished(taskID: Self.taskID)
        #expect(delivered.isEmpty && service.receiptCalls == [Self.task])
        service.receipt = try ReceiptWireMapperTests.fixture()
        await center.fetchFinished(taskID: Self.taskID)
        #expect(delivered.map(\.id) == [Self.taskID])
        #expect(delivered.first?.sentence == "Moved 2 invoices into 1 folder and moved 1 installer to the Trash.")
    }

    @Test func aReceiptLandsOnTheRunItStartedUnder() throws {
        let center = ReceiptCenter()
        let run = UUID()
        center.currentRunRowID = { UUID() }  // a later run is on screen by the time it finishes
        center.noteTaskStarted(taskID: Self.taskID, runRowID: run)
        let receipt = try #require(ReceiptWireMapper.receipt(try ReceiptWireMapperTests.fixture(),
                                                             builder: ReceiptWireMapperTests.builder))
        center.taskFinished(receipt)
        #expect(center.receipt(forRun: run)?.id == Self.taskID)
    }
}
