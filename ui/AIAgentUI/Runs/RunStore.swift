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

@MainActor
@Observable
final class RunEntry: Identifiable {
    static let maxEvents = 2_000

    let id: RunID
    private(set) var snapshot: RunSnapshot
    private(set) var events: [AgentRunEvent] = []
    private(set) var latestSteer: SteerStatusUpdate?
    private(set) var steers: [String: SteerStatusUpdate] = [:]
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
    }

    func apply(_ event: AgentRunEvent) {
        guard advance(to: event.seq) else { return }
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
