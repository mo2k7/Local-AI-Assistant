//
//  ProjectsModel.swift
//  AIAgentUI
//
//  Session 4 (Projects). The owner's projects (each a workspace with its own chats, runs,
//  instructions and private memory) over `ProjectsClient`. Existing workspaces become projects
//  once (same id and name; General never), chats start in a project or as normal chats and move
//  in and out, instructions save as versions. Reloads on `project.changed`.
//

import Foundation
import Observation

@MainActor
@Observable
final class ProjectsModel {
    private(set) var projects: [ProjectWire] = []
    /// The backend answered `project.list` (Projects show only then).
    private(set) var isAvailable = false
    var lastError: String?

    @ObservationIgnored private let client: ProjectsClient

    init(client: ProjectsClient) {
        self.client = client
    }

    /// Projects that aren't in the Trash, A to Z.
    var live: [ProjectWire] {
        projects.filter { $0.trashedMs == nil }
            .sorted { ($0.name.localizedLowercase, $0.projectID) < ($1.name.localizedLowercase, $1.projectID) }
    }

    func project(_ id: String) -> ProjectWire? { projects.first { $0.projectID == id } }

    func load() async {
        do {
            projects = try await client.listProjects(includeTrashed: true)
            isAvailable = true
        } catch {
            isAvailable = false
        }
    }

    /// Every workspace the window knows becomes a project once (same id and name). A trashed
    /// project stays in the Trash. Returns how many it created.
    @discardableResult
    func migrate(workspaces: [Workspace]) async -> Int {
        guard isAvailable else { return 0 }
        var created = 0
        for workspace in workspaces where workspace.id != Workspace.generalID && project(workspace.id) == nil {
            if let wire = try? await client.createProject(id: workspace.id, name: workspace.name) {
                apply(wire)
                created += 1
            }
        }
        return created
    }

    @discardableResult
    func create(name: String, id: String? = nil) async -> ProjectWire? {
        let projectID = id ?? Self.newID(for: name, taken: Set(projects.map(\.projectID)))
        do {
            let wire = try await client.createProject(id: projectID, name: name)
            apply(wire)
            lastError = nil
            return wire
        } catch {
            lastError = "Couldn't create the project. Nothing changed."
            return nil
        }
    }

    func rename(_ id: String, name: String) async {
        await change("Couldn't rename the project.") { try await self.client.renameProject(id: id, name: name) }
    }

    @discardableResult
    func saveInstructions(_ id: String, text: String) async -> Bool {
        await change("Couldn't save the instructions. Nothing changed.") {
            try await self.client.setInstructions(id: id, text: text)
        }
    }

    func history(_ id: String) async -> [ProjectInstructionsWire] {
        (try? await client.instructionsHistory(id: id)) ?? []
    }

    @discardableResult
    func trash(_ id: String) async -> Bool {
        await change("Couldn't move the project to the Trash.") { try await self.client.trashProject(id: id) }
    }

    @discardableResult
    func restore(_ id: String) async -> Bool {
        await change("Couldn't restore the project.") { try await self.client.restoreProject(id: id) }
    }

    func newChat(in projectID: String?, title: String? = nil) async -> String? {
        do {
            let id = try await client.createChat(title: title, projectID: projectID)
            lastError = nil
            return id
        } catch {
            lastError = "Couldn't start a chat. Try again."
            return nil
        }
    }

    func renameChat(_ sessionID: String, to title: String) async -> Bool {
        do {
            try await client.renameChat(sessionID: sessionID, title: title)
            lastError = nil
            return true
        } catch {
            lastError = "Couldn't rename that chat."
            return false
        }
    }

    func deleteChat(_ sessionID: String) async -> Bool {
        do {
            try await client.deleteChat(sessionID: sessionID)
            lastError = nil
            return true
        } catch {
            lastError = "Couldn't delete that chat."
            return false
        }
    }

    @discardableResult
    func move(chat sessionID: String, to projectID: String?) async -> Bool {
        do {
            try await client.setChatProject(sessionID: sessionID, projectID: projectID)
            lastError = nil
            return true
        } catch {
            lastError = "Couldn't move that chat. It stays where it was."
            return false
        }
    }

    private func change(_ failure: String, _ work: @escaping () async throws -> ProjectWire) async -> Bool {
        do {
            apply(try await work())
            lastError = nil
            return true
        } catch {
            lastError = failure
            return false
        }
    }

    private func apply(_ wire: ProjectWire) {
        if let index = projects.firstIndex(where: { $0.projectID == wire.projectID }) {
            projects[index] = wire
        } else {
            projects.append(wire)
        }
    }

    /// A project id from its name (the workspace rule: 1–64 of a-z 0-9 . _ -), never General's.
    static func newID(for name: String, taken: Set<String>) -> String {
        var base = WorkspaceStore.slug(forFolder: "/" + name, taken: [])
        if base == "workspace" { base = "project" }
        if base == Workspace.generalID || base == "default" { base += "-project" }
        guard taken.contains(base) else { return base }
        var n = 2
        while taken.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }
}
