//
//  NewRunDraft.swift
//  AIAgentUI
//
//  Session 4. What the New Run sheet collects (task, skills, budget, mode, Best-of-N,
//  background, Deep Think) and the `RunSpec` it becomes (`docs/runs-protocol.md` §4.1).
//

import Foundation

struct NewRunDraft: Equatable {
    static let maxTaskLength = 20_000
    static let maxSkills = 16

    var task: String
    var skills: [String] = []
    var maxTokens: Int?
    var maxMinutes: Int?
    var maxCostUSD: Double?
    var mode: AgentMode = .direct
    /// Which skill set the run uses (Session 2): code | research | assistant.
    var skillMode: String = "assistant"
    var background = false
    var deepThink = false
    /// Session 3: Best-of-N versions make real changes, each in its own copy (landed when picked).
    var bestOfEdits = false
    private var bestOfValue = 1

    /// Run the task 1–4 ways and keep the best (Session 3's Best-of-N).
    var bestOf: Int {
        get { bestOfValue }
        set { bestOfValue = min(max(newValue, 1), 4) }
    }

    init(task: String = "") {
        self.task = task
    }

    /// Session 2: the cost cap once "Run in Background" changes. Turning it on with no cost cap
    /// fills in the owner's cap for new background tasks (shown in the Cost field); a cap the
    /// owner typed is never overwritten; turning it off changes nothing. Without a new-task cap
    /// the field stays empty (no default spend limit).
    static func costCap(background on: Bool, current: Double?, newTaskCap: Double?) -> Double? {
        on && current == nil ? newTaskCap : current
    }

    private var trimmedTask: String { task.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The first problem to show, or nil when the draft can start.
    func validate() -> String? {
        if trimmedTask.isEmpty { return "Describe the task." }
        if trimmedTask.count > Self.maxTaskLength { return "Keep the task under 20,000 characters." }
        if skills.count > Self.maxSkills { return "Pick at most 16 skills." }
        return nil
    }

    func spec(workspaceID: String) -> RunSpec {
        var spec = RunSpec(task: trimmedTask, workspaceID: workspaceID, mode: mode)
        spec.skills = skills
        spec.skillMode = skillMode
        spec.deepThink = deepThink
        spec.budget = RunBudget(maxTokens: maxTokens, maxSeconds: maxMinutes.map { $0 * 60 }, maxCostUSD: maxCostUSD)
        return spec
    }
}

extension AgentMode {
    var title: String {
        switch self {
        case .direct: return "Direct"
        case .plan: return "Plan"
        case .teacher: return "Teacher"
        }
    }
}
