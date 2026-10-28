//
//  IPCClient+SkillsInbox.swift
//  AIAgentUI
//
//  Session 2 · `IPCClient` as the Skills library's and the Inbox's transport
//  (docs/skills-inbox-protocol.md §1.4, §2.2).
//

import Foundation

private struct SkillsReply: Decodable { let skills: [SkillEntryWire] }
private struct SkillReply: Decodable { let skill: SkillEntryWire }
private struct ExportReply: Decodable {
    let filename: String
    let dataBase64: String

    enum CodingKeys: String, CodingKey {
        case filename
        case dataBase64 = "data_base64"
    }
}
private struct QuitReply: Decodable {
    let marked: Int
}

private struct ActReply: Decodable {
    let ok: Bool
    let runID: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case runID = "run_id"
    }
}
private struct Empty: Decodable {}

extension IPCClient: SkillsInboxTransport {
    private func skillsInboxRPC<Reply: Decodable>(_ method: String, _ params: [String: AnyCodable],
                                                  as type: Reply.Type) async throws -> Reply {
        let content = try await sendSkillsInboxRPC(method: method, params: params)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(content.utf8)) else {
            throw SkillsInboxError.malformedReply(method: method)
        }
        return reply
    }

    func listSkills() async throws -> [SkillEntryWire] {
        try await skillsInboxRPC("skill.list", [:], as: SkillsReply.self).skills
    }

    func reviewSkill(key: String) async throws -> SkillReviewWire {
        try await skillsInboxRPC("skill.get", ["key": AnyCodable(key)], as: SkillReviewWire.self)
    }

    func setSkillEnabled(key: String, enabled: Bool, workspaceID: String?) async throws -> SkillEntryWire {
        var params: [String: AnyCodable] = ["key": AnyCodable(key), "enabled": AnyCodable(enabled)]
        if let workspaceID { params["workspace_id"] = AnyCodable(workspaceID) }
        return try await skillsInboxRPC("skill.set_enabled", params, as: SkillReply.self).skill
    }

    func decideSkill(key: String, contentHash: String, approve: Bool) async throws -> SkillEntryWire {
        try await skillsInboxRPC("skill.decide", [
            "key": AnyCodable(key), "content_hash": AnyCodable(contentHash),
            "decision": AnyCodable(approve ? "approve" : "deny"),
        ], as: SkillReply.self).skill
    }

    func previewSkillImport(githubURL: String) async throws -> SkillImportPreviewWire {
        try await skillsInboxRPC("skill.import_preview", [
            "source": AnyCodable(["kind": "github", "url": githubURL]),
        ], as: SkillImportPreviewWire.self)
    }

    func previewSkillImport(zip: Data) async throws -> SkillImportPreviewWire {
        try await skillsInboxRPC("skill.import_preview", [
            "source": AnyCodable(["kind": "zip", "data_base64": zip.base64EncodedString()]),
        ], as: SkillImportPreviewWire.self)
    }

    func confirmSkillImport(stagingID: String, replace: Bool) async throws -> SkillEntryWire {
        try await skillsInboxRPC("skill.import_confirm", [
            "staging_id": AnyCodable(stagingID), "replace": AnyCodable(replace),
        ], as: SkillReply.self).skill
    }

    func exportSkill(key: String) async throws -> (filename: String, data: Data) {
        let reply = try await skillsInboxRPC("skill.export", ["key": AnyCodable(key)],
                                             as: ExportReply.self)
        guard let data = Data(base64Encoded: reply.dataBase64) else {
            throw SkillsInboxError.malformedReply(method: "skill.export")
        }
        return (reply.filename, data)
    }

    func removeSkill(key: String) async throws {
        _ = try await skillsInboxRPC("skill.remove", ["key": AnyCodable(key)], as: Empty.self)
    }

    func listInbox() async throws -> InboxListWire {
        try await skillsInboxRPC("inbox.list", [:], as: InboxListWire.self)
    }

    func actOnInbox(id: String, action: String, choice: String?) async throws -> String? {
        var params: [String: AnyCodable] = ["id": AnyCodable(id), "action": AnyCodable(action)]
        if let choice { params["choice"] = AnyCodable(choice) }
        return try await skillsInboxRPC("inbox.act", params, as: ActReply.self).runID
    }

    func quitInbox() async throws -> Int {
        try await skillsInboxRPC("inbox.quit", [:], as: QuitReply.self).marked
    }

    func setRunBackground(id: String, on: Bool) async throws {
        _ = try await skillsInboxRPC("run.background", ["id": AnyCodable(id), "on": AnyCodable(on)],
                                     as: Empty.self)
    }

    // The runs protocol's own requests (RunsClient), not new ones.
    func capBackgroundRun(id: String, budget: RunBudget) async throws {
        _ = try await setRunBudget(id, budget)
    }

    func stopBackgroundRun(id: String) async throws {
        _ = try await stopRun(id)
    }
}
