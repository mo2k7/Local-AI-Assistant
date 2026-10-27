//
//  RunStore.swift
//  AIAgentUI
//
//  The app's live view of agent runs. One observable `RunEntry` per run, so a card
//  observes only its own run: a streaming token re-renders one card, not the board.
//  `orderedIDs` changes only when a run is added or removed. Notifications share one
//  per-run `seq`; anything at or below the last applied `seq` is dropped.
//

import Foundation
import Observation

/// An approval of this run that waits on the owner (from its `approval` event).
struct RunApprovalNote: Equatable, Identifiable, Sendable {
    let approvalID: String
    let tool: String
    let title: String
    let detail: String
    let risk: String
    let requiresOwnerAuth: Bool
    var id: String { approvalID }

    /// Whether the board may answer it with a plain Allow / Deny: exactly where the chat
    /// does (`ApprovalRouting` .alert, `request_permission`). Approval-port cards go through
    /// `ApprovalCardHost` (owner auth); a computer-use task through its own approval panel,
    /// which checks permissions and starts the live session.
    var boardCanAnswer: Bool { tool == "request_permission" }
}

/// The run's own open question (today: "Budget reached" / "Daily limit reached").
struct RunQuestion: Equatable, Sendable {
    let questionID: String
    let text: String
    let choices: [String]
}

@MainActor
@Observable
final class RunEntry: Identifiable {
    static let maxEvents = 2_000

    let id: RunID
    private(set) var snapshot: RunSnapshot
    private(set) var events: [AgentRunEvent] = []
    private(set) var latestSteer: SteerStatusUpdate?
    private(set) var steers: [String: SteerStatusUpdate] = [:]
    /// Approval cards (approval-port cards, answered on the card like the chat's).
    private(set) var approvalCards: [ApprovalCardModel.Request] = []
    /// Every approval of this run still waiting, cards or not (legacy confirm cards
    /// are answered by run id through `tool.confirm`).
    private(set) var openApprovals: [RunApprovalNote] = []
    private(set) var openQuestion: RunQuestion?
    /// The newest notification `seq` applied (state, event or steer status).
    private(set) var lastSeq = 0
    @ObservationIgnored private var snapshotSeq: Int

    init(snapshot: RunSnapshot) {
        self.id = snapshot.id
        self.snapshot = snapshot
        self.snapshotSeq = snapshot.lastSeq
    }

    /// A snapshot from an RPC reply: never replaces a newer one.
    func update(_ snapshot: RunSnapshot) {
        guard snapshot.lastSeq >= snapshotSeq else { return }
        snapshotSeq = snapshot.lastSeq
        self.snapshot = snapshot
    }

    func apply(state seq: Int, snapshot: RunSnapshot) {
        guard advance(to: seq) else { return }
        update(snapshot)
        if snapshot.state != .needsYou { openQuestion = nil }
        if snapshot.state.isTerminal { openApprovals = []; approvalCards = [] }
    }

    func addApprovalCard(_ request: ApprovalCardModel.Request) {
        guard !approvalCards.contains(where: { $0.approvalId == request.approvalId }) else { return }
        approvalCards.append(request)
    }

    func apply(_ event: AgentRunEvent) {
        guard advance(to: event.seq) else { return }
        track(event)
        if (event.kind == .text || event.kind == .thought), let last = events.last,
           last.kind == event.kind, let previous = last.payload["delta"]?.string,
           let delta = event.payload["delta"]?.string {
            events[events.count - 1] = AgentRunEvent(id: event.id, seq: event.seq, kind: event.kind,
                                                payload: ["delta": .string(previous + delta)],
                                                atMs: event.atMs)
            return
        }
        events.append(event)
        if events.count > Self.maxEvents {
            events.removeFirst(events.count - Self.maxEvents)
        }
    }

    private func track(_ event: AgentRunEvent) {
        switch event.kind {
        case .approval:
            guard let id = event.payload["approval_id"]?.string else { return }
            openApprovals.removeAll { $0.approvalID == id }
            openApprovals.append(RunApprovalNote(
                approvalID: id, tool: event.payload["tool"]?.string ?? "",
                title: event.payload["title"]?.string ?? "Approval needed",
                detail: event.payload["detail"]?.string ?? "",
                risk: event.payload["risk"]?.string ?? "medium",
                requiresOwnerAuth: event.payload["requires_owner_auth"]?.bool ?? false))
        case .approvalResolved:
            guard let id = event.payload["approval_id"]?.string else { return }
            openApprovals.removeAll { $0.approvalID == id }
            approvalCards.removeAll { $0.approvalId == id }
        case .question:
            guard let id = event.payload["question_id"]?.string else { return }
            openQuestion = RunQuestion(questionID: id, text: event.payload["text"]?.string ?? "",
                                       choices: event.payload["choices"]?.strings ?? [])
        default:
            break
        }
    }

