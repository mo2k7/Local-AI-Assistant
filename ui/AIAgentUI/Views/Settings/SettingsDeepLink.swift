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

    private static var permissionPanes: [Self] {
        #if os(macOS)
        return [.toolPermissions, .withoutAsking, .folders, .agentEnvironment]
        #else
        return [.toolPermissions, .withoutAsking, .folders]
        #endif
    }

    fileprivate var searchKeywords: String {
        switch self {
        case .withoutAsking: return "always allow saved rules automatic approval"
        case .agentEnvironment: return "virtual machine Linux hidden Mac full access helper snapshot rollback"
        default: return ""
        }
    }

    /// Sidebar groups: [General, Model] | Permissions: [Tool Permissions, Without Asking, Folders] | [Privacy].
    static let sidebarGroups: [(title: String?, panes: [SettingsPane])] = [
        (nil, [.general, .model]),
        ("Permissions", permissionPanes),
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
    static func section(_ title: String) -> String { "settings.section.\(title)" }
    static func action(_ id: ToolAction.ID) -> String { "settings.action.\(id)" }
    static func rule(_ id: AlwaysAllowRule.ID) -> String { "settings.rule.\(id.uuidString)" }
    static func tool(_ tool: Tool) -> String { "settings.tool.\(tool.rawValue)" }
}

/// Search uses only static setting names and tool catalogue labels. A result navigates
/// to the existing pane or control; selecting one never invokes the control.
struct SettingsSearchResult: Identifiable, Equatable {
    let pane: SettingsPane
    let title: String
    let anchor: String
    private let keywords: String

    var id: String { "\(pane.rawValue)/\(anchor)" }

    init(_ pane: SettingsPane, _ title: String, keywords: String = "", anchor: String? = nil) {
        self.pane = pane
        self.title = title
        self.keywords = keywords
        self.anchor = anchor ?? SettingsAnchor.section(title)
    }

    static func matches(_ query: String, actions: [ToolAction]) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }

        let paneResults = SettingsPane.sidebarGroups.flatMap(\.panes).map {
            Self($0, $0.title, keywords: $0.searchKeywords,
                 anchor: SettingsAnchor.top)
        }
        var sections: [Self] = [
            .init(.general, "Panel", keywords: "open at login shortcut dock appearance animations snap"),
            .init(.general, "Reading and Responses", keywords: "format style high contrast streaming animation"),
            .init(.general, "Connection", keywords: "reconnect auto-connect backend status"),
            .init(.general, "This Device"),
            .init(.general, "About", keywords: "version"),
            .init(.model, "API key", keywords: "Gemini replace credential reconnect"),
            .init(.model, "Turn on Deep Think for new tasks", keywords: "reasoning depth"),
            .init(.model, "Execution mode", keywords: "direct plan teacher"),
            .init(.model, "Verbosity", keywords: "length response detail"),
            .init(.folders, "Allowed Folders", keywords: "read only change access"),
            .init(.folders, "Always Blocked", keywords: "SSH keychains library"),
            .init(.privacy, "Memory and History", keywords: "saved memories receipts retention audit delete chat"),
            .init(.privacy, "Chats", keywords: "rename session"),
            .init(.privacy, "Web Browsing", keywords: "restriction profile"),
            .init(.privacy, "While You Type", keywords: "prepare answers draft"),
            .init(.privacy, "Sent to Gemini", keywords: "Google data screenshots caching"),
        ]
        #if os(macOS)
        sections.append(.init(.general, "iOS Pairing (Tailscale)", keywords: "iPhone endpoint auth token"))
        #else
        sections.append(.init(.general, "Connect to Mac (Tailscale)", keywords: "pairing endpoint auth token"))
        sections.append(.init(.privacy, "Folder Access", keywords: "granted folders grant cache"))
        #endif

        let tools = Tool.allCases.filter { tool in actions.contains { $0.tool == tool } }.map {
            Self(.toolPermissions, SettingsToolStyle.name($0), keywords: SettingsToolStyle.detail($0),
                 anchor: SettingsAnchor.tool($0))
        }
        let controls = actions.map {
            Self(.toolPermissions, $0.label, keywords: SettingsToolStyle.name($0.tool),
                 anchor: SettingsAnchor.action($0.id))
        }
        let phrase = words.joined(separator: " ")
        let results = (paneResults + sections + tools + controls).filter { result in
            let text = "\(result.pane.label) \(result.title) \(result.keywords)"
            return words.allSatisfy { text.localizedStandardContains(String($0)) }
        }
        // Keep exact and partial label matches ahead of matches on the pane or keywords.
        func rank(_ result: Self) -> Int {
            if result.title.localizedCaseInsensitiveCompare(phrase) == .orderedSame { return 0 }
            return result.title.localizedStandardContains(phrase) ? 1 : 2
        }
        return results.sorted { rank($0) < rank($1) }
    }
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
