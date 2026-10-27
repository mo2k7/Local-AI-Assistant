//
//  SkillsShelfModel.swift
//  AIAgentUI
//
//  Session 4 (Skills library). Browse skills, enable them per workspace, see when each was
//  used. Session 2 owns `skill.*` and its Swift types (`SkillsLibraryModel`); an adapter
//  feeds these rows from it. Until it lands the library is empty and says why.
//

import Foundation
import Observation

struct SkillRow: Identifiable, Equatable, Sendable {
    /// The skill's key (`skill.*` `key`).
    let id: String
    let name: String
    let description: String
    /// global | project
    let scope: String
    let modes: [String]
    /// enabled | disabled | needs_review | denied | invalid
    let status: String
    var enabledIn: Set<String>
    let uses: Int
    let lastUsedMs: Int?
    let hasScripts: Bool
}

@MainActor
protocol SkillRowSource: AnyObject {
    var skills: [SkillRow] { get }
    func setEnabled(_ key: String, workspaceID: String, _ on: Bool) async throws
}

/// No skills engine yet.
@MainActor
final class EmptySkillSource: SkillRowSource {
    struct Unavailable: Error {}
    var skills: [SkillRow] { [] }
    func setEnabled(_ key: String, workspaceID: String, _ on: Bool) async throws { throw Unavailable() }
}

@MainActor
@Observable
final class SkillsShelfModel {
    var query = ""
    private(set) var rows: [SkillRow]
    private(set) var lastError: String?

    @ObservationIgnored private let source: SkillRowSource

    init(source: SkillRowSource) {
        self.source = source
        self.rows = source.skills
    }

    func reload() { rows = source.skills }

    var filtered: [SkillRow] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.description.localizedCaseInsensitiveContains(q) }
    }

    /// Flips the skill for one workspace at once, and puts it back if the engine refuses.
    func toggle(_ key: String, workspaceID: String) async {
        guard let index = rows.firstIndex(where: { $0.id == key }), Self.canToggle(rows[index].status) else { return }
        let name = rows[index].name
        let on = !rows[index].enabledIn.contains(workspaceID)
        setEnabled(key, workspaceID: workspaceID, on)
        do {
            try await source.setEnabled(key, workspaceID: workspaceID, on)
            lastError = nil
        } catch {
            // The rows may have reloaded while waiting: look the skill up again by key.
            setEnabled(key, workspaceID: workspaceID, !on)
            lastError = "Couldn't change \(name). Try again."
        }
    }

    private func setEnabled(_ key: String, workspaceID: String, _ on: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == key }) else { return }
        if on { rows[index].enabledIn.insert(workspaceID) } else { rows[index].enabledIn.remove(workspaceID) }
    }

    static func lastUsedLabel(_ ms: Int?, nowMs: Int) -> String {
        guard let ms else { return "Never used" }
        let seconds = max(nowMs - ms, 0) / 1_000
        if seconds < 60 { return "Used just now" }
        func plural(_ n: Int, _ unit: String) -> String { "Used \(n) \(unit)\(n == 1 ? "" : "s") ago" }
        if seconds < 3_600 { return plural(seconds / 60, "minute") }
        if seconds < 86_400 { return plural(seconds / 3_600, "hour") }
        return plural(seconds / 86_400, "day")
    }

    /// Only reviewed skills can be switched; a skill that needs review, was denied or is
    /// invalid stays off whatever the view does (the backend enforces this too).
    static func canToggle(_ status: String) -> Bool { status == "enabled" || status == "disabled" }

    static func statusTitle(_ status: String) -> String? {
        switch status {
        case "needs_review": return "Needs Review"
        case "denied": return "Denied"
        case "invalid": return "Invalid"
        default: return nil
        }
    }
}
