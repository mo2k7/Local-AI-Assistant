import Foundation
import Testing
@testable import AIAgentApp

/// The backend's receipt (`task.receipt`) → the app's read model (BACKEND.md R5). The fixture
/// is docs/redesign-protocol.md §15's example (test_redesign_protocol_doc.py keeps them equal).
@MainActor
@Suite struct ReceiptWireMapperTests {
    static var fixtureURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../../tests/fixtures/redesign/task_receipt.json").standardized
    }

    static func fixture(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> IPCTaskReceipt {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any])
        change(&object)
        return try JSONDecoder().decode(IPCTaskReceipt.self, from: JSONSerialization.data(withJSONObject: object))
    }

    static let builder = ReceiptBuilder(now: Date(timeIntervalSince1970: 1_792_746_200), calendar: Calendar(identifier: .gregorian),
                                        locale: Locale(identifier: "en_US"))

    @Test func decodesDocExampleReceipt() throws {
        let receipt = try #require(ReceiptWireMapper.receipt(try Self.fixture(), builder: Self.builder))
        #expect(receipt.title == "Tidy Downloads" && receipt.outcome == .succeeded)
        #expect(receipt.wireID == "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b")
        #expect(receipt.operations.map(\.kind) == [.move, .move, .trash])
        #expect(receipt.operations.allSatisfy { $0.undo?.state == .available && $0.undo?.checkedAt != nil })
        #expect(receipt.commands.first?.runID == "shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10")
        #expect(receipt.commands.first?.exitCode == 0 && receipt.commands.first?.status == .ok)
        #expect(receipt.approvals.first?.decision == .allowOnce && receipt.approvals.first?.risk == .high)
        #expect(receipt.sentence == "Moved 2 invoices into 1 folder and moved 1 installer to the Trash.")
        #expect(receipt.counts?.planned == 3 && !receipt.operationsTruncated && !receipt.usageRecorded)
    }

    @Test func wireIDsMapToStableUUIDs() throws {
        let task = "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b"
        let id = try #require(WireID.uuid(task, prefix: "task-"))
        #expect(WireID.hex(id, prefix: "task-") == task)
        #expect(WireID.uuid("shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10", prefix: "shell-") != nil)
        #expect(WireID.uuid("task-xyz", prefix: "task-") == nil)
        #expect(WireID.uuid(task, prefix: "op-") == nil)
    }

    @Test func unknownKindDropsOnlyThatEntry() throws {
        let wire = try Self.fixture { object in
            var ops = object["operations"] as! [[String: Any]]
            ops[0]["kind"] = "teleport"
            object["operations"] = ops
        }
        let receipt = try #require(ReceiptWireMapper.receipt(wire, builder: Self.builder))
        #expect(receipt.operations.count == 2)
        #expect(receipt.detailLimitText(for: .changes) == "This receipt includes details for 2 of 3 entries.")
    }

    @Test func cantUndoNoteComesFromReason() throws {
        let op = IPCFileOp(opID: "op-" + String(repeating: "a", count: 32), kind: "move", source: "/a", destination: "/b",
                           status: "cantUndo", note: nil, step: 1, planID: nil, cause: "op", atMs: 0,
                           undo: IPCUndoState(state: "unavailable", untilMs: 10, reason: "occupied", checkedAtMs: nil))
        let mapped = try #require(ReceiptWireMapper.operation(op))
        #expect(mapped.note == UndoReason.occupied.cantUndoText)
        #expect(mapped.undo?.reason == .occupied && mapped.undo?.state == .unavailable)
    }

    @Test func hostOutcomeDrivesSentence() throws {
        let wire = try Self.fixture { object in
            object["outcome"] = "stoppedByYou"
            object["stopped_at_step"] = 2
        }
        let receipt = try #require(ReceiptWireMapper.receipt(wire, builder: Self.builder))
        #expect(receipt.outcome == .stoppedByYou)
        #expect(receipt.sentence.hasPrefix("You stopped at step 2."))
    }

    @Test func truncatedReceiptUsesCounts() throws {
        let wire = try Self.fixture { object in
            var counts = object["counts"] as! [String: Any]
            counts["moved"] = 12; counts["performed"] = 13; counts["planned"] = 13; counts["folders"] = 2
            object["counts"] = counts
            object["operations_dropped"] = 10
        }
        let receipt = try #require(ReceiptWireMapper.receipt(wire, builder: Self.builder))
        #expect(receipt.operationsTruncated)
        let model = ReceiptModel(receipt: receipt, journal: Journal(undoBackend: InMemoryUndoBackend()))
        #expect(model.changedCount == 13)
        #expect(model.exportText.markdown.contains("This receipt includes details for 3 of 13 entries."))
        #expect(receipt.sentence == "Moved 12 files into 2 folders and moved 1 file to the Trash.")
    }

    @Test func missingDetailsKeepTheirTabsAndExplainTheLimit() throws {
        let wire = try Self.fixture { object in
            object["commands"] = []
            object["commands_dropped"] = 4
            object["approvals"] = []
            object["approvals_dropped"] = 2
            object["created"] = []
            object["created_dropped"] = 1
        }
        let receipt = try #require(ReceiptWireMapper.receipt(wire, builder: Self.builder))
        let model = ReceiptModel(receipt: receipt, journal: Journal(undoBackend: InMemoryUndoBackend()))
        #expect(model.tabs.map(\.count) == ["3", "4", "2", "1", nil])
        model.tab = .created
        #expect(model.visibleTab == .created)
        #expect(receipt.detailLimitText(for: .created) == "This receipt includes details for 0 of 1 entry.")
    }

    @Test func runningReceiptIsNotBuilt() throws {
        let wire = try Self.fixture { object in
            object["outcome"] = NSNull(); object["state"] = "running"
        }
        #expect(ReceiptWireMapper.receipt(wire, builder: Self.builder) == nil)
    }

    @Test func historyDetailsPerOutcome() throws {
        func summary(_ outcome: String?, counts: [String: Int] = [:], stopped: Int? = nil,
                     problem: String? = nil) throws -> IPCTaskSummary {
            var all: [String: Int] = [:]
            for key in ["planned", "performed", "moved", "renamed", "copied", "trashed", "created", "skipped",
                        "locked", "kept", "folders", "undone", "undo_eligible", "commands", "commands_failed",
                        "approvals", "approvals_denied", "notes_created", "problems", "failed_calls"] { all[key] = 0 }
            all.merge(counts) { $1 }
            var object: [String: Any] = [
                "task_id": "task-" + String(repeating: "b", count: 32), "origin": "prompt", "session_id": "s",
                "title": "T", "mode": "direct", "state": outcome == nil ? "running" : "finished",
                "started_at_ms": 0, "counts": all]
            object["outcome"] = outcome ?? NSNull()
            object["stopped_at_step"] = stopped ?? NSNull()
            object["first_problem_title"] = problem ?? NSNull()
            return try JSONDecoder().decode(IPCTaskSummary.self, from: JSONSerialization.data(withJSONObject: object))
        }
        #expect(ReceiptWireMapper.historyItem(try summary("succeeded", counts: ["performed": 24]))?.detail == "24 changes")
        #expect(ReceiptWireMapper.historyItem(try summary("succeeded", counts: ["performed": 1]))?.detail == "1 change")
        #expect(ReceiptWireMapper.historyItem(try summary("succeeded", counts: ["notes_created": 1]))?.detail == "1 note")
        #expect(ReceiptWireMapper.historyItem(try summary("succeeded"))?.detail == "Succeeded")
        #expect(ReceiptWireMapper.historyItem(try summary("partlySucceeded", counts: ["performed": 3, "skipped": 1, "kept": 1]))?.detail
                == "3 changes, 2 skipped")
        #expect(ReceiptWireMapper.historyItem(try summary("failed", problem: "Ran out of time"))?.detail == "Ran out of time")
        #expect(ReceiptWireMapper.historyItem(try summary("stoppedByYou", stopped: 2))?.detail == "Stopped at step 2")
        #expect(ReceiptWireMapper.historyItem(try summary("undone", counts: ["undone": 3]))?.detail == "3 changes undone")
        #expect(ReceiptWireMapper.historyItem(try summary(nil)) == nil)  // running: shown live in the timeline
    }

    @Test func undoneSentenceSaysCouldntWhenNotMoved() {
        func op(_ status: FileOperation.Status, reason: UndoReason? = nil) -> FileOperation {
            FileOperation(id: UUID(), kind: .move, source: "/a/x", destination: "/b/x", status: status, note: nil,
                          undo: reason.map { OperationUndoState(state: .unavailable, until: nil, reason: $0, checkedAt: nil) })
        }
        let builder = Self.builder
        let moved = ReceiptFacts(operations: [op(.undone), op(.cantUndo, reason: .changed)], plannedChangeCount: 2,
                                 undoneAt: builder.now)
        #expect(builder.sentence(for: moved).contains("; 1 file had moved since"))
        let occupied = ReceiptFacts(operations: [op(.undone), op(.cantUndo, reason: .occupied)], plannedChangeCount: 2,
                                    undoneAt: builder.now)
        #expect(builder.sentence(for: occupied).contains("; 1 couldn\u{2019}t be undone"))
    }

    @Test func givenOutcomeOverridesComputed() {
        let facts = ReceiptFacts(operations: [], plannedChangeCount: 0)
        #expect(Self.builder.sentence(for: facts, outcome: .stoppedByYou) == "You stopped this task. Nothing was changed.")
        #expect(Self.builder.receipt(id: UUID(), title: "T", facts: facts,
                                     usage: Usage(model: "", tokensIn: 0, tokensOut: 0, duration: 0, stepsRun: 0,
                                                  stepsTotal: 0, mode: .direct, deepThink: false),
                                     startedAt: Date(), endedAt: nil, outcome: .failed).outcome == .failed)
    }
}
