//
//  SettingsDeepLink.swift
//  AIAgentUI
//
//  Redesign (T11) Settings 1a "By setting type": the sidebar destinations and the
//  deep links other surfaces use to open a pane (T13 wires the callers, e.g. an
//  approval card's "Edit in Settings").
//

import Foundation

/// A sidebar destination (Settings.logic.md, variant a `nav`).
enum SettingsPane: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case model
    case toolPermissions
    case withoutAsking
    case folders
    case agentEnvironment
    case privacy

    var id: String { rawValue }

    /// Sidebar label.
    var label: String {
        switch self {
        case .general: return "General"
        case .model: return "Model"
        case .toolPermissions: return "Tool Permissions"
        case .withoutAsking: return "Without Asking"
        case .folders: return "Folders"
        case .agentEnvironment: return "Agent Environment"
        case .privacy: return "Privacy"
        }
    }

    /// Title bar text (`paneTitle`).
    var title: String {
        switch self {
        case .withoutAsking: return "Allowed Without Asking"
        default: return label
        }
    }

    var icon: IconKey {
        switch self {
        case .general: return .gear
        case .model: return .cpu
        case .toolPermissions: return .sliders
        case .withoutAsking: return .check
        case .folders: return .folder
        case .agentEnvironment: return .terminal
        case .privacy: return .eye
        }
    }

    var tile: SettingsTile {
        switch self {
        case .general: return .gray
        case .model: return .blue
        case .toolPermissions: return .graphite
        case .withoutAsking: return .green
        case .folders: return .blue
        case .agentEnvironment: return .graphite
        case .privacy: return .teal
        }
    }

    /// Sidebar groups: [General, Model] | Permissions: [Tool Permissions, Without Asking, Folders] | [Privacy].
    static let sidebarGroups: [(title: String?, panes: [SettingsPane])] = [
        (nil, [.general, .model]),
        ("Permissions", [.toolPermissions, .withoutAsking, .folders, .agentEnvironment]),
        (nil, [.privacy]),
    ]
}

/// Where to open Settings. `.rule` opens Allowed Without Asking, scrolls to the rule and
/// pulses its outline (stFlash 1.4 s × 2). `.toolPermissions` opens Tool Permissions at
/// that tool's section.
enum SettingsDeepLink: Hashable, Sendable {
    case pane(SettingsPane)
    case rule(AlwaysAllowRule.ID)
    case toolPermissions(Tool)

    var pane: SettingsPane {
        switch self {
        case .pane(let pane): return pane
        case .rule: return .withoutAsking
        case .toolPermissions: return .toolPermissions
        }
    }

    /// The id the pane scrolls to, if any.
    var scrollTarget: String? {
        switch self {
        case .pane: return nil
        case .rule(let id): return SettingsAnchor.rule(id)
        case .toolPermissions(let tool): return SettingsAnchor.tool(tool)
        }
    }
}

/// Scroll anchors inside a pane.
enum SettingsAnchor {
    static let top = "settings.top"
    static func rule(_ id: AlwaysAllowRule.ID) -> String { "settings.rule.\(id.uuidString)" }
    static func tool(_ tool: Tool) -> String { "settings.tool.\(tool.rawValue)" }
}

/// Back / forward history for the title bar chevrons.
struct SettingsHistory: Equatable, Sendable {
    private(set) var current: SettingsPane
    private(set) var back: [SettingsPane] = []
    private(set) var forward: [SettingsPane] = []

    init(_ start: SettingsPane) { current = start }

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    mutating func go(_ pane: SettingsPane) {
        guard pane != current else { return }
        back.append(current)
        forward.removeAll()
        current = pane
    }

    mutating func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(current)
        current = previous
    }

    mutating func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(current)
        current = next
    }
}
