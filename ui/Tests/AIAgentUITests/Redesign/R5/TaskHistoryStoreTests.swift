import Combine
import Foundation
import Testing
@testable import AIAgentApp

/// Task History from `task.list` (BACKEND.md R5): pages newest first, host facts only, and the
/// honest empty state on a backend without the method.
@MainActor
@Suite struct TaskHistoryStoreTests {
    static func page(_ ids: [Int], next: Int64?, retention: String = "days30", store: String = "ok", taskID: String? = nil) throws -> IPCTaskListResult {
        let zero = ["planned", "performed", "moved", "renamed", "copied", "trashed", "created", "skipped", "locked",
                    "kept", "folders", "undone", "undo_eligible", "commands", "commands_failed", "approvals",
                    "approvals_denied", "notes_created", "problems", "failed_calls"].reduce(into: [String: Int]()) { $0[$1] = 0 }
        let tasks: [[String: Any]] = ids.map { n in
            ["task_id": taskID ?? ("task-" + String(format: "%032x", n)), "origin": "prompt", "session_id": "s", "title": "Task \(n)",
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
        #expect(store.retention == .days90 && store.storage == .ok)
        service.list = try Self.page([2, 1], next: nil, store: "damaged")
        await store.loadMore()
        #expect(store.items.map(\.title) == ["Task 3", "Task 2", "Task 1"])  // no duplicate row
        #expect(service.listCalls.map(\.beforeMs) == [nil, 2_000] && store.storage == .damaged)
        await store.loadMore()  // no next page: nothing asked
        #expect(service.listCalls.count == 2)
    }

    @Test func failedOlderPageRetriesItsCursorAndKeepsExistingRows() async throws {
        let service = FakeTaskService()
        let store = TaskHistoryStore(service: { service }, isAvailable: { true })
        service.list = try Self.page([2], next: 2_000)
        await store.refresh()
        service.list = nil
        await store.loadMore()
        #expect(store.state == .loaded && store.pageFailed && store.items.map(\.title) == ["Task 2"])
        service.list = try Self.page([1], next: nil)
        await store.loadMore()
        #expect(!store.pageFailed && store.items.map(\.title) == ["Task 2", "Task 1"])
        #expect(service.listCalls.map(\.beforeMs) == [nil, 2_000, 2_000])
    }

    @Test func disconnectedOlderPageCanBeRetriedAfterReconnect() async throws {
        let service = FakeTaskService()
        var connected = true
        let store = TaskHistoryStore(service: { connected ? service : nil }, isAvailable: { connected })
        service.list = try Self.page([2], next: 2_000)
        await store.refresh()
        connected = false
        await store.loadMore()
        #expect(store.pageFailed && store.nextBeforeMs == 2_000 && store.items.count == 1)
        connected = true
        service.list = try Self.page([1], next: nil)
        await store.loadMore()
        #expect(!store.pageFailed && store.items.count == 2)
        #expect(service.listCalls.map(\.beforeMs) == [nil, 2_000])
    }

    @Test func newerRefreshSupersedesPendingOlderPage() async throws {
        let service = FakeTaskService()
        let store = TaskHistoryStore(service: { service }, isAvailable: { true })
        service.list = try Self.page([2], next: 2_000)
        await store.refresh()
        let (requests, observer) = AsyncStream<CheckedContinuation<IPCTaskListResult, Never>>.makeStream()
        service.listResponse = { before in
            if before == nil { return try Self.page([3], next: 3_000) }
            return await withCheckedContinuation { observer.yield($0) }
        }
        let first = Task { await store.loadMore() }
        var iterator = requests.makeAsyncIterator()
        let wait = try #require(await iterator.next())
        await store.loadMore()  // a duplicate click during the pending fetch
        await store.refresh()
        wait.resume(returning: try Self.page([1], next: nil))
        await first.value
        #expect(store.items.map(\.title) == ["Task 3"] && store.nextBeforeMs == 3_000)
        #expect(service.listCalls.map(\.beforeMs) == [nil, 2_000, nil] && !store.loadingMore)
    }

    @Test func liveCompletionSurvivesAnInFlightFirstPage() async throws {
        let service = FakeTaskService()
        let store = TaskHistoryStore(service: { service }, isAvailable: { true })
        let (requests, observer) = AsyncStream<CheckedContinuation<IPCTaskListResult, Never>>.makeStream()
        service.listResponse = { _ in await withCheckedContinuation { observer.yield($0) } }
        let refresh = Task { await store.refresh() }
        var iterator = requests.makeAsyncIterator()
        let pending = try #require(await iterator.next())
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        store.recordReceipt(receipt)
        pending.resume(returning: try Self.page([2], next: nil))
        await refresh.value
        #expect(store.items.map(\.title) == [receipt.title, "Task 2"])
        #expect(service.listCalls.count == 1)
    }

    @Test func undoAmendsHistoryEvenWhenAnOlderListOrReceiptArrivesLater() async throws {
        let service = FakeTaskService()
        let store = TaskHistoryStore(service: { service }, isAvailable: { true })
        let center = ReceiptCenter()
        let subscription = center.historyUpdates.sink { store.recordReceipt($0) }
        defer { subscription.cancel() }
        let original = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        let taskID = WireID.hex(original.id, prefix: "task-")
        let previous = try Self.page([1], next: nil, taskID: taskID)
        service.list = previous
        await store.refresh()
        #expect(store.items.first?.outcome == .succeeded)
        let (requests, observer) = AsyncStream<CheckedContinuation<IPCTaskListResult, Never>>.makeStream()
        service.listResponse = { _ in await withCheckedContinuation { observer.yield($0) } }
        let refresh = Task { await store.refresh() }
        var iterator = requests.makeAsyncIterator()
        let pending = try #require(await iterator.next())

        var amended = original
        amended.outcome = .undone
        let actions = center.actions(for: original, placement: .window)
        let completed = try #require(actions.undoCompleted)
        completed(amended)
        store.present(nil)
        #expect(store.items.map(\.outcome) == [.undone])
        pending.resume(returning: previous)
        await refresh.value
        #expect(store.items.map(\.outcome) == [.undone])

        // An older receipt refresh can also finish after the undo.
        service.receipt = try ReceiptWireMapperTests.fixture { $0["task_id"] = taskID }
        center.service = { service }
        await center.refresh(original.id)
        #expect(center.receipt(id: original.id)?.outcome == .undone)
        #expect(store.items.map(\.outcome) == [.undone])
    }

    @Test func unavailableStorageStillListsLiveRowsAndCanRecover() async throws {
        let service = FakeTaskService()
        let store = TaskHistoryStore(service: { service }, isAvailable: { true })
        service.list = try Self.page([2], next: nil, store: "unavailable")
        await store.refresh()
        #expect(store.state == .loaded && store.storage == .unavailable && store.items.count == 1)
        service.list = try Self.page([2, 1], next: nil)
        await store.refresh()
        #expect(store.storage == .ok && store.items.count == 2)
    }

    @Test func presentingTheSameTaskAgainUsesTheRequestedViewState() {
        let store = TaskHistoryStore(service: { nil }, isAvailable: { false })
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        store.present(receipt)
        let first = store.presentationID
        store.present(receipt, state: ReceiptViewState(confirmingUndoAll: true))
        #expect(store.selectedReceipt?.id == receipt.id && store.presentationID != first)
        #expect(store.presentationState.confirmingUndoAll)
        store.present(nil)
        #expect(store.selectedReceipt == nil && !store.presentationState.confirmingUndoAll)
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
