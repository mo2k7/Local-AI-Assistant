//
//  LibrarySkillSource.swift
//  AIAgentUI
//
//  Session 4. The Skills library's rows from Session 2's `SkillsLibraryModel` (the same
//  library Settings › Skills shows, reloaded on every `skill` lifecycle event). A skill is on
//  in a workspace by that workspace's override, else by its own toggle; only a skill whose
//  current content is approved is on anywhere. Switching it in the library sets the
//  workspace's override (`skill.set_enabled` with `workspace_id`).
//

import Combine
import Foundation

@MainActor
final class LibrarySkillSource: SkillRowSource {
    let library: SkillsLibraryModel
    /// The shelf reloads its rows whenever the library changes.
    var onChange: (@MainActor () -> Void)?

    private let transport: SkillsInboxTransport
    private let workspaceIDs: @MainActor () -> [String]
    private var entries: [SkillEntryWire]
    private var subscription: AnyCancellable?

    init(library: SkillsLibraryModel, transport: SkillsInboxTransport,
         workspaceIDs: @escaping @MainActor () -> [String]) {
        self.library = library
        self.transport = transport
        self.workspaceIDs = workspaceIDs
        self.entries = library.skills
        // `@Published` sends the new value before it's stored, on the main actor that set it.
        subscription = library.$skills.dropFirst().sink { [weak self] skills in
            MainActor.assumeIsolated {
                self?.entries = skills
                self?.onChange?()
            }
        }
    }

    var skills: [SkillRow] {
        let ids = workspaceIDs()
        return entries.map { Self.row($0, workspaceIDs: ids) }
    }

    func setEnabled(_ key: String, workspaceID: String, _ on: Bool) async throws {
        _ = try await transport.setSkillEnabled(key: key, enabled: on, workspaceID: workspaceID)
        await library.reload()
    }

    static func row(_ entry: SkillEntryWire, workspaceIDs: [String]) -> SkillRow {
        let approved = SkillsLibraryModel.canToggle(entry)
        let enabledIn = approved ? Set(workspaceIDs.filter { entry.workspaces[$0] ?? entry.enabled }) : []
        return SkillRow(id: entry.key, name: entry.name, description: entry.problem ?? entry.description,
                        scope: entry.scope == "global" ? "global" : "project", modes: entry.modes, status: entry.status,
                        enabledIn: enabledIn, uses: entry.uses, lastUsedMs: entry.lastUsedMs, hasScripts: entry.hasScripts)
    }
}
