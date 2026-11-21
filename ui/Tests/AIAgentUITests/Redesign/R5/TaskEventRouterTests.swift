import Foundation
import Testing
@testable import AIAgentApp

@MainActor
final class FakeTaskService: TaskListing {
    var listResponse: (@MainActor (Int64?) async throws -> IPCTaskListResult)?
    var receipt: IPCTaskReceipt?
    var list: IPCTaskListResult?
    private(set) var receiptCalls: [String] = []
    private(set) var listCalls: [(sessionID: String?, beforeMs: Int64?, limit: Int)] = []

    func taskList(sessionID: String?, beforeMs: Int64?, limit: Int) async throws -> IPCTaskListResult {
        listCalls.append((sessionID, beforeMs, limit))
        if let listResponse { return try await listResponse(beforeMs) }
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
        router.noteStarted = { id, _ in calls.started.append(id) }
        return (router, calls)
    }

    @Test func staleSeqIsDropped() async {
        let (router, calls) = Self.router()
        #expect(router.route(Self.event("started", seq: 2, ["request_id": "request-1"])))
        #expect(router.route(Self.event("started", seq: 2)))   // a repeat: consumed, ignored
        #expect(router.route(Self.event("finished", seq: 1)))  // older: consumed, ignored
        #expect(calls.started == [Self.taskID])
        #expect(!router.isFinished(Self.taskID))
        #expect(router.taskID(forRequest: "request-1") == Self.taskID)
    }

    @Test func switchingDuringSubmissionKeepsTheNextChatAndItsSendIndependent() throws {
        var preparation = PromptSubmissionState()
        let first = preparation.begin()
        let a = try #require(first)
        let duplicate = preparation.begin()
        #expect(duplicate == nil)
        #expect(!preparation.owns(a, expectedSession: "chat-a", activeSession: "chat-b"))

        preparation = PromptSubmissionState() // the owner switches while A's send is suspended
        let next = preparation.begin()
        let b = try #require(next)
        preparation.finish(a)
        #expect(preparation.owns(b, expectedSession: "chat-b", activeSession: "chat-b"))
        #expect(!preparation.owns(a, expectedSession: "chat-a", activeSession: "chat-a"))
        preparation.finish(b)
        #expect(preparation.id == nil)
    }

    @Test func overlappingChatStartsUseTheSubmittedRowsEvenWhenDeliveredOutOfOrder() {
        let router = TaskEventRouter()
        let first = UUID(), second = UUID(), superseding = UUID()
        router.noteSubmitted(rowID: first, session: "chat-a")
        router.noteSubmitted(rowID: second, session: "chat-b")
        router.noteSubmitted(rowID: superseding, session: "chat-a")

        var assigned: [UUID: UUID] = [:]
        router.noteStarted = { task, row in assigned[task] = row }
        func deliver(task: UUID, row: UUID, session: String, envelope: String? = nil) {
            let request = row.uuidString
            router.route(IPCSystemEvent(domain: "task", action: "started", payload: [
                "task_id": WireID.hex(task, prefix: "task-"), "task_seq": 1,
                "session_id": session, "request_id": request
            ], seq: nil, requestID: envelope ?? request))
        }

        let taskA = UUID(), taskB = UUID(), taskC = UUID()
        deliver(task: taskB, row: second, session: "chat-b")
        deliver(task: taskC, row: superseding, session: "chat-a")
        deliver(task: taskA, row: first, session: "chat-a", envelope: second.uuidString)
        #expect(assigned[taskA] == nil) // an inconsistent envelope doesn't consume the start
        deliver(task: taskA, row: first, session: "chat-a")
        #expect(assigned == [taskA: first, taskB: second, taskC: superseding])

        let missing = UUID()
        router.noteSubmitted(rowID: missing, session: "chat-b")
        deliver(task: UUID(), row: missing, session: "chat-a")
        router.forgetSubmitted(rowID: missing)
        deliver(task: UUID(), row: missing, session: "chat-b")
        #expect(assigned.count == 3)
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

    @Test func mismatchedReceiptIsDiscarded() async throws {
        let center = ReceiptCenter()
        let service = FakeTaskService()
        service.receipt = try ReceiptWireMapperTests.fixture()
        center.service = { service }
        var delivered: [UUID] = []
        center.deliverFinished = { delivered.append($0.id) }
        await center.fetchFinished(taskID: UUID())
        #expect(delivered.isEmpty)
    }

    @Test func receiptCommandSelectionRevealsAnEarlierRunWithFiltersCleared() {
        let navigation = AppNavigation()
        var tab: TerminalWindowTab?
        navigation.openFullWindowHandler = { tab = $0 }
        navigation.openTerminal(selectingRun: "shell-1")
        #expect(tab == .terminal && navigation.terminalRunID == "shell-1")
        var view = TerminalPanelViewState()
        view.filter = .failed
        view.query = "previous"
        view.reveal(runID: "shell-1")
        #expect(view.filter == .all && view.query.isEmpty && view.earlierOpen && view.selection == "shell-1")
        navigation.openFullWindow(tab: .timeline)
        #expect(navigation.terminalRunID == nil)
    }

    @Test func aReceiptLandsOnTheRunItStartedUnder() throws {
        let center = ReceiptCenter()
        let run = UUID()
        center.noteTaskStarted(taskID: Self.taskID, runRowID: run)
        let receipt = try #require(ReceiptWireMapper.receipt(try ReceiptWireMapperTests.fixture(),
                                                             builder: ReceiptWireMapperTests.builder))
        center.taskFinished(receipt)
        #expect(center.receipt(forRun: run)?.id == Self.taskID)
    }
}
