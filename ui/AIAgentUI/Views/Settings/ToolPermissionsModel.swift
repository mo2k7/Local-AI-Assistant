//
//  ToolPermissionsModel.swift
//  AIAgentUI
//
//  Redesign (T11): the rules of Settings › Tool Permissions, kept out of the view so they
//  can be tested.
//
//  - High risk is never Allow.
//  - Nothing goes above the backend's floor (`max_level`, CONFLICTS C14): Settings can only
//    keep or tighten what the host already enforces.
//  - Loosening anything (C14 + T01) goes through the Touch ID sheet first, then
//    `TouchIDGateModel` (the repo's owner authenticator; no new LAContext path), and only
//    then reaches `PermissionStore.setLevel(ownerAuthenticated: true)`.
//  - Tightening is instant, no auth.
//  - Reset per tool goes back to the defaults; it needs Touch ID only if it loosens.
//
//  The store is a view model over IPC (C4). Live, levels are `.unavailable` (BACKEND.md R2),
//  and the pane shows the catalogue in an honest unavailable state.
//

import Foundation
import Observation

@MainActor
@Observable
final class ToolPermissionsModel {
    /// A loosening change waiting for the owner on the Touch ID sheet.
    enum PendingAuth: Equatable, Sendable {
        case level(ToolAction.ID, from: PermissionLevel, to: PermissionLevel)
        case reset(Tool)
    }

    enum Outcome: Equatable, Sendable {
        /// Already at that level.
        case unchanged
        /// Not offered (high risk Allow, above the floor, locked or unavailable).
        case blocked
        /// The Touch ID sheet is up (`pendingAuth`).
        case needsTouchID
        /// The backend accepted the change.
        case applied
        /// Owner auth failed or was cancelled; nothing changed.
        case notAuthenticated
        /// The backend refused or failed.
        case failed(String)
    }

    /// Fixed app copy for the system prompt (never agent text).
    static let authReason = "Loosen a permission in AI Agent Settings"
    static let highRiskTip = "High-risk actions always ask with Touch ID"
    static let floorTip = "AI Agent always asks before this. It can’t be loosened from Settings."
    static let unavailableText = "Levels aren’t adjustable from the app yet. Each tool still asks on its own approval card, as it does today."

    let store: PermissionStore
    let gate: TouchIDGateModel
    private(set) var pendingAuth: PendingAuth?

    init(store: PermissionStore, gate: TouchIDGateModel) {
        self.store = store
        self.gate = gate
    }

    // MARK: State

    var isAvailable: Bool { store.levelsState == .loaded }

    var unavailableMessage: String? {
        switch store.levelsState {
        case .unavailable: return Self.unavailableText
        case .failed(let message): return message
        case .idle, .loading, .loaded: return nil
        }
    }

    var tools: [Tool] { Tool.allCases.filter { tool in store.catalog.contains { $0.tool == tool } } }

    func actions(for tool: Tool) -> [ToolAction] { store.catalog.filter { $0.tool == tool } }

    func level(for action: ToolAction) -> PermissionLevel? { store.level(for: action.id) }

    func isChanged(_ tool: Tool) -> Bool { actions(for: tool).contains { store.isChanged($0) } }

    /// HIGH RISK at Never (or when the level is unknown), TOUCH ID otherwise. Nil for normal actions.
    func badge(for action: ToolAction) -> SettingsRiskBadge? {
        guard action.isHighRisk else { return nil }
        guard let level = level(for: action) else { return .highRisk }
        return level == .never ? .highRisk : .touchID
    }

    /// "1 allowed · 2 ask first · 1 never" (the hero summary in variant b; used for VoiceOver).
    func summary(for tool: Tool) -> String {
        let levels = actions(for: tool).compactMap { level(for: $0) }
        let allow = levels.filter { $0 == .allow }.count
        let ask = levels.filter { $0 == .askFirst }.count
        let never = levels.filter { $0 == .never }.count
        return "\(allow) allowed · \(ask) ask first · \(never) never"
    }

    // MARK: Floor (C14)

    /// The loosest level the host accepts for `action` (BACKEND.md R2 `max_level`).
    /// High risk is at most Ask First whatever the table says.
    static func maxLevel(for action: ToolAction) -> PermissionLevel {
        let floor = backendFloor[action.id] ?? .askFirst
        if action.isHighRisk && floor == .allow { return .askFirst }
        return floor
    }

    // STUB(T11): the backend doesn't send `max_level` yet (BACKEND.md R2); this is its
    // table, display only. The host enforces the real floor. Unknown ids default to Ask First.
    static let backendFloor: [ToolAction.ID: PermissionLevel] = [
        "files.read": .allow,
        "files.change": .askFirst,
        "files.trash": .askFirst,
        "files.perm": .never,
        "shell.in": .askFirst,
        "shell.out": .askFirst,
        "shell.net": .askFirst,
        "shell.sudo": .askFirst,
        "computer.app": .askFirst,
        "computer.type": .allow,
        "computer.buy": .askFirst,
        "notes.make": .allow,
        "notes.del": .allow,
        "web.search": .allow,
        "web.open": .allow,
        "web.dl": .never,
        "system.set": .askFirst,
        "system.kc": .askFirst,
    ]

