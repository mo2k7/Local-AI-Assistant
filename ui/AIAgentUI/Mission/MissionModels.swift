//
//  MissionModels.swift
//  AIAgentUI
//
//  Wire mirrors for power features Session 3 (docs/mission-protocol.md): task-aware layouts,
//  the mission-control overview, the daily spend cap, run comparison, run reports and
//  best-of-N. They decode the backend's fixtures in tests/fixtures/mission/. Session 4's views
//  build on these names.
//

import Foundation

// MARK: - Layouts (§4.1)

enum LayoutIntent: String, Codable, Hashable, Sendable, CaseIterable {
    case code, research, document, data, computer, chat
}

/// The allowlist of native panels. The backend never sends anything else.
enum PanelKind: String, Codable, Hashable, Sendable, CaseIterable {
    case timeline, terminal, diff, sources, document, notes, table, chart, checklist, screen
}

enum PanelRole: String, Codable, Hashable, Sendable {
    case primary, side
}

enum LayoutReason: String, Codable, Hashable, Sendable {
    case classified, hint, remembered, pinned, owner, undone
    case `default`
}

/// `id` is "<run_id>.<kind>": the same for that run and kind in every layout, so views key
/// matched-geometry transitions on it.
struct PanelSpec: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let kind: PanelKind
    let role: PanelRole
}

struct RunLayout: Codable, Hashable, Sendable {
    let runID: RunID
    let intent: LayoutIntent
    let panels: [PanelSpec]
    let reason: LayoutReason
    let pinned: Bool
    /// This run's own layout counter: apply a layout only if it is newer than the last one.
    let layoutSeq: Int
    let canUndo: Bool

    var primary: PanelSpec? { panels.first { $0.role == .primary } }

    enum CodingKeys: String, CodingKey {
        case runID = "run_id", intent, panels, reason, pinned, layoutSeq = "layout_seq"
        case canUndo = "can_undo"
    }
}

// MARK: - Spend (§4.4)

struct SpendStatus: Codable, Hashable, Sendable {
    let day: String
    let spentUSD: Double
    /// nil: no daily limit (the default).
    let limitUSD: Double?
    let blocked: Bool
    let estimated: Bool
    let reset: Bool
    /// "store_unavailable" when a lowering applied but its audit write failed.
    let audit: String?

    enum CodingKeys: String, CodingKey {
        case day, spentUSD = "spent_usd", limitUSD = "limit_usd", blocked, estimated, reset, audit
    }
}

/// The budgets for the agents a chat starts (§4.7, lead + workers): each agent at most
/// `perHelperUSD`, all the agents of one chat request together at most `perRequestUSD`.
/// nil turns a budget off. On by default ($0.50 and $2.00).
struct HelperCaps: Codable, Hashable, Sendable {
    let perHelperUSD: Double?
    let perRequestUSD: Double?
    /// "store_unavailable" when a lowering applied but its audit write failed.
    var audit: String? = nil

    enum CodingKeys: String, CodingKey {
        case perHelperUSD = "per_helper_usd", perRequestUSD = "per_request_usd", audit
    }

    /// Raising either budget, or turning one off, loosens them (owner authentication first).
    func loosens(_ current: HelperCaps) -> Bool {
        MissionClient.isLoosening(perHelperUSD, current: current.perHelperUSD)
            || MissionClient.isLoosening(perRequestUSD, current: current.perRequestUSD)
    }
}

/// The numbers-only spend in `mission.changed`.
struct SpendChange: Codable, Hashable, Sendable {
    let spentUSD: Double
    let limitUSD: Double?
    let blocked: Bool

    enum CodingKeys: String, CodingKey {
        case spentUSD = "spent_usd", limitUSD = "limit_usd", blocked
    }
}

// MARK: - Mission control (§4.2, §4.3)

struct MissionRunRow: Codable, Hashable, Sendable, Identifiable {
    let id: RunID
    let task: String
    let state: RunState
    let step: String
    let stepIndex: Int
    let startedMs: Int
    let endedMs: Int?
    let tokens: Int
    let costUSD: Double
    let filesTouched: Int
    let approvalsWaiting: Int
    let workspaceID: String
    let background: Bool
    let intent: LayoutIntent?
    /// The best-of-N group this run is a variant of, and its label ("B · Thorough").
    let groupID: String?
    let variant: String?
    /// For an agent (lead + workers): the run that started it, or the chat session that did.
    var parent: RunID? = nil
    var leadSession: String? = nil

