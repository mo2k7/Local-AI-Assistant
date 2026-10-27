//
//  PanelArrangement.swift
//  AIAgentUI
//
//  Session 4 (Adaptive workspace). The run inspector shows the panels its layout lists.
//  Session 3 owns the layout engine and its types (`run.layout`, `layout.*`, `Mission/`);
//  the views here read layouts as wire strings through `RunLayoutProviding`, so an adapter
//  can swap Session 3's provider in for `LocalLayoutProvider` without touching a view.
//
//  Panel ids are "<run_id>.<kind>": stable for a run across every layout change, so the
//  views key matched-geometry moves on them.
//

import Foundation
import Observation

struct PanelSlot: Identifiable, Equatable, Sendable {
    let id: String
    let kind: String
    let isPrimary: Bool
}

struct RunLayoutInfo: Equatable, Sendable {
    var intent: String
    var slots: [PanelSlot]
    var pinned: Bool
    var canUndo: Bool
    /// Why this layout: classified | pinned | undone | default (Session 3 adds more).
    var reason: String
}

@MainActor
protocol RunLayoutProviding: AnyObject {
    /// The run used these tools so far (oldest first).
    func observe(runID: String, toolNames: [String])
    func layout(for runID: String) -> RunLayoutInfo
    func pin(_ runID: String)
    func unpin(_ runID: String)
    func undo(_ runID: String)
}

/// The app-side layout until Session 3's engine is on main: Session 3's table, intent from the
/// tools a run used, in-memory pin and undo.
@MainActor
@Observable
final class LocalLayoutProvider: RunLayoutProviding {
    /// First kind is the primary panel.
    static let table: [String: [String]] = [
        "chat": ["timeline"],
        "code": ["timeline", "terminal", "diff"],
        "research": ["timeline", "sources", "notes"],
        "document": ["document", "timeline"],
        "data": ["table", "chart", "timeline"],
        "computer": ["screen", "checklist", "timeline"],
    ]

    /// Most-used kind of tool wins; ties go to the more specific workspace.
    static func inferIntent(toolNames: [String]) -> String {
        let priority = ["computer", "code", "data", "document", "research"]
        var counts: [String: Int] = [:]
        for name in toolNames {
            if let intent = intent(forTool: name.lowercased()) { counts[intent, default: 0] += 1 }
        }
        guard let best = counts.values.max() else { return "chat" }
        return priority.first { counts[$0] == best } ?? "chat"
    }

    private static func intent(forTool name: String) -> String? {
        if name.contains("computer") { return "computer" }
        if name.contains("browse") || name.contains("web") { return "research" }
        if name.contains("document") || name.contains("pdf") { return "document" }
        if ["csv", "table", "chart", "sheet"].contains(where: name.contains) { return "data" }
        if ["shell", "files", "edit", "write", "apply", "terminal"].contains(where: name.contains) { return "code" }
        return nil
    }

    private struct State {
        var intent: String
        var pinned = false
        /// The owner undid an automatic change: keep this layout until they unpin.
        var held = false
        var history: [String] = []
        var reason = "classified"
    }

    private var states: [String: State] = [:]

    func observe(runID: String, toolNames: [String]) {
        let inferred = Self.inferIntent(toolNames: toolNames)
        guard var state = states[runID] else {
            states[runID] = State(intent: inferred)
            return
        }
        guard !state.pinned, !state.held, inferred != state.intent else { return }
        state.history.append(state.intent)
        state.intent = inferred
        state.reason = "classified"
        states[runID] = state
    }

    func layout(for runID: String) -> RunLayoutInfo {
        let state = states[runID] ?? State(intent: "chat", reason: "default")
        let kinds = Self.table[state.intent] ?? ["timeline"]
        let slots = kinds.enumerated().map { PanelSlot(id: "\(runID).\($1)", kind: $1, isPrimary: $0 == 0) }
        return RunLayoutInfo(intent: state.intent, slots: slots, pinned: state.pinned,
                             canUndo: !state.history.isEmpty, reason: state.reason)
    }

    func pin(_ runID: String) {
        guard states[runID] != nil else { return }
        states[runID]?.pinned = true
        states[runID]?.reason = "pinned"
    }

    func unpin(_ runID: String) {
        states[runID]?.pinned = false
        states[runID]?.held = false
    }

    func undo(_ runID: String) {
        guard var state = states[runID], let previous = state.history.popLast() else { return }
        state.intent = previous
        state.held = true
        state.reason = "undone"
        states[runID] = state
    }
}

enum PanelArrangement {
    /// Narrow (the inspector): one column in layout order. Wide: the primary panel on the
    /// left, the rest stacked on the right.
    static func columns(_ slots: [PanelSlot], narrow: Bool) -> [[PanelSlot]] {
        guard !narrow, slots.count > 1 else { return slots.isEmpty ? [] : [slots] }
        let primary = slots.filter(\.isPrimary)
        let rest = slots.filter { !$0.isPrimary }
        return [primary.isEmpty ? [slots[0]] : primary, primary.isEmpty ? Array(slots.dropFirst()) : rest]
    }
}
