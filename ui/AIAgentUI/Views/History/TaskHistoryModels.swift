//
//  TaskHistoryModels.swift
//  AIAgentUI
//
//  T10 · Task History sidebar rows. A row is a finished task the backend reported (one
//  receipt). Production has no task list yet: STUB(T10): BACKEND.md R5 `task.list`, so
//  the live window shows an honest empty state. Fixture rows exist only in DEBUG for
//  Previews and tests.
//

import Foundation

struct TaskHistoryItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let outcome: TaskOutcome
    let startedAt: Date
    /// The short summary after the time ("Succeeded", "24 changes", "Stopped at step 2").
    let detail: String

    init(id: UUID, title: String, outcome: TaskOutcome, startedAt: Date, detail: String) {
        self.id = id
        self.title = title
        self.outcome = outcome
        self.startedAt = startedAt
        self.detail = detail
    }

    /// A row for a receipt on screen: "10:40 · Succeeded".
    init(receipt: TaskReceipt) {
        self.init(id: receipt.id, title: receipt.title, outcome: receipt.outcome, startedAt: receipt.startedAt,
                  detail: ReceiptOutcomeStyle(outcome: receipt.outcome).label)
    }

    /// `history`, with `receipt` listed (and its row up to date) whether or not the caller
    /// had it. Newest first.
    static func listing(_ history: [TaskHistoryItem], including receipt: TaskReceipt) -> [TaskHistoryItem] {
        var items = history.filter { $0.id != receipt.id }
        items.append(TaskHistoryItem(receipt: receipt))
        return items.sorted { $0.startedAt > $1.startedAt }
    }
}

/// Today / Yesterday / This Week / Earlier.
struct TaskHistoryGroup: Identifiable, Equatable, Sendable {
    let title: String
    let items: [TaskHistoryItem]
    var id: String { title }
}

enum TaskHistoryGrouping {
    /// Groups newest first. "This Week" is the six days before yesterday.
    static func groups(_ items: [TaskHistoryItem], clock: ReceiptClock) -> [TaskHistoryGroup] {
        let calendar = clock.calendar
        let today = calendar.startOfDay(for: clock.now())
        var buckets: [String: [TaskHistoryItem]] = [:]
        let order = ["Today", "Yesterday", "This Week", "Earlier"]
        for item in items.sorted(by: { $0.startedAt > $1.startedAt }) {
            let day = calendar.startOfDay(for: item.startedAt)
            let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            let key = days <= 0 ? "Today" : days == 1 ? "Yesterday" : days < 7 ? "This Week" : "Earlier"
            buckets[key, default: []].append(item)
        }
        return order.compactMap { key in buckets[key].map { TaskHistoryGroup(title: key, items: $0) } }
    }

    /// "10:40 · Succeeded" today and yesterday, "Tue · …" this week, "19 Oct · …" earlier.
    static func meta(_ item: TaskHistoryItem, group: String, clock: ReceiptClock) -> String {
        let when: String
        switch group {
        case "Today", "Yesterday": when = clock.time(item.startedAt)
        case "This Week": when = clock.weekday(item.startedAt)
        default: when = clock.dayMonth(item.startedAt)
        }
        return "\(when) · \(item.detail)"
    }

    static func filter(_ items: [TaskHistoryItem], query: String) -> [TaskHistoryItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }
}

enum TaskHistorySource {
    /// Production rows. STUB(T10): BACKEND.md R5 — there is no `task.list` IPC yet, so
    /// there are no finished tasks to list. Never fill this with fixtures.
    static let live: [TaskHistoryItem] = []
}

#if DEBUG
extension RedesignFixtures {
    /// The Task History rows from Receipt.logic.md `hist` (Tidy Downloads is the receipt).
    static var taskHistory: [TaskHistoryItem] {
        [
            TaskHistoryItem(id: id(9001), title: "Summarize PHYS 210 syllabus", outcome: .succeeded,
                            startedAt: today(9, 12), detail: "1 note"),
            TaskHistoryItem(id: id(9002), title: "Rename lab photos by date", outcome: .succeeded,
                            startedAt: today(8, 30), detail: "24 changes"),
            TaskHistoryItem(id: id(9003), title: "Find duplicate photos", outcome: .partlySucceeded,
                            startedAt: date(2026, 10, 22, 16, 5), detail: "112 changes, 4 skipped"),
            TaskHistoryItem(id: id(9004), title: "Back up thesis drafts", outcome: .failed,
                            startedAt: date(2026, 10, 22, 11, 20), detail: "Lost network drive"),
            TaskHistoryItem(id: id(9005), title: "Clear Xcode caches", outcome: .stoppedByYou,
                            startedAt: date(2026, 10, 20, 14, 0), detail: "Stopped at step 2"),
            TaskHistoryItem(id: id(9006), title: "Sort Desktop screenshots", outcome: .undone,
                            startedAt: date(2026, 10, 19, 15, 0), detail: "61 changes undone"),
        ]
    }
}
#endif
