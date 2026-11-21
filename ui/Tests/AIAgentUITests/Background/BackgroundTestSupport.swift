import Foundation
@testable import AIAgentApp

/// A scripted `SkillsInboxTransport` that records every call.
@MainActor
final class FakeSkillsInboxTransport: SkillsInboxTransport {
    var skills: [SkillEntryWire] = []
    var review: SkillReviewWire?
    var preview: SkillImportPreviewWire?
    var inbox = InboxListWire(items: [], openCount: 0, runningBackground: 0)
    var failNextToggle = false
    private(set) var calls: [String] = []

    func listSkills() async throws -> [SkillEntryWire] {
        calls.append("skill.list")
        return skills
    }

    func reviewSkill(key: String) async throws -> SkillReviewWire {
        calls.append("skill.get \(key)")
        guard let review else { throw IPCRequestError.refused(reason: "not_found", message: "x") }
        return review
    }

    func setSkillEnabled(key: String, enabled: Bool, workspaceID: String?) async throws
        -> SkillEntryWire {
        calls.append("skill.set_enabled \(key) \(enabled)")
        if failNextToggle {
            failNextToggle = false
            throw IPCRequestError.refused(reason: "busy", message: "The skill library is busy.")
        }
        guard let index = skills.firstIndex(where: { $0.key == key }) else {
            throw IPCRequestError.refused(reason: "not_found", message: "x")
        }
        skills[index].enabled = enabled
        skills[index].status = enabled ? "enabled" : "disabled"
        return skills[index]
    }

    func decideSkill(key: String, contentHash: String, approve: Bool) async throws -> SkillEntryWire {
        calls.append("skill.decide \(key) \(contentHash) \(approve)")
        guard let index = skills.firstIndex(where: { $0.key == key }) else {
            throw IPCRequestError.refused(reason: "not_found", message: "x")
        }
        skills[index].status = approve ? "enabled" : "denied"
        return skills[index]
    }

    func previewSkillImport(githubURL: String) async throws -> SkillImportPreviewWire {
        calls.append("skill.import_preview github \(githubURL)")
        guard let preview else { throw IPCRequestError.refused(reason: "invalid_params", message: "Bad link.") }
        return preview
    }

    func previewSkillImport(zip: Data) async throws -> SkillImportPreviewWire {
        calls.append("skill.import_preview zip \(zip.count)")
        guard let preview else { throw IPCRequestError.refused(reason: "invalid_params", message: "Bad zip.") }
        return preview
    }

    func confirmSkillImport(stagingID: String, replace: Bool) async throws -> SkillEntryWire {
        calls.append("skill.import_confirm \(stagingID) \(replace)")
        let entry = SkillEntryWire.sample(key: "global:\(preview?.name ?? "x")", name: preview?.name ?? "x")
        skills.append(entry)
        return entry
    }

    func exportSkill(key: String) async throws -> (filename: String, data: Data) {
        calls.append("skill.export \(key)")
        return ("\(key.split(separator: ":").last ?? "skill").zip", Data([0x50, 0x4b]))
    }

    func removeSkill(key: String) async throws {
        calls.append("skill.remove \(key)")
        skills.removeAll { $0.key == key }
    }

    func listInbox() async throws -> InboxListWire {
        calls.append("inbox.list")
        return inbox
    }

    func actOnInbox(id: String, action: String, choice: String?) async throws -> String? {
        calls.append("inbox.act \(id) \(action) \(choice ?? "-")")
        let run = inbox.items.first { $0.id == id }?.runID
        inbox.items.removeAll { $0.id == id }
        if action == "resume" { return run }  // the same run goes on
        return action == "run_again" ? "run-0000000000000000000000000000000b" : nil
    }

    func quitInbox() async throws -> Int {
        calls.append("inbox.quit")
        return inbox.running.count
    }

    func setRunBackground(id: String, on: Bool) async throws {
        calls.append("run.background \(id) \(on)")
        if let runControlError { throw runControlError }
    }

    /// Thrown by a background, cap or stop request (the run already ended, say).
    var runControlError: Error?

    func capBackgroundRun(id: String, budget: RunBudget) async throws {
        if let runControlError { throw runControlError }
        func text<T>(_ value: T?) -> String { value.map { "\($0)" } ?? "nil" }
        calls.append("run.budget \(id) tokens=\(text(budget.maxTokens)) "
                     + "seconds=\(text(budget.maxSeconds)) cost=\(text(budget.maxCostUSD))")
    }

    func stopBackgroundRun(id: String) async throws {
        if let runControlError { throw runControlError }
        calls.append("run.stop \(id)")
        inbox.running.removeAll { $0.runID == id }
        inbox.runningBackground = inbox.running.count
    }
}

extension SkillEntryWire {
    static func sample(key: String, name: String, scope: String = "global",
                       rootLabel: String = "Global", status: String = "enabled",
                       modes: [String] = [], enabled: Bool = true) -> SkillEntryWire {
        SkillEntryWire(key: key, name: name, description: "Use for \(name).", modes: modes,
                       scope: scope, folder: "/tmp/\(name)", rootLabel: rootLabel,
                       contentHash: String(repeating: "a", count: 64), files: ["SKILL.md"],
                       hasScripts: false, source: nil, status: status, problem: nil,
                       enabled: enabled, workspaces: [:], uses: 0, lastUsedMs: nil)
    }
}

extension InboxItemWire {
    static func sample(id: String, kind: String, created: Int, background: Bool = true,
                       runID: String = "run-0000000000000000000000000000000a") -> InboxItemWire {
        InboxItemWire(
            id: id, kind: kind, runID: runID, workspaceID: "general", title: "Compare prices",
            createdMs: created, updatedMs: created, background: background,
            question: kind == "question"
                ? InboxQuestionWire(questionID: "q-1", text: "Budget reached",
                                    choices: ["Continue", "Stop"]) : nil,
            approval: kind == "approval"
                ? InboxApprovalWire(approvalID: "approval-1", tool: "shell", title: "Run command",
                                    detail: "npm test", risk: "medium", requiresOwnerAuth: false,
                                    expiresAtMs: 1_793_145_600_000) : nil,
            result: kind == "result"
                ? InboxResultWire(outcome: "done", state: "done", taskID: "task-1",
                                  sentence: "Compared 4 prices.", error: nil, retryOf: nil,
                                  retriedBy: nil, costUSD: 0.01) : nil)
    }
}