    func apply(_ steer: SteerStatusUpdate) {
        guard advance(to: steer.seq) else { return }
        steers[steer.steerID] = steer
        latestSteer = steer
    }

    private func advance(to seq: Int) -> Bool {
        guard seq > lastSeq else { return false }
        lastSeq = seq
        return true
    }
}

@MainActor
@Observable
final class RunStore {
    static let shared = RunStore()

    /// Runs in start order. Changes only on insert or remove.
    private(set) var orderedIDs: [RunID] = []
    @ObservationIgnored private var entries: [RunID: RunEntry] = [:]
    /// Set by the app once connected; the board's actions go through it.
    @ObservationIgnored var client: RunsClient?
    /// Approval cards for runs the store doesn't know yet (a worker, a background run, one
    /// started before the board opened): a pending tool call is sent once and no subscription
    /// replays it, so it waits here for the run's first snapshot. Events need no such wait:
    /// `run.subscribe` replays them from the entry's `lastSeq`.
    static let maxWaitingRuns = 32
    static let maxWaitingCardsPerRun = 16
    @ObservationIgnored private var waitingCards: [RunID: [ApprovalCardModel.Request]] = [:]
    @ObservationIgnored private var waitingOrder: [RunID] = []

    init() {}

    func entry(_ id: RunID) -> RunEntry? { entries[id] }

    var entriesInOrder: [RunEntry] { orderedIDs.compactMap { entries[$0] } }

    /// Insert a run, or refresh its snapshot (never with an older one).
    @discardableResult
    func upsert(_ snapshot: RunSnapshot) -> RunEntry {
        if let existing = entries[snapshot.id] {
            existing.update(snapshot)
            return existing
        }
        let entry = RunEntry(snapshot: snapshot)
        entries[snapshot.id] = entry
        if let waiting = waitingCards.removeValue(forKey: snapshot.id) {
            waitingOrder.removeAll { $0 == snapshot.id }
            if !snapshot.state.isTerminal { waiting.forEach(entry.addApprovalCard) }  // an ended run's cards are gone
        }
        var ids = orderedIDs + [snapshot.id]
        ids.sort { lhs, rhs in
            let l = entries[lhs]?.snapshot.startedMs ?? 0, r = entries[rhs]?.snapshot.startedMs ?? 0
            return l == r ? lhs < rhs : l < r
        }
        orderedIDs = ids
        return entry
    }

    func remove(_ id: RunID) {
        guard entries.removeValue(forKey: id) != nil else { return }
        orderedIDs.removeAll { $0 == id }
    }

    func apply(state seq: Int, snapshot: RunSnapshot) {
        if let entry = entries[snapshot.id] {
            entry.apply(state: seq, snapshot: snapshot)
        } else {
            upsert(snapshot).apply(state: seq, snapshot: snapshot)
        }
    }

    func apply(event: AgentRunEvent) {
        entries[event.id]?.apply(event)
    }

    func apply(steer: SteerStatusUpdate) {
        entries[steer.id]?.apply(steer)
    }

    // MARK: Approvals

    /// The run a prompt request id belongs to: its run id (`run-` + 32 hex digits) for the
    /// first prompt, `<run id>.<n>` once a rewind or resume starts it again (runs protocol §1).
    nonisolated static func runID(forRequest id: String) -> RunID? {
        let parts = id.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let run = parts[0]
        guard run.count == 36, run.hasPrefix("run-"),
              run.dropFirst(4).allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        else { return nil }
        if parts.count == 2 {
            let attempt = parts[1]
            guard (1...6).contains(attempt.count), attempt.first != "0",
                  attempt.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        }
        return String(run)
    }

    nonisolated static func isRunRequest(_ id: String) -> Bool { runID(forRequest: id) != nil }

