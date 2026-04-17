//
//  AgentShortcuts.swift
//  AIAgentUI
//
//  Registers all agent shortcuts for Spotlight, Siri, and the Shortcuts app.
//
//  IMPORTANT: Phrase design rules (from WWDC22/25 + Apple Developer Forums):
//  - Verbs "Ask", "Tell", "Call", "Message", "Send" are reserved by Siri's
//    messaging/calling system domains and will route to Contacts, not your app.
//  - Use preposition patterns: "[verb] with/in \(.applicationName)"
//  - Or app-name-first: "\(.applicationName) [action]"
//  - String parameters CANNOT be interpolated — only AppEnum/AppEntity.
//  - Each phrase MUST contain \(.applicationName).
//
//  Wave 3b: phrase list expanded per spec §2.6 (8 intents registered;
//  the ninth — `CancelAgentTaskIntent` — is invoked from the Live
//  Activity cancel button and is intentionally NOT voice-facing).
//

#if os(iOS)

import AppIntents

/// Provides discoverable shortcuts for Spotlight, Siri, Shortcuts app, and Action Button.
struct AgentShortcuts: AppShortcutsProvider {

    static var appShortcuts: [AppShortcut] {
        // 1 — Primary free-form query (AskAgentIntent).
        //     Verbs chosen to avoid Contacts routing.
        AppShortcut(
            intent: AskAgentIntent(),
            phrases: [
                "Search with \(.applicationName)",
                "Use \(.applicationName)",
                "Query \(.applicationName)",
                "\(.applicationName) help",
                "\(.applicationName) search",
                "Chat with \(.applicationName)",
                "Run \(.applicationName)",
                "Have \(.applicationName) do it",
            ],
            shortTitle: "Query AI Agent",
            systemImageName: "brain.head.profile"
        )

        // 2 — Session continuation (SendQueryIntent).
        AppShortcut(
            intent: SendQueryIntent(),
            phrases: [
                "Continue with \(.applicationName)",
                "\(.applicationName) follow up",
            ],
            shortTitle: "Continue",
            systemImageName: "arrow.triangle.2.circlepath"
        )

        // 3 — Launch / cold start (LaunchAgentIntent).
        AppShortcut(
            intent: LaunchAgentIntent(),
            phrases: [
                "Launch \(.applicationName)",
                "Start \(.applicationName)",
                "Open \(.applicationName)",
                "Activate \(.applicationName)",
            ],
            shortTitle: "Launch Agent",
            systemImageName: "brain"
        )

        // 4 — Folder grant (GrantFolderAccessIntent).
        //     Voice-facing so the user can pre-grant from "Hey Siri".
        AppShortcut(
            intent: GrantFolderAccessIntent(),
            phrases: [
                "Give \(.applicationName) folder access",
                "Grant access for \(.applicationName)",
                "\(.applicationName) new folder",
            ],
            shortTitle: "Grant Folder Access",
            systemImageName: "folder.badge.plus"
        )

        // 5 — File search (QuickFileSearchIntent).
        AppShortcut(
            intent: QuickFileSearchIntent(),
            phrases: [
                "Search files with \(.applicationName)",
                "Find files in \(.applicationName)",
                "\(.applicationName) find file",
            ],
            shortTitle: "Search Files",
            systemImageName: "doc.text.magnifyingglass"
        )

        // 6 — Web search (WebSearchIntent).
        AppShortcut(
            intent: WebSearchIntent(),
            phrases: [
                "Search the web with \(.applicationName)",
                "Browse with \(.applicationName)",
                "\(.applicationName) web search",
            ],
            shortTitle: "Web Search",
            systemImageName: "globe"
        )

        // 7 — Create note (CreateNoteIntent).
        AppShortcut(
            intent: CreateNoteIntent(),
            phrases: [
                "Create a note with \(.applicationName)",
                "Write a note in \(.applicationName)",
                "\(.applicationName) new note",
            ],
            shortTitle: "Create Note",
            systemImageName: "note.text.badge.plus"
        )

        // 8 — View document (ViewDocumentIntent).
        AppShortcut(
            intent: ViewDocumentIntent(),
            phrases: [
                "Show the \(.applicationName) document",
                "View that file in \(.applicationName)",
            ],
            shortTitle: "View Document",
            systemImageName: "doc.text"
        )
    }
}

#endif
