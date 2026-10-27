//
//  RunWireModels.swift
//  AIAgentUI
//
//  Swift mirrors of the agent-runs wire (docs/runs-protocol.md). Field names follow the
//  backend's snake_case exactly; tests decode the backend's own fixtures.
//

import Foundation

typealias RunID = String

enum RunState: String, Codable, Hashable, Sendable, CaseIterable {
    case queued, working, needsYou = "needs_you", paused, done, failed, stopped

    var isTerminal: Bool { self == .done || self == .failed || self == .stopped }
}

struct RunBudget: Codable, Hashable, Sendable {
    var maxTokens: Int?
    var maxSeconds: Int?
    var maxCostUSD: Double?

    init(maxTokens: Int? = nil, maxSeconds: Int? = nil, maxCostUSD: Double? = nil) {
        self.maxTokens = maxTokens
        self.maxSeconds = maxSeconds
        self.maxCostUSD = maxCostUSD
    }

    enum CodingKeys: String, CodingKey {
        case maxTokens = "max_tokens", maxSeconds = "max_seconds", maxCostUSD = "max_cost_usd"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(maxTokens, forKey: .maxTokens)
        try c.encode(maxSeconds, forKey: .maxSeconds)
        try c.encode(maxCostUSD, forKey: .maxCostUSD)
    }
}

struct RunSpec: Codable, Hashable, Sendable {
    var task: String
    var workspaceID: String = "general"
    var mode: AgentMode = .direct
    var skills: [String] = []
    var skillMode: String = "assistant"
    var budget: RunBudget = RunBudget()
    var parent: RunID?
    var model: String?
    var deepThink: Bool = false
    var retryOf: RunID?
    var continues: RunID?
    var continuesSession: String?
    /// The chat session that delegated this run (Session 3). Host-set: read, never sent.
    var leadSession: String?
    /// Files attached to the task; the backend checks each one as for a chat prompt.
    var inputPaths: [String] = []

    init(task: String, workspaceID: String = "general", mode: AgentMode = .direct,
         budget: RunBudget = RunBudget(), model: String? = nil, deepThink: Bool = false,
         continues: RunID? = nil) {
        self.task = task
        self.workspaceID = workspaceID
        self.mode = mode
        self.budget = budget
        self.model = model
        self.deepThink = deepThink
        self.continues = continues
    }

    enum CodingKeys: String, CodingKey {
        case task, mode, skills, budget, parent, model, continues
        case workspaceID = "workspace_id", skillMode = "skill_mode", deepThink = "deep_think"
        case retryOf = "retry_of", continuesSession = "continues_session"
        case leadSession = "lead_session", inputPaths = "input_paths"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        task = try c.decode(String.self, forKey: .task)
        workspaceID = try c.decode(String.self, forKey: .workspaceID)
        mode = try c.decode(AgentMode.self, forKey: .mode)
        skills = try c.decode([String].self, forKey: .skills)
        skillMode = try c.decode(String.self, forKey: .skillMode)
        budget = try c.decode(RunBudget.self, forKey: .budget)
        parent = try c.decodeIfPresent(RunID.self, forKey: .parent)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        deepThink = try c.decode(Bool.self, forKey: .deepThink)
        retryOf = try c.decodeIfPresent(RunID.self, forKey: .retryOf)
        continues = try c.decodeIfPresent(RunID.self, forKey: .continues)
        continuesSession = try c.decodeIfPresent(String.self, forKey: .continuesSession)
        leadSession = try c.decodeIfPresent(String.self, forKey: .leadSession)
        inputPaths = try c.decodeIfPresent([String].self, forKey: .inputPaths) ?? []  // only when set
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(task, forKey: .task)
        try c.encode(workspaceID, forKey: .workspaceID)
        try c.encode(mode, forKey: .mode)
        try c.encode(skills, forKey: .skills)
        try c.encode(skillMode, forKey: .skillMode)
        try c.encode(budget, forKey: .budget)
        try c.encode(parent, forKey: .parent)
        try c.encode(model, forKey: .model)
        try c.encode(deepThink, forKey: .deepThink)
        try c.encode(retryOf, forKey: .retryOf)
        try c.encode(continues, forKey: .continues)
        try c.encode(continuesSession, forKey: .continuesSession)
        if !inputPaths.isEmpty { try c.encode(inputPaths, forKey: .inputPaths) }
    }

