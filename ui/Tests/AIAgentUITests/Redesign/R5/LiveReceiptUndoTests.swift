import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private final class ReceiptUndoFixture: ReceiptUndoService {
    var wire: IPCTaskReceipt
    var checks: [String] = []
    var requests: [[String]] = []
    var reply: IPCFilesUndoResult?
    var afterUndo: IPCTaskReceipt?

    init() throws {
        wire = try Self.receipt()
    }

    static func receipt(undoneFirst: Bool = false) throws -> IPCTaskReceipt {
        try ReceiptWireMapperTests.fixture { record in
            var ops = record["operations"] as! [[String: Any]]
            for i in ops.indices {
                ops[i]["undo"] = ["state": "available"]
            }
            if undoneFirst {
                ops[0]["status"] = "undone"
                ops[0]["undo"] = ["state": "undone"]
                ops[1]["undo"] = ["state": "unavailable", "reason": "occupied"]
                var counts = record["counts"] as! [String: Any]
                counts["undone"] = 1
                record["counts"] = counts
            }
            record["operations"] = ops
        }
    }

    func taskList(sessionID: String?, beforeMs: Int64?, limit: Int) async throws -> IPCTaskListResult {
        throw IPCRequestError.invalidPayload("unexpected list")
    }

    func taskReceipt(taskID: String, checkUndo: Bool) async throws -> IPCTaskReceipt {
        #expect(checkUndo)
        checks.append(taskID)
        return wire
    }

    func filesUndo(taskID: String, opIDs: [String]) async throws -> IPCFilesUndoResult {
        #expect(taskID == wire.taskID)
        requests.append(opIDs)
        if let afterUndo { wire = afterUndo }
        guard let reply else { throw IPCRequestError.timeout(method: "files.undo") }
        return reply
    }
}

@MainActor
struct LiveReceiptUndoTests {
    @Test func checksReceiptOnceAndReconcilesPartialReversalByID() async throws {
        let service = try ReceiptUndoFixture()
        let backend = LiveUndoBackend { service }
        let receipt = try #require(ReceiptWireMapper.receipt(service.wire, builder: ReceiptBuilder()))
        let model = ReceiptModel(receipt: receipt, journal: Journal(undoBackend: backend))
        let targets = Array(receipt.operations.prefix(2))
        let ids = targets.compactMap(\.wireID)
        service.afterUndo = try ReceiptUndoFixture.receipt(undoneFirst: true)
        service.reply = IPCFilesUndoResult(taskID: service.wire.taskID, results: [
            .init(opID: ids[1], status: "cant_undo", reason: "occupied", error: nil),
            .init(opID: ids[0], status: "undone", reason: nil, error: nil),
        ], outcome: "succeeded", undoneAtMs: nil, counts: service.wire.counts)
        await model.refreshEligibility()
        #expect(service.checks == [service.wire.taskID])
        await model.undo(targets)
        #expect(service.requests == [ids])
        #expect(service.checks.count == 2)
        #expect(model.receipt.operations[0].status == .undone)
        #expect(model.receipt.counts?.undone == 1)
        #expect(model.receipt.operations[1].status == .done)
        #expect(model.eligibility[targets[1].id] == .cantUndo(reason: UndoReason.occupied.cantUndoText))
        #expect(model.receipt.outcome == .succeeded)
    }

    @Test func neverDispatchesAnOperationFromAnotherTaskOrTrustsMissingRows() async throws {
        let service = try ReceiptUndoFixture()
        let journal = Journal(undoBackend: LiveUndoBackend { service })
        let receipt = try #require(ReceiptWireMapper.receipt(service.wire, builder: ReceiptBuilder()))
        journal.append(receipt.operations, toTask: receipt.id)
        let op = receipt.operations[0]
        _ = await journal.undo([op], inTask: UUID())
        #expect(service.requests.isEmpty)
        service.reply = IPCFilesUndoResult(taskID: service.wire.taskID, results: [],
                                           outcome: "succeeded", undoneAtMs: nil, counts: service.wire.counts)
        let rejected = await journal.undo([op], inTask: receipt.id)
        #expect(rejected.first?.outcome == .failed(reason: LiveUndoBackend.unknownResult))
        #expect(journal.operations(for: receipt.id)[0].status == .done)
        let wrong = await journal.check(receipt.operations, inTask: UUID())
        #expect(wrong.receipt == nil)
    }

    @Test func lostReplyRefreshesTheReceiptWithoutRetryingTheMutation() async throws {
        let service = try ReceiptUndoFixture()
        let receipt = try #require(ReceiptWireMapper.receipt(service.wire, builder: ReceiptBuilder()))
        let model = ReceiptModel(receipt: receipt, journal: Journal(undoBackend: LiveUndoBackend { service }))
        service.afterUndo = try ReceiptUndoFixture.receipt(undoneFirst: true)
        await model.refreshEligibility()
        await model.undo([receipt.operations[0]])
        #expect(service.requests.count == 1)
        #expect(model.receipt.operations[0].status == .undone)
    }
}
