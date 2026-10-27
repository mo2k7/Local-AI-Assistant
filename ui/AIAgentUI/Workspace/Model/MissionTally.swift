//
//  MissionTally.swift
//  AIAgentUI
//
//  Session 4 (Mission control: live overview). Totals and ordering for the Mission Control
//  screen, computed from the runs the app already observes. Session 3 owns the mission and
//  spend engine and its Swift types; `SpendInfo` is this screen's read of it.
//

import Foundation
import Observation

struct MissionTally: Equatable, Sendable {
    var live = 0
    var needsYou = 0
    var tokens = 0
    var costUSD = 0.0
    var approvals = 0
    var files = 0

    private static let ended: Set<String> = ["done", "failed", "stopped"]

    static func of(_ runs: [(wireState: String, tokens: Int, costUSD: Double, approvals: Int, files: Int)]) -> MissionTally {
        runs.reduce(into: MissionTally()) { tally, run in
            if !ended.contains(run.wireState) { tally.live += 1 }
            if run.wireState == "needs_you" { tally.needsYou += 1 }
            tally.tokens += run.tokens
            tally.costUSD += run.costUSD
            tally.approvals += run.approvals
            tally.files += run.files
        }
    }

    /// Needs You, then working (and paused), then queued (each oldest first), then ended runs
    /// newest first.
    static func order(_ runs: [(id: String, wireState: String, startedMs: Int)]) -> [String] {
        func rank(_ state: String) -> Int {
            switch state {
            case "needs_you": return 0
            case "working", "paused": return 1
            case "queued": return 2
            default: return ended.contains(state) ? 3 : 1
            }
        }
        return runs.sorted { a, b in
            let ra = rank(a.wireState), rb = rank(b.wireState)
            if ra != rb { return ra < rb }
            if ra == 3 { return (a.startedMs, a.id) > (b.startedMs, b.id) }
            return (a.startedMs, a.id) < (b.startedMs, b.id)
        }.map(\.id)
    }
}

/// Mission Control's totals, refreshed about once a second instead of on every token, so a
/// streaming run never re-renders the screen's header.
@MainActor
@Observable
final class MissionTotalsModel {
    private(set) var tally = MissionTally()
    /// Bumps only when the totals change.
    private(set) var revision = 0

    func refresh(store: RunStore) {
        let next = MissionTally.of(store.entriesInOrder.map { entry in
            let s = entry.snapshot
            return (wireState: s.state.rawValue, tokens: s.tokens, costUSD: s.costUSD,
                    approvals: s.approvalsWaiting, files: s.filesTouched)
        })
        guard next != tally else { return }
        tally = next
        revision += 1
    }
}

/// Today's spend for the toolbar chip. No limit unless the owner sets one (owner decision:
/// the app never sets a default limit).
struct SpendInfo: Equatable, Sendable {
    var spentUSD: Double
    var limitUSD: Double?
    var blocked: Bool

    static let none = SpendInfo(spentUSD: 0, limitUSD: nil, blocked: false)

    var label: String {
        let spent = String(format: "$%.2f", spentUSD)
        guard let limitUSD else { return "Today \(spent)" }
        return "Today \(spent) of " + String(format: "$%.2f", limitUSD)
    }
}

@MainActor
protocol SpendProviding: AnyObject {
    var spend: SpendInfo { get }
}
