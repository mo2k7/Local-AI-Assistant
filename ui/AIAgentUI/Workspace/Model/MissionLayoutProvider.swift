//
//  MissionLayoutProvider.swift
//  AIAgentUI
//
//  Session 4 on Session 3's layout engine. The inspector's layout comes from `run.layout`
//  (pushed) and `layout.get` (asked once per run); Pin, Unpin and Undo go through
//  `layout.pin` / `layout.unpin` / `layout.undo`. Until the engine answers for a run, or if
//  it refuses, the local rules keep the inspector useful. `MissionEvents` routes the pushed
//  `run.layout` and `mission.changed` notifications here from the IPC event router.
//

import Foundation
import Observation

@MainActor
@Observable
final class MissionLayoutProvider: RunLayoutProviding {
    enum Operation: Sendable { case pin, unpin, undo }

    private var remote: [RunID: RunLayout] = [:]
    @ObservationIgnored private let client: MissionClient
    @ObservationIgnored let fallback = LocalLayoutProvider()
    @ObservationIgnored private var asked: Set<RunID> = []

    init(client: MissionClient) {
        self.client = client
    }

    /// A layout from the engine; older ones (by the run's `layout_seq`) are ignored.
    func apply(_ layout: RunLayout) {
        if let current = remote[layout.runID], current.layoutSeq >= layout.layoutSeq { return }
        remote[layout.runID] = layout
    }

    func observe(runID: String, toolNames: [String]) {
        fallback.observe(runID: runID, toolNames: toolNames)
        guard remote[runID] == nil, !asked.contains(runID) else { return }
        asked.insert(runID)
        Task { [weak self] in
            guard let self, let layout = try? await self.client.layout(runID) else { return }
            self.apply(layout)
        }
    }

    func layout(for runID: String) -> RunLayoutInfo {
        remote[runID].map(Self.info) ?? fallback.layout(for: runID)
    }

    func pin(_ runID: String) { Task { await perform(.pin, runID: runID) } }
    func unpin(_ runID: String) { Task { await perform(.unpin, runID: runID) } }
    func undo(_ runID: String) { Task { await perform(.undo, runID: runID) } }

    func perform(_ operation: Operation, runID: String) async {
        do {
            let layout: RunLayout
            switch operation {
            case .pin: layout = try await client.pin(runID)
            case .unpin: layout = try await client.unpin(runID)
            case .undo: layout = try await client.undo(runID)
            }
            apply(layout)
        } catch {
            guard remote[runID] == nil else { return }
            switch operation {
            case .pin: fallback.pin(runID)
            case .unpin: fallback.unpin(runID)
            case .undo: fallback.undo(runID)
            }
        }
    }

    /// Session 3's layout as panel slots, the primary panel first.
    static func info(_ layout: RunLayout) -> RunLayoutInfo {
        let ordered = layout.panels.filter { $0.role == .primary } + layout.panels.filter { $0.role != .primary }
        return RunLayoutInfo(
            intent: layout.intent.rawValue,
            slots: ordered.map { PanelSlot(id: $0.id, kind: $0.kind.rawValue, isPrimary: $0.role == .primary) },
            pinned: layout.pinned, canUndo: layout.canUndo, reason: layout.reason.rawValue)
    }
}

/// Session 3's pushed notifications (`run.layout`, `mission.changed`) → the workspace window.
@MainActor
enum MissionEvents {
    static var sink: (@MainActor (MissionNotification) -> Void)?

    /// True when the event was a mission notification (handled or malformed), else false.
    static func receive(_ event: IPCSystemEvent) -> Bool {
        // Session 3: a team's new message (ids only); shown teams reload their messages.
        if event.domain == "mission" && event.action == "agent_message" {
            TeamMessages.shared.noteArrival()
            return true
        }
        let isLayout = event.domain == "run" && event.action == "layout"
        let isChanged = event.domain == "mission" && event.action == "changed"
        guard isLayout || isChanged else { return false }
        guard JSONSerialization.isValidJSONObject(event.payload),
              let data = try? JSONSerialization.data(withJSONObject: event.payload),
              let note = MissionNotification.decode(domain: event.domain, action: event.action, payload: data)
        else { return true }
        sink?(note)
        return true
    }
}
