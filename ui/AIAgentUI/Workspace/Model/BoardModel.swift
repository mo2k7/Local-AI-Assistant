//
//  BoardModel.swift
//  AIAgentUI
//
//  Session 4 (Workspaces → Runs). The Run board's four columns. Pure: it sorts run ids into
//  columns from each run's wire state (`docs/runs-protocol.md` §1) and never holds run data,
//  so the board view can `ForEach` over ids while each card observes only its own run.
//

import Foundation

enum BoardColumn: String, CaseIterable, Sendable {
    case queued, working, needsYou, done

    var title: String {
        switch self {
        case .queued: return "Queued"
        case .working: return "Working"
        case .needsYou: return "Needs You"
        case .done: return "Done"
        }
    }

    /// `paused` is reserved by the protocol and shows with the working runs; a state this app
    /// doesn't know yet also shows there rather than disappearing.
    static func column(forWireState state: String) -> BoardColumn {
        switch state {
        case "queued": return .queued
        case "needs_you": return .needsYou
        case "done", "failed", "stopped": return .done
        default: return .working
        }
    }
}

/// The few run facts the board sorts by.
struct BoardRunInfo: Equatable, Sendable {
    let id: String
    let workspaceID: String
    let state: String
    let startedMs: Int
    let endedMs: Int?
}

enum BoardModel {
    /// Run ids per column for one workspace. Live columns oldest first; Done newest first and
    /// never trimmed (the owner keeps finished runs on the board).
    static func columns(_ runs: [BoardRunInfo], workspaceID: String) -> [BoardColumn: [String]] {
        var grouped = Dictionary(uniqueKeysWithValues: BoardColumn.allCases.map { ($0, [BoardRunInfo]()) })
        for run in runs where run.workspaceID == workspaceID {
            grouped[BoardColumn.column(forWireState: run.state), default: []].append(run)
        }
        return grouped.reduce(into: [:]) { result, entry in
            let sorted = entry.key == .done
                ? entry.value.sorted { ($0.endedMs ?? $0.startedMs, $0.id) > ($1.endedMs ?? $1.startedMs, $1.id) }
                : entry.value.sorted { ($0.startedMs, $0.id) < ($1.startedMs, $1.id) }
            result[entry.key] = sorted.map(\.id)
        }
    }
}