    /// Whether `level` can be chosen for `action` at all (never above the floor).
    func isOffered(_ level: PermissionLevel, for action: ToolAction) -> Bool {
        if action.isHighRisk && level == .allow { return false }
        return level.looseness <= Self.maxLevel(for: action).looseness
    }

    /// Why a segment is disabled, for its tooltip.
    func disabledReason(_ level: PermissionLevel, for action: ToolAction) -> String? {
        guard !isOffered(level, for: action) else { return nil }
        return action.isHighRisk ? Self.highRiskTip : Self.floorTip
    }

    // MARK: Changing levels

    /// Applies a tightening at once. A loosening raises the Touch ID sheet instead.
    @discardableResult
    func choose(_ level: PermissionLevel, for action: ToolAction) async -> Outcome {
        guard isAvailable, let current = self.level(for: action) else { return .blocked }
        if current == level { return .unchanged }
        guard isOffered(level, for: action) else { return .blocked }
        if level.isLooser(than: current) {
            pendingAuth = .level(action.id, from: current, to: level)
            return .needsTouchID
        }
        return await apply(level, to: action.id, ownerAuthenticated: false)
    }

    /// Reset a tool to its defaults. Needs Touch ID only when some action would loosen.
    @discardableResult
    func requestReset(_ tool: Tool) async -> Outcome {
        guard isAvailable, isChanged(tool) else { return .unchanged }
        if resetLoosens(tool) {
            pendingAuth = .reset(tool)
            return .needsTouchID
        }
        return await performReset(tool, ownerAuthenticated: false)
    }

    func resetLoosens(_ tool: Tool) -> Bool {
        actions(for: tool).contains { action in
            guard let current = level(for: action) else { return false }
            return action.defaultLevel.isLooser(than: current)
        }
    }

    /// "Use Touch ID" on the sheet: owner auth through the gate, then the change.
    @discardableResult
    func confirmPendingAuth() async -> Outcome {
        guard let pending = pendingAuth else { return .unchanged }
        let authenticated = await authenticateOwner()
        pendingAuth = nil
        guard authenticated else { return .notAuthenticated }
        switch pending {
        case .level(let id, _, let to):
            return await apply(to, to: id, ownerAuthenticated: true)
        case .reset(let tool):
            return await performReset(tool, ownerAuthenticated: true)
        }
    }

    func cancelPendingAuth() {
        pendingAuth = nil
        gate.reset()
    }

    // MARK: Sheet copy

    func sheetBody(for pending: PendingAuth) -> String {
        switch pending {
        case .level(let id, let from, let to):
            guard let action = store.catalog.first(where: { $0.id == id }) else { return "" }
            let tool = SettingsToolStyle.name(action.tool)
            var text = "Change “\(action.label)” in \(tool) from \(Self.title(from)) to \(Self.title(to))."
            if action.isHighRisk {
                text += " AI Agent will still ask with Touch ID each time."
            }
            return text
        case .reset(let tool):
            return "Reset \(SettingsToolStyle.name(tool)) to its defaults. Some of its actions will ask less often."
        }
    }

    static func title(_ level: PermissionLevel) -> String {
        switch level {
        case .allow: return "Allow"
        case .askFirst: return "Ask First"
        case .never: return "Never"
        }
    }

    // MARK: Private

    private func apply(_ level: PermissionLevel, to id: ToolAction.ID, ownerAuthenticated: Bool) async -> Outcome {
        do {
            try await store.setLevel(level, for: id, ownerAuthenticated: ownerAuthenticated)
            return .applied
        } catch {
            return .failed(Self.message(for: error))
        }
    }

    private func performReset(_ tool: Tool, ownerAuthenticated: Bool) async -> Outcome {
        do {
            try await store.reset(tool, ownerAuthenticated: ownerAuthenticated)
            return .applied
        } catch {
            return .failed(Self.message(for: error))
        }
    }

    /// Runs the owner authenticator once. True only on a real success.
    private func authenticateOwner() async -> Bool {
        let ran = RanFlag()
        return await withCheckedContinuation { continuation in
            gate.perform(
                requiresOwnerAuth: true,
                reason: Self.authReason,
                action: { ran.value = true },
                onResult: { outcome in
                    continuation.resume(returning: ran.value && outcome == .authenticated)
                }
            )
        }
    }

    @MainActor
    private final class RanFlag {
        var value = false
    }

    static func message(for error: Error) -> String {
        switch LivePermissionBackend.permissionError(for: error) {
        case .unavailable(let message): return message
        case .backend(let message): return message
        case .needsTouchID: return "This change needs Touch ID."
        case .highRiskCannotBeAllow: return highRiskTip
        case .unknownAction: return "That action isn’t known."
        }
    }
}
