//
//  TimelineDelegation.swift
//  AIAgentUI
//
//  Session 4 for Session 3's Lead + workers (docs/mission-protocol.md §10). A `delegate` step
//  starts a child agent: once it succeeds its arguments carry the host-added `run_id`, and the
//  step shows that run's live state from Session 1's `RunStore`, with Open in Run Board. A
//  `collect` step says where its children are while it waits ("1 working, 2 done"), never
//  repeating their cards. Run ids come from tool arguments, so only
//  well-formed run ids are used, at most 24 (the protocol's limit per lead). A chat's agents have
//  budgets: the delegate step shows the agent's (`cap_usd`), and the collect step labels the
//  agents stopped at theirs (`cut_short`) "Cut short by its budget".
//

import SwiftUI

enum TimelineDelegation {
    static let maxChildren = 24

    /// The child a finished `delegate` step started.
    static func childRunID(_ call: ToolCall) -> String? {
        guard call.name == "delegate", call.status == .success, let id = call.stringArgument("run_id"),
              isRunID(id) else { return nil }
        return id
    }

    /// The children a `collect` step waits for, in order, each once.
    static func collectedRunIDs(_ call: ToolCall) -> [String] {
        guard call.name == "collect", case .array(let items)? = call.arguments["ids"] else { return [] }
        var seen = Set<String>()
        var ids: [String] = []
        for item in items {
            guard case .string(let id) = item, isRunID(id), seen.insert(id).inserted else { continue }
            ids.append(id)
            if ids.count == maxChildren { break }
        }
        return ids
    }

    /// The budget a finished `delegate` step gave its agent, in US dollars (protocol range only).
    static func budgetUSD(_ call: ToolCall) -> Double? {
        guard call.name == "delegate", call.status == .success else { return nil }
        let value: Double
        switch call.arguments["cap_usd"] {
        case .double(let number)?: value = number
        case .int(let number)?: value = Double(number)
        default: return nil
        }
        return value.isFinite && value > 0 && value <= 10_000 ? value : nil
    }

    /// The agents a `collect` step reports as stopped at their budget, each once.
    static func cutShortRunIDs(_ call: ToolCall) -> Set<String> {
        guard call.name == "collect", case .array(let items)? = call.arguments["cut_short"] else { return [] }
        var ids = Set<String>()
        for item in items.prefix(maxChildren) {
            if case .string(let id) = item, isRunID(id) { ids.insert(id) }
        }
        return ids
    }

    /// A started delegate's result line ("Started agent: <task>") repeats its header; the
    /// agent's own card under it says what it's doing.
    static func showsResultLine(_ call: ToolCall) -> Bool { childRunID(call) == nil }

    /// While `collect` waits: how many of its agents are where ("1 working, 2 done"). Each
    /// delegate step already shows its agent's card, so the collect step doesn't repeat them.
    static func waitingLine(_ states: [RunState?]) -> String {
        var counts: [String: Int] = [:]
        for state in states {
            let group: String
            switch state {
            case .working?, .paused?, .queued?: group = "working"
            case .needsYou?: group = "needs you"
            case .done?: group = "done"
            case .stopped?: group = "stopped"
            case .failed?: group = "failed"
            case nil: group = "starting"
            }
            counts[group, default: 0] += 1
        }
        return ["working", "needs you", "done", "stopped", "failed", "starting"]
            .compactMap { group in counts[group].map { "\($0) \(group)" } }
            .joined(separator: ", ")
    }

    @MainActor
    static func waitingLine(for ids: [String], in store: RunStore) -> String {
        waitingLine(ids.map { store.entry($0)?.snapshot.state })
    }

    /// `run-` + 32 hex digits (a run's own id, never a prompt attempt id).
    static func isRunID(_ id: String) -> Bool {
        !id.contains(".") && RunStore.isRunRequest(id)
    }
}

/// What a child agent's row says, from its snapshot alone.
struct DelegatedAgentFacts: Equatable, Sendable {
    let stateTitle: String
    let state: RunState?
    let detail: String
    let cost: String?
    var cutShort = false

    static let cutShortDetail = "Cut short by its budget"

