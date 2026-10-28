import Foundation
import Testing
@testable import AIAgentApp

/// Task History from `task.list` (BACKEND.md R5): pages newest first, host facts only, and the
/// honest empty state on a backend without the method.
@MainActor
@Suite struct TaskHistoryStoreTests {
    static func page(_ ids: [Int], next: Int64?, retention: String = "days30", store: String = "ok") throws -> IPCTaskListResult {
        let zero = ["planned", "performed", "moved", "renamed", "copied", "trashed", "created", "skipped", "locked",
                    "kept", "folders", "undone", "undo_eligible", "commands", "commands_failed", "approvals",
                    "approvals_denied", "notes_created", "problems", "failed_calls"].reduce(into: [String: Int]()) { $0[$1] = 0 }
        let tasks: [[String: Any]] = ids.map { n in
            ["task_id": "task-" + String(format: "%032x", n), "origin": "prompt", "session_id": "s", "title": "Task \(n)",
             "mode": "direct", "state": "finished", "outcome": "succeeded", "started_at_ms": 1_000 * n, "counts": zero]
        }
        let object: [String: Any] = ["tasks": tasks, "next_before_ms": next.map { $0 as Any } ?? NSNull(),
                                     "retention": retention, "store": store]
        return try JSONDecoder().decode(IPCTaskListResult.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func paginatesWithNextBeforeMs() async throws {
        let service = FakeTaskService()
        let store = TaskHistoryStore(service: { service }, isAvailable: { true })
        service.list = try Self.page([3, 2], next: 2_000, retention: "days90")
        await store.refresh()
        #expect(store.state == .loaded && store.items.map(\.title) == ["Task 3", "Task 2"])
        #expect(store.retention == .days90 && !store.storeDamaged)
        service.list = try Self.page([2, 1], next: nil, store: "damaged")
        await store.loadMore()
        #expect(store.items.map(\.title) == ["Task 3", "Task 2", "Task 1"])  // no duplicate row
        #expect(service.listCalls.map(\.beforeMs) == [nil, 2_000] && store.storeDamaged)
        await store.loadMore()  // no next page: nothing asked
        #expect(service.listCalls.count == 2)
    }

    @Test func unavailableOnOldBackend() async {
        let service = FakeTaskService()
        let store = TaskHistoryStore(service: { service }, isAvailable: { false })
        await store.refresh()
        #expect(store.state == .unavailable && store.items.isEmpty && service.listCalls.isEmpty)
    }

    @Test func aFailedLoadSaysSoAndKeepsNothingMadeUp() async {
        let service = FakeTaskService()
        let store = TaskHistoryStore(service: { service }, isAvailable: { true })
        await store.refresh()
        #expect(store.state == .failed(TaskHistoryStore.failedText) && store.items.isEmpty)
    }
}
