//
//  ProjectsClient.swift
//  AIAgentUI
//
//  Session 4 (Projects). The wire for projects and chats in projects (docs/projects-protocol.md):
//  project.* (owner-only), session.create with a project, session.set_project.
//

import Foundation

struct ProjectInstructionsWire: Codable, Equatable, Sendable {
    let text: String
    let version: Int
    let savedMs: Int

    enum CodingKeys: String, CodingKey {
        case text, version
        case savedMs = "saved_ms"
    }
}

struct ProjectWire: Codable, Equatable, Sendable, Identifiable {
    let projectID: String
    let name: String
    let createdMs: Int
    let updatedMs: Int
    let trashedMs: Int?
    let instructions: ProjectInstructionsWire?

    var id: String { projectID }

    enum CodingKeys: String, CodingKey {
        case name, instructions
        case projectID = "project_id", createdMs = "created_ms", updatedMs = "updated_ms", trashedMs = "trashed_ms"
    }
}

enum ProjectsClientError: Error, Equatable {
    case malformedReply(method: String)
}

@MainActor
protocol ProjectsClient: AnyObject {
    func listProjects(includeTrashed: Bool) async throws -> [ProjectWire]
    func createProject(id: String, name: String) async throws -> ProjectWire
    func renameProject(id: String, name: String) async throws -> ProjectWire
    func setInstructions(id: String, text: String) async throws -> ProjectWire
    func instructionsHistory(id: String) async throws -> [ProjectInstructionsWire]
    func trashProject(id: String) async throws -> ProjectWire
    func restoreProject(id: String) async throws -> ProjectWire
    /// A new chat (session), in a project or a normal chat (nil). Returns its session id.
    func createChat(title: String?, projectID: String?) async throws -> String
    /// Move a chat into a project, or out to the normal chats (nil).
    func setChatProject(sessionID: String, projectID: String?) async throws
    func renameChat(sessionID: String, title: String) async throws
    func deleteChat(sessionID: String) async throws
}

private struct ProjectsReply: Decodable { let projects: [ProjectWire] }
private struct ProjectReply: Decodable { let project: ProjectWire }
private struct HistoryReply: Decodable { let versions: [ProjectInstructionsWire] }
private struct SessionReply: Decodable {
    let sessionID: String
    enum CodingKeys: String, CodingKey { case sessionID = "session_id" }
}

extension IPCClient: ProjectsClient {
    private func projectsRPC<Reply: Decodable>(_ method: String, _ params: [String: AnyCodable],
                                               as type: Reply.Type) async throws -> Reply {
        let content = try await sendProjectsRPC(method: method, params: params)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(content.utf8)) else {
            throw ProjectsClientError.malformedReply(method: method)
        }
        return reply
    }

    func listProjects(includeTrashed: Bool) async throws -> [ProjectWire] {
        try await projectsRPC("project.list", ["include_trashed": AnyCodable(includeTrashed)], as: ProjectsReply.self).projects
    }

    func createProject(id: String, name: String) async throws -> ProjectWire {
        try await projectsRPC("project.create", ["project_id": AnyCodable(id), "name": AnyCodable(name)], as: ProjectReply.self).project
    }

    func renameProject(id: String, name: String) async throws -> ProjectWire {
        try await projectsRPC("project.rename", ["project_id": AnyCodable(id), "name": AnyCodable(name)], as: ProjectReply.self).project
    }

    func setInstructions(id: String, text: String) async throws -> ProjectWire {
        try await projectsRPC("project.set_instructions", ["project_id": AnyCodable(id), "text": AnyCodable(text)],
                              as: ProjectReply.self).project
    }

    func instructionsHistory(id: String) async throws -> [ProjectInstructionsWire] {
        try await projectsRPC("project.instructions_history", ["project_id": AnyCodable(id)], as: HistoryReply.self).versions
    }

    func trashProject(id: String) async throws -> ProjectWire {
        try await projectsRPC("project.trash", ["project_id": AnyCodable(id)], as: ProjectReply.self).project
    }

    func restoreProject(id: String) async throws -> ProjectWire {
        try await projectsRPC("project.restore", ["project_id": AnyCodable(id)], as: ProjectReply.self).project
    }

    func createChat(title: String?, projectID: String?) async throws -> String {
        var params: [String: AnyCodable] = [:]
        if let title { params["title"] = AnyCodable(title) }
        if let projectID { params["project_id"] = AnyCodable(projectID) }
        return try await projectsRPC("session.create", params, as: SessionReply.self).sessionID
    }

    func setChatProject(sessionID: String, projectID: String?) async throws {
        _ = try await sendProjectsRPC(method: "session.set_project", params: [
            "session_id": AnyCodable(sessionID), "project_id": AnyCodable(projectID as Any? ?? NSNull()),
        ])
    }

    func renameChat(sessionID: String, title: String) async throws {
        _ = try await sendProjectsRPC(method: "session.rename", params: [
            "session_id": AnyCodable(sessionID), "title": AnyCodable(title),
        ])
    }

    func deleteChat(sessionID: String) async throws {
        _ = try await sendProjectsRPC(method: "session.delete", params: ["session_id": AnyCodable(sessionID)])
    }
}