    @MainActor
    static func make(_ entry: RunEntry?, budgetUSD: Double? = nil, cutShort: Bool = false) -> DelegatedAgentFacts {
        let budget = budgetUSD.map { String(format: "$%.2f", $0) }
        guard let snapshot = entry?.snapshot else {
            return DelegatedAgentFacts(stateTitle: "Starting", state: nil,
                                       detail: "Shows here once it's on the Run Board",
                                       cost: budget.map { "Budget \($0)" }, cutShort: cutShort)
        }
        let spent = String(format: "$%.2f", snapshot.costUSD)
        return DelegatedAgentFacts(stateTitle: RunCardFacts.stateTitle(snapshot.state), state: snapshot.state,
                                   detail: cutShort ? cutShortDetail : RunCardFacts.stepLine(snapshot),
                                   cost: budget.map { "\(spent) of \($0)" } ?? spent, cutShort: cutShort)
    }
}

/// How the chat reaches the workspace window (set by its live composition; nil in previews).
@MainActor
enum DelegatedAgentLinks {
    /// Opens the run on the Run Board.
    static var open: ((String) -> Void)?
    /// Subscribes a child the window hasn't synced yet, so its row goes live.
    static var follow: ((String) -> Void)?
}

private struct DelegatedAgentStoreKey: EnvironmentKey {
    static var defaultValue: RunStore? { nil }
}

extension EnvironmentValues {
    /// The store child agents are read from (`RunStore.shared` when unset; tests inject one).
    var delegatedAgentStore: RunStore? {
        get { self[DelegatedAgentStoreKey.self] }
        set { self[DelegatedAgentStoreKey.self] = newValue }
    }
}

/// The collect step's line while it waits: where its agents are, live from the store.
struct DelegatedAgentsWaiting: View {
    let runIDs: [String]
    @Environment(\.delegatedAgentStore) private var injected

    var body: some View {
        let line = TimelineDelegation.waitingLine(for: runIDs, in: injected ?? RunStore.shared)
        if !line.isEmpty {
            Text(verbatim: line)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
                .accessibilityLabel(Text(verbatim: "Agents: \(line)"))
        }
    }
}

/// One child agent: state, its current step, cost, and Open in Run Board.
struct DelegatedAgentRow: View {
    let runID: String
    /// The agent's budget, on its delegate step.
    var budgetUSD: Double? = nil
    /// Stopped at its budget, on the collect step.
    var cutShort = false
    @Environment(\.delegatedAgentStore) private var injected

    var body: some View {
        let store = injected ?? RunStore.shared
        let facts = DelegatedAgentFacts.make(store.entry(runID), budgetUSD: budgetUSD, cutShort: cutShort)
        HStack(spacing: 8) {
            Circle()
                .fill(facts.state.map(RunStateStyle.color) ?? Theme.statusIdle)
                .frame(width: 7, height: 7)
            Text(verbatim: facts.stateTitle)
                .font(Theme.Fonts.buttonSmall)
                .foregroundStyle(Theme.fg1)
                .fixedSize()
            if facts.cutShort {
                Image(systemName: "exclamationmark.triangle")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.warning.ink)
                    .accessibilityHidden(true)
            }
            Text(verbatim: facts.detail)
                .font(Theme.Fonts.caption)
                .foregroundStyle(facts.cutShort ? Theme.warning.ink : Theme.fg2)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let cost = facts.cost {
                Text(verbatim: cost)
                    .font(Theme.Fonts.monoTimer)
                    .foregroundStyle(Theme.fg3)
                    .fixedSize()
            }
            if let open = DelegatedAgentLinks.open {
                Button { open(runID) } label: {
                    Label("Open in Run Board", systemImage: "rectangle.split.3x1")
                }
                .buttonStyle(WorkspaceButtonStyle(fill: false))
                .fixedSize()
                .help("Show this agent on the Run Board")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "Agent, \(facts.stateTitle), \(facts.detail)"
                                 + (facts.cost.map { ", \($0)" } ?? "")))
        .task(id: runID) {
            if store.entry(runID) == nil { DelegatedAgentLinks.follow?(runID) }
        }
    }
}