    enum CodingKeys: String, CodingKey {
        case id = "run_id", task, state, step, stepIndex = "step_index", startedMs = "started_ms"
        case endedMs = "ended_ms", tokens, costUSD = "cost_usd", filesTouched = "files_touched"
        case approvalsWaiting = "approvals_waiting", workspaceID = "workspace_id", background
        case intent, groupID = "group_id", variant, parent, leadSession = "lead_session"
    }
}

struct MissionTotals: Codable, Hashable, Sendable {
    let live: Int
    let working: Int
    let needsYou: Int
    let queued: Int
    let paused: Int
    let ended: Int
    let tokens: Int
    let costUSD: Double
    let approvalsWaiting: Int
    let filesTouched: Int

    enum CodingKeys: String, CodingKey {
        case live, working, needsYou = "needs_you", queued, paused, ended, tokens
        case costUSD = "cost_usd", approvalsWaiting = "approvals_waiting"
        case filesTouched = "files_touched"
    }
}

/// Every live run plus one page of ended runs (newest first). Ended runs are never dropped:
/// page with `endedCursor` until it is nil.
struct MissionSnapshot: Codable, Hashable, Sendable {
    let version: Int
    let atMs: Int
    let live: [MissionRunRow]
    let ended: [MissionRunRow]
    let endedTotal: Int
    let endedCursor: String?
    let totals: MissionTotals
    let spend: SpendStatus

    enum CodingKeys: String, CodingKey {
        case version, atMs = "at_ms", live, ended, endedTotal = "ended_total"
        case endedCursor = "ended_cursor", totals, spend
    }
}

// MARK: - Comparing runs (§4.6)

enum AnswerDiffOp: String, Codable, Hashable, Sendable {
    case same, added, removed
}

struct AnswerDiffLine: Codable, Hashable, Sendable {
    let op: AnswerDiffOp
    let text: String
}

struct ComparedRun: Codable, Hashable, Sendable {
    let runID: RunID
    let task: String
    let state: RunState
    let model: String?
    let tokens: Int
    let costUSD: Double
    let durationMs: Int?
    let filesTouched: Int
    let approvals: Int
    let steps: Int
    let answer: String

    enum CodingKeys: String, CodingKey {
        case runID = "run_id", task, state, model, tokens, costUSD = "cost_usd"
        case durationMs = "duration_ms", filesTouched = "files_touched", approvals, steps, answer
    }
}

struct RunComparison: Codable, Hashable, Sendable {
    let a: ComparedRun
    let b: ComparedRun
    let answerDiff: [AnswerDiffLine]
    let answerDiffTruncated: Bool
    let filesOnlyA: [String]
    let filesOnlyB: [String]
    let filesBoth: [String]
    let filesKnown: Bool

    enum CodingKeys: String, CodingKey {
        case a, b, answerDiff = "answer_diff", answerDiffTruncated = "answer_diff_truncated"
        case filesOnlyA = "files_only_a", filesOnlyB = "files_only_b", filesBoth = "files_both"
        case filesKnown = "files_known"
    }
}

// MARK: - Best-of-N (§4.5)

enum Approach: String, Codable, Hashable, Sendable, CaseIterable {
    case direct, thorough, cautious, inventive
}

enum BestOfState: String, Codable, Hashable, Sendable {
    case running, comparing, chosen, cancelled
}

struct BestOfVariant: Codable, Hashable, Sendable, Identifiable {
    let runID: RunID
    let letter: String
    let approach: Approach
    let model: String?
    let label: String

    var id: RunID { runID }

    enum CodingKeys: String, CodingKey {
        case runID = "run_id", letter, approach, model, label
    }
}

struct BestOfGroup: Codable, Hashable, Sendable, Identifiable {
    let groupID: String
    let task: String
    let workspaceID: String
    /// The mode the winner acts in.
    let mode: AgentMode
    let state: BestOfState
    let variants: [BestOfVariant]
    let chosenRunID: RunID?
    let followUpRunID: RunID?
    let createdMs: Int
    /// Landing 2: the versions changed files, each in its own copy (landed only when chosen).
    var edits: Bool = false
    var landing: HeldLanding? = nil
    /// Losing copies the app hadn't removed yet when the winner landed.
    var clonesLeft: Int = 0

    var id: String { groupID }

    enum CodingKeys: String, CodingKey {
        case groupID = "group_id", task, workspaceID = "workspace_id", mode, state, variants
        case chosenRunID = "chosen_run_id", followUpRunID = "follow_up_run_id"
        case createdMs = "created_ms", edits, landing, clonesLeft = "clones_left"
    }
}