    /// `run.start` params: exactly the encoded spec.
    func wireParams() -> [String: AnyCodable] {
        guard let data = try? JSONEncoder().encode(self),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.mapValues { AnyCodable($0) }  // NSNull encodes as JSON null
    }
}

struct PinnedRule: Codable, Hashable, Sendable, Identifiable {
    let ruleID: String
    let text: String
    var id: String { ruleID }

    enum CodingKeys: String, CodingKey { case ruleID = "rule_id", text }
}

struct CheckpointRef: Codable, Hashable, Sendable, Identifiable {
    let checkpoint: String
    let step: Int
    let label: String
    let createdMs: Int
    var id: String { checkpoint }

    enum CodingKeys: String, CodingKey { case checkpoint, step, label, createdMs = "created_ms" }
}

struct RunSnapshot: Codable, Hashable, Sendable, Identifiable {
    let id: RunID
    var spec: RunSpec
    var state: RunState
    var step: String
    var stepIndex: Int = 0
    var startedMs: Int
    var endedMs: Int?
    var tokens: Int
    var costUSD: Double
    var filesTouched: Int
    var approvalsWaiting: Int
    var lastSeq: Int = 0
    var reason: String = ""
    var error: String?
    var background: Bool = false
    var taskID: String?
    var pinnedRules: [PinnedRule] = []
    var checkpoints: [CheckpointRef] = []

    init(id: RunID, spec: RunSpec, state: RunState, step: String, startedMs: Int, tokens: Int,
         costUSD: Double, filesTouched: Int, approvalsWaiting: Int, lastSeq: Int = 0) {
        self.id = id
        self.spec = spec
        self.state = state
        self.step = step
        self.startedMs = startedMs
        self.tokens = tokens
        self.costUSD = costUSD
        self.filesTouched = filesTouched
        self.approvalsWaiting = approvalsWaiting
        self.lastSeq = lastSeq
    }

    enum CodingKeys: String, CodingKey {
        case id, spec, state, step, tokens, reason, error, background, checkpoints
        case stepIndex = "step_index", startedMs = "started_ms", endedMs = "ended_ms"
        case costUSD = "cost_usd", filesTouched = "files_touched"
        case approvalsWaiting = "approvals_waiting", lastSeq = "last_seq", taskID = "task_id"
        case pinnedRules = "pinned_rules"
    }
}

enum RunEventKind: String, Codable, Hashable, Sendable, CaseIterable {
    case status, thought, text, tool, approval
    case approvalResolved = "approval_resolved"
    case question, steer
    case steerStatus = "steer_status"
    case pin, checkpoint, budget, state, finished, error
}

/// One JSON value of an event payload (owner-facing data only, never code).
enum RunPayloadValue: Codable, Hashable, Sendable {
    case string(String), int(Int), double(Double), bool(Bool)
    case array([RunPayloadValue]), object([String: RunPayloadValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([RunPayloadValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: RunPayloadValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    var string: String? { if case .string(let v) = self { return v }; return nil }
    var int: Int? { if case .int(let v) = self { return v }; return nil }
    var number: Double? {
        switch self { case .int(let v): return Double(v); case .double(let v): return v; default: return nil }
    }
    var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    var strings: [String]? {
        guard case .array(let values) = self else { return nil }
        let strings = values.compactMap(\.string)
        return strings.count == values.count ? strings : nil
    }
}

struct AgentRunEvent: Codable, Hashable, Sendable {
    let id: RunID
    let seq: Int
    let kind: RunEventKind
    var payload: [String: RunPayloadValue]
    let atMs: Int

    init(id: RunID, seq: Int, kind: RunEventKind, payload: [String: RunPayloadValue], atMs: Int) {
        self.id = id
        self.seq = seq
        self.kind = kind
        self.payload = payload
        self.atMs = atMs
    }

    enum CodingKeys: String, CodingKey { case id, seq, kind, payload, atMs = "at_ms" }
}

enum SteerHow: String, Codable, Hashable, Sendable {
    case nextStep = "next_step", queue, interrupt
}

enum SteerStatus: String, Codable, Hashable, Sendable {
    case sent, queued, interrupted, applied, dropped
}

struct SteerStatusUpdate: Codable, Hashable, Sendable {
    let id: RunID
    let seq: Int
    let steerID: String
    let status: SteerStatus
    let step: Int?

    enum CodingKeys: String, CodingKey { case id, seq, status, step, steerID = "steer_id" }
}
