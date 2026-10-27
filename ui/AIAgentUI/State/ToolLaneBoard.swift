//
//  ToolLaneBoard.swift
//  AIAgentUI
//
//  Every tool call of one turn, grouped into one lane per tool (agent environment, Phase A).
//
//  The backend runs parallel-safe calls together and sends a tool_call update per call, with
//  no per-call id. `currentToolCall` keeps one identity for the latest call; the board keeps
//  them all: an update continues the unfinished call with the same name and arguments (the
//  host's own additions aside, `ToolCall.isSameCall`), and anything else is a new call.
//  Approval cards are not calls and never get a chip.
//

import Foundation

enum ToolLaneBoard {
    struct Lane: Identifiable, Equatable {
        let name: String
        let calls: [ToolCall]
        var id: String { name }
        var runningCount: Int { calls.filter { !$0.status.isComplete }.count }
    }

    static func apply(_ calls: [ToolCall], incoming: ToolCall) -> [ToolCall] {
        guard !incoming.isApprovalRequest else { return calls }
        var updated = calls
        if let index = updated.lastIndex(where: { $0.isSameCall(as: incoming) && !$0.status.isComplete }) {
            updated[index] = updated[index].merged(with: incoming)
        } else {
            updated.append(incoming)
        }
        return updated
    }

    /// Lanes in order of each tool's first call; calls in arrival order within a lane.
    static func lanes(_ calls: [ToolCall]) -> [Lane] {
        var order: [String] = []
        var grouped: [String: [ToolCall]] = [:]
        for call in calls {
            if grouped[call.name] == nil { order.append(call.name) }
            grouped[call.name, default: []].append(call)
        }
        return order.map { Lane(name: $0, calls: grouped[$0] ?? []) }
    }

    /// A short label for a chip: the host of a URL, else a query (a web search's too), path or command.
    static func label(for call: ToolCall) -> String {
        for key in ["url", "search_query", "query", "path", "command", "action"] {
            guard case .string(let value)? = call.arguments[key], !value.isEmpty else { continue }
            if key == "url", let host = URL(string: value)?.host { return host }
            return value.count > 40 ? String(value.prefix(39)) + "…" : value
        }
        return call.name
    }
}