extension BestOfGroup {
    /// A backend from before landing 2 sends none of `edits`, `landing`, `clones_left`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groupID = try c.decode(String.self, forKey: .groupID)
        task = try c.decode(String.self, forKey: .task)
        workspaceID = try c.decode(String.self, forKey: .workspaceID)
        mode = try c.decode(AgentMode.self, forKey: .mode)
        state = try c.decode(BestOfState.self, forKey: .state)
        variants = try c.decode([BestOfVariant].self, forKey: .variants)
        chosenRunID = try c.decodeIfPresent(RunID.self, forKey: .chosenRunID)
        followUpRunID = try c.decodeIfPresent(RunID.self, forKey: .followUpRunID)
        createdMs = try c.decode(Int.self, forKey: .createdMs)
        edits = try c.decodeIfPresent(Bool.self, forKey: .edits) ?? false
        landing = try c.decodeIfPresent(HeldLanding.self, forKey: .landing)
        clonesLeft = try c.decodeIfPresent(Int.self, forKey: .clonesLeft) ?? 0
    }
}

// MARK: - Best-of-N with real edits (landing 2)

/// One file a version changed in its own copy (`bestof.diff`).
struct HeldChange: Codable, Hashable, Sendable {
    let root: String
    let relative: String
    /// added, changed, deleted or link (links never land).
    let kind: String
    let diff: String?
    let note: String?

    /// One row per (folder, path): the same path in two folders is two changes.
    var key: String { root + "\u{0}" + relative }
}

/// What a version changed; `digest` is exactly what the owner reviews and lands.
struct HeldDiff: Codable, Hashable, Sendable {
    let changes: [HeldChange]
    let digest: String
    let truncated: Bool
}

struct HeldLanding: Codable, Hashable, Sendable {
    let landed: Int
    let refused: Int
    let conflicts: Int
    let undoTokens: [String]
    let summary: String

    enum CodingKeys: String, CodingKey {
        case landed, refused, conflicts, undoTokens = "undo_tokens", summary
    }
}

/// `bestof.estimate`: what a group may cost, before it starts.
struct BestOfEstimate: Codable, Hashable, Sendable {
    let lowUSD: Double
    let typicalUSD: Double
    let highUSD: Double
    /// "recent" (the owner's own runs on that model) or "typical".
    let basis: String

    enum CodingKeys: String, CodingKey {
        case lowUSD = "low_usd", typicalUSD = "typical_usd", highUSD = "high_usd", basis
    }
}

// MARK: - Reports

struct RunReportDocument: Codable, Hashable, Sendable {
    let title: String
    let filename: String
    let markdown: String
}

// MARK: - Notifications (§3)

enum MissionNotification: Hashable, Sendable {
    /// `run.layout`: lifecycle domain "run", action "layout".
    case layout(RunLayout)
    /// `mission.changed`: lifecycle domain "mission", action "changed". Numbers only.
    case changed(version: Int, totals: MissionTotals, spend: SpendChange)
    /// `mission.bestof_discarded`: the copies of a best-of-N group's versions to remove (ids).
    case bestOfDiscarded(groupID: String, workspaceIDs: [String])

    private struct Discarded: Decodable {
        let groupID: String
        let workspaceIDs: [String]
        enum CodingKeys: String, CodingKey { case groupID = "group_id", workspaceIDs = "workspace_ids" }
    }

    private struct Changed: Decodable {
        let version: Int
        let totals: MissionTotals
        let spend: SpendChange
    }

    /// nil for any other lifecycle event, or a payload that doesn't decode.
    static func decode(domain: String, action: String, payload: Data) -> MissionNotification? {
        let decoder = JSONDecoder()
        switch (domain, action) {
        case ("run", "layout"):
            return (try? decoder.decode(RunLayout.self, from: payload)).map { .layout($0) }
        case ("mission", "changed"):
            return (try? decoder.decode(Changed.self, from: payload)).map {
                .changed(version: $0.version, totals: $0.totals, spend: $0.spend)
            }
        case ("mission", "bestof_discarded"):
            guard let note = try? decoder.decode(Discarded.self, from: payload),
                  note.groupID.hasPrefix("bestof-") else { return nil }
            return .bestOfDiscarded(groupID: note.groupID,
                                    workspaceIDs: Array(note.workspaceIDs.filter(ClonedWorkspace.isValidID).prefix(8)))
        default:
            return nil
        }
    }
}
