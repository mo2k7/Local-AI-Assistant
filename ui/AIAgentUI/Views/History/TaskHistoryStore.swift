//
//  TaskHistoryStore.swift
//  AIAgentUI
//
//  Task History from the backend (`task.list`, BACKEND.md R5): newest first, a page at a time.
//  Rows are host facts (title, outcome, counts, the host's problem title); a backend without
//  `task.list` leaves the window's honest empty state.
//

import Foundation

@MainActor
final class TaskHistoryStore: ObservableObject {
    enum State: Equatable { case unavailable, loading, loaded, failed(String) }
    enum Storage: String { case ok, damaged, unavailable }

    static let shared = TaskHistoryStore(service: { AppState.shared.taskService },
                                         isAvailable: { AppState.shared.supportsBackendFeature("task.list") })
    static let pageSize = 50
    static let failedText = "Couldn\u{2019}t load your task history. Try again in a moment."

    @Published private(set) var items: [TaskHistoryItem] = []
    @Published private(set) var state: State = .unavailable
    @Published private(set) var retention: ReceiptRetention?
    @Published private(set) var storage: Storage = .unavailable
    @Published private(set) var nextBeforeMs: Int64?
    @Published private(set) var loadingMore = false
    @Published private(set) var pageFailed = false
    @Published private(set) var selectedReceipt: TaskReceipt?
    private(set) var presentationState = ReceiptViewState()
    @Published private(set) var presentationID = 0
    struct FailedOpen {
        let taskID: UUID
        let state: ReceiptViewState
    }
    @Published var failedOpen: FailedOpen?
    private var generation = 0
    private var finishedDuringRefresh: [UUID: TaskHistoryItem] = [:]

    private let service: @MainActor () -> (any TaskListing)?
    private let isAvailable: @MainActor () -> Bool

    init(service: @escaping @MainActor () -> (any TaskListing)?, isAvailable: @escaping @MainActor () -> Bool) {
        self.service = service
        self.isAvailable = isAvailable
    }

    /// Opening the same receipt again can request a different tab or an Undo All confirmation.
    func present(_ receipt: TaskReceipt?, state: ReceiptViewState = .init()) {
        selectedReceipt = receipt
        presentationState = state
        presentationID += 1
    }

    /// Reload the newest page, even when an older request is still pending.
    func refresh() async {
        generation += 1
        let generation = self.generation
        loadingMore = false
        pageFailed = false
        guard isAvailable(), let service = service() else {
            items = []
            retention = nil
            storage = .unavailable
            finishedDuringRefresh.removeAll()
            nextBeforeMs = nil
            state = .unavailable
            return
        }
        state = .loading
        defer { if generation == self.generation { finishedDuringRefresh.removeAll() } }
        do {
            let page = try await service.taskList(sessionID: nil, beforeMs: nil, limit: Self.pageSize)
            guard generation == self.generation else { return }
            apply(page, replacing: true)
        } catch {
            if generation == self.generation { state = .failed(Self.failedText) }
        }
    }

    /// A refresh supersedes pending older pages. Repeated clicks only request one page.
    func loadMore() async {
        guard state == .loaded, !loadingMore, let before = nextBeforeMs else { return }
        guard isAvailable(), let service = service() else {
            pageFailed = true
            return
        }
        let generation = self.generation
        loadingMore = true
        pageFailed = false
        defer { if generation == self.generation { loadingMore = false } }
        do {
            let page = try await service.taskList(sessionID: nil, beforeMs: before, limit: Self.pageSize)
            guard generation == self.generation else { return }
            apply(page, replacing: false)
        } catch {
            if generation == self.generation { pageFailed = true }
        }
    }

    func recordFinished(_ receipt: TaskReceipt) {
        guard state != .unavailable else { return }
        if state == .loading { finishedDuringRefresh[receipt.id] = TaskHistoryItem(receipt: receipt) }
        items = TaskHistoryItem.listing(items, including: receipt)
    }

    private func apply(_ page: IPCTaskListResult, replacing: Bool) {
        let rows = page.tasks.compactMap(ReceiptWireMapper.historyItem)
        if replacing {
            // A task can finish while the host's older snapshot is in flight.
            let known = Set(rows.map(\.id))
            let recent = finishedDuringRefresh.values.filter { !known.contains($0.id) }
            items = (rows + recent).sorted { $0.startedAt > $1.startedAt }
        } else {
            var known = Set(items.map(\.id))
            items += rows.filter { known.insert($0.id).inserted }
        }
        nextBeforeMs = page.nextBeforeMs
        retention = ReceiptRetention(rawValue: page.retention)
        storage = Storage(rawValue: page.store) ?? .unavailable
        state = .loaded
    }
}
