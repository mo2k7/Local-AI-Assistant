//
//  ToolActionCatalog.swift
//  AIAgentUI
//
//  Every tool action on Settings › Tool Permissions, verbatim from
//  reference/Settings.logic.md (static T). Ids are `<prototype tool id>.<action id>`.
//  The default level is the design's default; the backend's level wins wherever it
//  reports one (CONFLICTS C14).
//

import Foundation

enum ToolActionCatalog {
    static let all: [ToolAction] = [
        // Files
        ToolAction(id: "files.read", tool: .files, label: "Read and search files",
                   detail: "Only inside your allowed folders", defaultLevel: .allow, isHighRisk: false),
        ToolAction(id: "files.change", tool: .files, label: "Move, rename and copy",
                   detail: "Every change can be undone from the receipt", defaultLevel: .askFirst, isHighRisk: false),
        ToolAction(id: "files.trash", tool: .files, label: "Move to Trash",
                   detail: "Put Back from the receipt or the Trash", defaultLevel: .askFirst, isHighRisk: true),
        ToolAction(id: "files.perm", tool: .files, label: "Delete permanently",
                   detail: "Skips the Trash and can’t be undone", defaultLevel: .never, isHighRisk: true),
        // Shell
        ToolAction(id: "shell.in", tool: .shell, label: "Commands in allowed folders",
                   detail: "Read-only commands like ls and git status included", defaultLevel: .askFirst, isHighRisk: false),
        ToolAction(id: "shell.out", tool: .shell, label: "Commands outside allowed folders",
                   detail: "Anywhere else on this Mac", defaultLevel: .askFirst, isHighRisk: true),
        ToolAction(id: "shell.net", tool: .shell, label: "Commands that use the network",
                   detail: "curl, git push, brew install and similar", defaultLevel: .askFirst, isHighRisk: false),
        ToolAction(id: "shell.sudo", tool: .shell, label: "Commands with sudo",
                   detail: "Runs as administrator", defaultLevel: .askFirst, isHighRisk: true),
        // Computer Use
        ToolAction(id: "computer.app", tool: .computerUse, label: "Start using an app",
                   detail: "Asks once per app in each task", defaultLevel: .askFirst, isHighRisk: false),
        ToolAction(id: "computer.type", tool: .computerUse, label: "Click and type in that app",
                   detail: "Any key or mouse move from you pauses it", defaultLevel: .allow, isHighRisk: false),
        ToolAction(id: "computer.buy", tool: .computerUse, label: "Purchases and payments",
                   detail: "App Store, Apple Pay and checkout pages", defaultLevel: .askFirst, isHighRisk: true),
        // Notes
        ToolAction(id: "notes.make", tool: .notes, label: "Create and edit notes",
                   detail: "Stored on this Mac", defaultLevel: .allow, isHighRisk: false),
        ToolAction(id: "notes.del", tool: .notes, label: "Delete notes",
                   detail: "", defaultLevel: .askFirst, isHighRisk: false),
        // Web
        ToolAction(id: "web.search", tool: .web, label: "Search the web",
                   detail: "", defaultLevel: .allow, isHighRisk: false),
        ToolAction(id: "web.open", tool: .web, label: "Open web pages",
                   detail: "Read only, no forms", defaultLevel: .allow, isHighRisk: false),
        ToolAction(id: "web.dl", tool: .web, label: "Download files",
                   detail: "Saved to ~/Downloads", defaultLevel: .askFirst, isHighRisk: false),
        // System and Keychain
        ToolAction(id: "system.set", tool: .system, label: "Change System Settings",
                   detail: "Privacy, network and login items", defaultLevel: .askFirst, isHighRisk: true),
        ToolAction(id: "system.kc", tool: .system, label: "Read passwords and tokens",
                   detail: "From your login keychain", defaultLevel: .askFirst, isHighRisk: true),
    ]

    static func action(id: ToolAction.ID) -> ToolAction? { all.first { $0.id == id } }

    static func actions(for tool: Tool) -> [ToolAction] { all.filter { $0.tool == tool } }
}
