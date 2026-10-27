//
//  MissionNesting.swift
//  AIAgentUI
//
//  Session 3, item 3 (docs/mission-protocol.md §4.2, §10): Mission Control lists the agents a
//  lead started under it. A run's agents follow the run's row; a chat's agents share one header
//  where the first of them was. Built from ids and each run's fixed lead only (`BoardIndex`), so
//  the list never reads a run's live snapshot.
//

import Foundation

/// Who started a run as an agent: another run (`spec.parent`) or a chat (`spec.lead_session`).
enum MissionLead: Hashable, Sendable {
    case run(RunID)
    case chat(String)

    static func of(_ spec: RunSpec) -> MissionLead? {
        if let parent = spec.parent { return .run(parent) }
        if let session = spec.leadSession { return .chat(session) }
        return nil
    }
}

enum MissionNestedRow: Hashable, Sendable {
    case run(RunID, nested: Bool)
    /// The agents one chat started, shown below this header.
    case chatAgents(session: String, count: Int)
}

enum MissionNesting {
    /// `order` is Mission Control's order (Needs You, working, queued, ended); each group keeps
    /// it. An agent whose lead run isn't listed stands alone.
    static func rows(order: [RunID], leads: [RunID: MissionLead]) -> [MissionNestedRow] {
        let listed = Set(order)
        var runAgents: [RunID: [RunID]] = [:]
        var chatAgents: [String: [RunID]] = [:]
        for id in order {
            switch leads[id] {
            case .run(let parent)? where listed.contains(parent) && parent != id:
                runAgents[parent, default: []].append(id)
            case .chat(let session)?:
                chatAgents[session, default: []].append(id)
            default:
                break
            }
        }
        var rows: [MissionNestedRow] = []
        var shownSessions = Set<String>()
        for id in order {
            switch leads[id] {
            case .run(let parent)? where listed.contains(parent) && parent != id:
                continue                                   // shown under its lead
            case .chat(let session)?:
                guard shownSessions.insert(session).inserted, let agents = chatAgents[session] else { continue }
                rows.append(.chatAgents(session: session, count: agents.count))
                rows += agents.map { .run($0, nested: true) }
            default:
                rows.append(.run(id, nested: false))
                rows += (runAgents[id] ?? []).map { .run($0, nested: true) }
            }
        }
        return rows
    }
}