    /// A PENDING tool card for a run (the chat's current-request guard would drop it).
    /// True when it was a run's: the board shows it as that run's approval card.
    @discardableResult
    func receiveApproval(_ call: ToolCall, requestID: String) -> Bool {
        guard let runID = Self.runID(forRequest: requestID) else { return false }
        if let request = ApprovalCardModel.Request(toolCall: call) {
            if let entry = entries[runID] { entry.addApprovalCard(request) } else { wait(request, for: runID) }
        }
        return true
    }

    private func wait(_ request: ApprovalCardModel.Request, for id: RunID) {
        if waitingCards[id] == nil {
            waitingOrder.append(id)
            while waitingOrder.count > Self.maxWaitingRuns {
                waitingCards.removeValue(forKey: waitingOrder.removeFirst())
            }
        }
        var cards = waitingCards[id] ?? []
        guard !cards.contains(where: { $0.approvalId == request.approvalId }) else { return }
        cards.append(request)
        if cards.count > Self.maxWaitingCardsPerRun { cards.removeFirst(cards.count - Self.maxWaitingCardsPerRun) }
        waitingCards[id] = cards
    }

    // MARK: Actions (the board's buttons)

    func startRun(task: String) async throws {
        guard let client else { return }
        let snapshot = try await client.startRun(RunSpec(task: task))
        upsert(snapshot)
        try await subscribe(snapshot.id)
    }

    /// Every known run, subscribed to live ones (the board on appear).
    func subscribeAll() async throws {
        guard let client else { return }
        for snapshot in try await client.listRuns() {
            upsert(snapshot)
            if !snapshot.state.isTerminal { try await subscribe(snapshot.id) }
        }
    }

    /// A stopped or failed run goes on with its whole history; the board follows it again.
    func resume(_ id: RunID) async throws {
        guard let client else { return }
        upsert(try await client.resumeRun(id))
        try await subscribe(id)
    }

    /// Pause after this step: the run finishes the step it is on, then waits (§2.12).
    func pause(_ id: RunID) async throws {
        guard let client else { return }
        upsert(try await client.pauseRun(id))
    }

    /// A paused run goes on.
    func continueRun(_ id: RunID) async throws {
        guard let client else { return }
        upsert(try await client.continueRun(id))
    }

    /// The card's one pause control (and ⌘⌥P): Pause, Don't Pause while it's about to, or
    /// Continue. An ended run has nothing to pause.
    func togglePause(_ id: RunID) async throws {
        guard let snapshot = entries[id]?.snapshot,
              let control = RunCardActions.pauseControl(state: snapshot.state, reason: snapshot.reason) else { return }
        if control == .pause {
            try await pause(id)
        } else {
            try await continueRun(id)
        }
    }

    /// Rewind to a checkpoint; an ended run starts again, so the board follows it again.
    /// Returns how many file changes were undone.
    @discardableResult
    func rewind(_ id: RunID, checkpoint: String) async throws -> Int {
        guard let client else { return 0 }
        let wasEnded = entries[id]?.snapshot.state.isTerminal ?? false
        let reply = try await client.rewindRun(id, checkpoint: checkpoint)
        upsert(reply.run)
        if wasEnded { try await subscribe(id) }
        return reply.undone
    }

    func subscribe(_ id: RunID) async throws {
        guard let client else { return }
        upsert(try await client.subscribeRun(id, fromSeq: entries[id]?.lastSeq ?? 0))
    }

    /// Routes a backend `domain == "run"` system event. Returns false for other domains.
    /// Malformed run payloads are dropped (still `true`: nobody else should take them).
    @discardableResult
    func receive(_ event: IPCSystemEvent) -> Bool {
        guard event.domain == "run" else { return false }
        guard JSONSerialization.isValidJSONObject(event.payload),
              let data = try? JSONSerialization.data(withJSONObject: event.payload) else { return true }
        let decoder = JSONDecoder()
        switch event.action {
        case "state":
            struct StateNote: Decodable { let seq: Int; let run: RunSnapshot }
            if let note = try? decoder.decode(StateNote.self, from: data) {
                apply(state: note.seq, snapshot: note.run)
            }
        case "event":
            if let runEvent = try? decoder.decode(AgentRunEvent.self, from: data) { apply(event: runEvent) }
        case "steer_status":
            if let steer = try? decoder.decode(SteerStatusUpdate.self, from: data) { apply(steer: steer) }
        default:
            break  // reserved for other sessions (run.layout) — not ours to decode
        }
        return true
    }
}
