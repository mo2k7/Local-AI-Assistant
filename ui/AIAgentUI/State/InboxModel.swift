//
//  InboxModel.swift
//  AIAgentUI
//
//  Session 2 · One list of every question, approval and finished result from all runs
//  (docs/skills-inbox-protocol.md §2). `inbox` lifecycle events are refresh hints: the badge
//  counts update at once and one coalesced `inbox.list` reload follows (the list is owner-only;
//  hints carry no card content). Approvals are answered on the real approval card
//  (`tool.confirm`), never here.
//

import Foundation

@MainActor
final class InboxModel: ObservableObject {
    static let shared = InboxModel()

    struct Group: Identifiable, Equatable {
        let id: String
        let title: String
        let items: [InboxItemWire]
    }

    @Published private(set) var items: [InboxItemWire] = []
    @Published private(set) var openCount = 0
    @Published private(set) var runningBackground = 0
    /// The background tasks still going (the Running group), newest first.
    @Published private(set) var running: [InboxRunningWire] = []
    @Published var errorMessage: String?

    private var transportOverride: SkillsInboxTransport?
    private var transport: SkillsInboxTransport? {
        transportOverride ?? AppState.shared.ipcClientForSkillsInbox
    }
    private let reloadDelay: Duration
    private var pendingReload: Task<Void, Never>?
    /// Called with the items after every successful reload (the notifier observes it).
    var onItemsChanged: (@MainActor ([InboxItemWire]) async -> Void)?

    init(transport: SkillsInboxTransport? = nil, reloadDelay: Duration = .milliseconds(250)) {
        self.transportOverride = transport
        self.reloadDelay = reloadDelay
    }

    // MARK: Reading

    private static let order: [(kind: String, title: String)] = [
        ("question", "Questions"), ("approval", "Approvals"), ("result", "Results"),
    ]

    var groups: [Group] {
        Self.order.compactMap { entry in
            let matching = items.filter { $0.kind == entry.kind }.sorted { $0.createdMs > $1.createdMs }
            return matching.isEmpty ? nil : Group(id: entry.kind, title: entry.title, items: matching)
        }
    }

    /// The real approval card for an Inbox approval: same risk and Touch ID rules; never
    /// "Always Allow" from the Inbox.
    static func approvalRequest(for item: InboxItemWire) -> ApprovalCardModel.Request? {
        guard item.kind == "approval", let approval = item.approval,
              approval.approvalID.hasPrefix("approval-") else { return nil }
        return ApprovalCardModel.Request(
            approvalId: approval.approvalID,
            title: approval.title.isEmpty ? "Approval needed" : approval.title,
            detail: approval.detail, reasons: [],
            risk: ApprovalRisk(rawValue: approval.risk) ?? .high,
            offersAlways: false, requiresOwnerAuth: approval.requiresOwnerAuth)
    }

    // MARK: Loading and events

    func reload() async {
        guard let transport else { return }
        do {
            let list = try await transport.listInbox()
            items = list.items
            openCount = list.openCount
            runningBackground = list.runningBackground
            running = list.running
            errorMessage = nil
            await onItemsChanged?(list.items)
        } catch {
            errorMessage = error.skillsInboxMessage
        }
    }

    /// An `inbox` lifecycle event: `upsert` / `remove` (an item changed) or `running` (the
    /// running background tasks changed with no item: moved to or from the background
    /// anywhere, or resumed).
    func handle(action: String, payload: [String: Any]) {
        guard action == "upsert" || action == "remove" || action == "running" else { return }
        if let open = payload["open_count"] as? Int { openCount = open }
        if let running = payload["running_background"] as? Int { runningBackground = running }
        guard action == "running" || payload["id"] is String else { return }
        scheduleReload()
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let delay = reloadDelay
        pendingReload = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    /// Tests: wait for the coalesced reload to finish.
    func waitForPendingReload() async {
        await pendingReload?.value
    }

    /// While the Inbox is open: refresh the Running group's spend every `interval`, but only
    /// while a background task runs (nothing else changes without an `inbox` event).
    func followRunning(every interval: Duration) async {
        let (ticks, tick) = AsyncStream<Void>.makeStream()
        let clock = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                tick.yield()
            }
            tick.finish()
        }
        await followRunning(ticks: ticks)
        clock.cancel()
    }

    /// One refresh per tick while a task runs; ends when the ticks do or the task is cancelled.
    func followRunning(ticks: AsyncStream<Void>) async {
        for await _ in ticks {
            guard !Task.isCancelled else { return }
            if !running.isEmpty { await reload() }
        }
    }

    // MARK: Actions

    func answer(id: String, choice: String) async {
        await act(id: id, action: "answer", choice: choice)
    }

    func dismiss(id: String) async {
        await act(id: id, action: "dismiss", choice: nil)
    }

    /// Starts the same task again in the background. Returns its run id.
    @discardableResult
    func runAgain(id: String) async -> String? {
        await act(id: id, action: "run_again", choice: nil)
    }

    /// Resume: the same task goes on with its whole history, back in the Running group.
    @discardableResult
    func resume(id: String) async -> String? {
        await act(id: id, action: "resume", choice: nil)
    }

    /// The owner chose Quit with tasks running: the backend saves that before it answers, so
    /// they never resume on their own after the restart. How many it marked (0 if it failed).
    func markOwnerQuit() async -> Int {
        guard let transport else { return 0 }
        return (try? await transport.quitInbox()) ?? 0
    }

    /// The Running group's Cap menu: a new cost cap, the task's token and time caps unchanged.
    /// A task that already left the group is left alone.
    func setCap(runID: String, usd: Double?) async {
        guard let transport, let task = running.first(where: { $0.runID == runID }) else { return }
        await control { try await transport.capBackgroundRun(
            id: runID, budget: BackgroundCap.budget(task.budget, cap: usd)) }
    }

    /// The Running group's Stop (`run.stop`); its result then arrives as an Inbox item.
    func stop(runID: String) async {
        guard let transport else { return }
        await control { try await transport.stopBackgroundRun(id: runID) }
    }

    private func control(_ request: () async throws -> Void) async {
        do {
            try await request()
            errorMessage = nil
            await reload()
        } catch {
            errorMessage = error.skillsInboxMessage
        }
    }

    @discardableResult
    private func act(id: String, action: String, choice: String?) async -> String? {
        guard let transport else { return nil }
        do {
            let runID = try await transport.actOnInbox(id: id, action: action, choice: choice)
            items.removeAll { $0.id == id }
            errorMessage = nil
            await reload()
            return runID
        } catch {
            errorMessage = error.skillsInboxMessage
            await reload()
            return nil
        }
    }
}
