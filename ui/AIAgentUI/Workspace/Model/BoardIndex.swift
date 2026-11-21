//
//  BoardIndex.swift
//  AIAgentUI
//
//  Session 4. Keeps the Run board's columns in step with Session 1's `RunStore` without
//  the board view reading any run's snapshot. `RunStore.orderedIDs` changes only on insert
//  or remove; a run moving to another column changes only its own snapshot. This model
//  watches each entry's snapshot (Observation) and republishes columns only when a run's
//  column, workspace or ordering facts change, so streaming tokens never re-render the board,
//  only the one card that shows them.
//

import Foundation
import Observation

@MainActor
@Observable
final class BoardIndex {
    /// Bumps only when the columns change (tests and the perf gate read it).
    private(set) var revision = 0
    private var byWorkspace: [String: [BoardColumn: [RunID]]] = [:]
    /// Live runs (not ended) in admission order, for ⌘ numbering.
    private(set) var liveIDs: [RunID] = []
    /// Every run the store holds, in start order.
    private(set) var allIDs: [RunID] = []
    /// Mission Control's order across every workspace: Needs You, working, queued, then ended.
    private(set) var missionOrder: [RunID] = []
    /// Session 3: each agent's lead, so Mission Control nests agents without reading snapshots.
    private(set) var missionLeads: [RunID: MissionLead] = [:]

    @ObservationIgnored private let store: RunStore
    @ObservationIgnored private var infos: [RunID: BoardRunInfo] = [:]
    @ObservationIgnored private var tracked: Set<RunID> = []

    private static let empty = Dictionary(uniqueKeysWithValues: BoardColumn.allCases.map { ($0, [RunID]()) })

    init(store: RunStore) {
        self.store = store
        trackOrder()
        rebuild()
    }

    func columns(for workspaceID: String) -> [BoardColumn: [RunID]] {
        byWorkspace[workspaceID] ?? Self.empty
    }

    struct CardLocation: Equatable {
        let id: RunID
        let column: BoardColumn
    }

    /// Reveal a selected card without reading its streaming snapshot or walking the Done lane.
    func location(of id: RunID?, in workspaceID: String) -> CardLocation? {
        _ = revision
        guard let id, let info = infos[id], info.workspaceID == workspaceID else { return nil }
        return CardLocation(id: id, column: BoardColumn.column(forWireState: info.state))
    }

    /// The store's state now; observation calls it too.
    func rebuild() {
        let ids = store.orderedIDs
        var nextInfos: [RunID: BoardRunInfo] = [:]
        for id in ids {
            guard let entry = store.entry(id) else { continue }
            nextInfos[id] = Self.info(entry.snapshot)
            if !tracked.contains(id) {
                tracked.insert(id)
                track(entry)
            }
        }
        tracked.formIntersection(ids)
        infos = nextInfos
        publish(ids: ids)
    }

    private func publish(ids: [RunID]) {
        let workspaces = Set(infos.values.map(\.workspaceID))
        var next: [String: [BoardColumn: [RunID]]] = [:]
        let all = ids.compactMap { infos[$0] }
        for workspace in workspaces {
            next[workspace] = BoardModel.columns(all, workspaceID: workspace)
        }
        let live = ids.filter { infos[$0].map { BoardColumn.column(forWireState: $0.state) != .done } ?? false }
        if next != byWorkspace {
            byWorkspace = next
            revision += 1
        }
        if live != liveIDs { liveIDs = live }
        if ids != allIDs { allIDs = ids }
        let order = MissionTally.order(all.map { (id: $0.id, wireState: $0.state, startedMs: $0.startedMs) })
        if order != missionOrder { missionOrder = order }
        var leads: [RunID: MissionLead] = [:]
        for info in all { if let lead = info.lead { leads[info.id] = lead } }
        if leads != missionLeads { missionLeads = leads }
    }

    private static func info(_ snapshot: RunSnapshot) -> BoardRunInfo {
        BoardRunInfo(id: snapshot.id, workspaceID: snapshot.spec.workspaceID, state: snapshot.state.rawValue,
                     startedMs: snapshot.startedMs, endedMs: snapshot.endedMs, lead: MissionLead.of(snapshot.spec))
    }

    private func trackOrder() {
        withObservationTracking { _ = store.orderedIDs } onChange: { [weak self] in
            Task { @MainActor in
                self?.trackOrder()
                self?.rebuild()
            }
        }
    }

    private func track(_ entry: RunEntry) {
        let id = entry.id
        withObservationTracking { _ = entry.snapshot } onChange: { [weak self] in
            Task { @MainActor in self?.entryChanged(id) }
        }
    }

    private func entryChanged(_ id: RunID) {
        guard let entry = store.entry(id), tracked.contains(id) else { return }
        track(entry)
        let info = Self.info(entry.snapshot)
        guard info != infos[id] else { return }
        infos[id] = info
        publish(ids: store.orderedIDs)
    }
}
