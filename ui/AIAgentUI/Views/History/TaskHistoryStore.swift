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

    static let shared = TaskHistoryStore(service: { AppState.shared.taskService },
                                         isAvailable: { AppState.shared.supportsBackendFeature("task.list") })
    static let pageSize = 50
    static let failedText = "Couldn\u{2019}t load your task history. Try again in a moment."

    @Published private(set) var items: [TaskHistoryItem] = []
    @Published private(set) var state: State = .unavailable
    @Published private(set) var retention: ReceiptRetention?
    @Published private(set) var storeDamaged = false
    private(set) var nextBeforeMs: Int64?

    private let service: @MainActor () -> (any TaskListing)?
    private let isAvailable: @MainActor () -> Bool

    init(service: @escaping @MainActor () -> (any TaskListing)?, isAvailable: @escaping @MainActor () -> Bool) {
        self.service = service
        self.isAvailable = isAvailable
    }

    /// The newest page again (the window opened, or a task finished).
    func refresh() async {
        guard isAvailable(), let service = service() else {
            items = []; nextBeforeMs = nil; state = .unavailable
            return
        }
        if items.isEmpty { state = .loading }
        do {
            apply(try await service.taskList(sessionID: nil, beforeMs: nil, limit: Self.pageSize), replacing: true)
        } catch {
            state = .failed(Self.failedText)
        }
    }

    /// The next older page, when there is one.
    func loadMore() async {
        guard state == .loaded, let before = nextBeforeMs, isAvailable(), let service = service() else { return }
        do {
            apply(try await service.taskList(sessionID: nil, beforeMs: before, limit: Self.pageSize), replacing: false)
        } catch {
            state = .failed(Self.failedText)
        }
    }

    private func apply(_ page: IPCTaskListResult, replacing: Bool) {
        let rows = page.tasks.compactMap(ReceiptWireMapper.historyItem)
        if replacing {
            items = rows
        } else {
            let known = Set(items.map(\.id))
            items += rows.filter { !known.contains($0.id) }
        }
        nextBeforeMs = page.nextBeforeMs
        retention = ReceiptRetention(rawValue: page.retention)
        storeDamaged = page.store == "damaged"
        state = .loaded
    }
}
