//
//  AskAgentIntent.swift
//  AIAgentUI
//
//  Primary App Intent for free-form agent requests.
//  Triggered from Spotlight, Siri, Shortcuts, or Action Button using
//  non-conflicting phrases such as "Search with AI Agent".
//
//  Wave 3b rewrite: all engine work routes through `EngineAdapter`,
//  which today wraps the legacy `SiriAgentEngine` and in Wave 5 swaps
//  to the real `AIAgentCore.SiriAgentEngine`.  No narrow actions here
//  — this is a free-form entry point that always hands off to the
//  full agent loop (spec §2.3).
//

#if os(iOS)

import AppIntents
import SwiftUI

/// Primary App Intent that lets the user ask the AI agent a free-form question
/// or give it a task. Exposed to Spotlight, Siri, Shortcuts, Action Button,
/// and widgets. Executes entirely in the background — the app never opens
/// (`openAppWhenRun = false`) so the user stays in the Siri overlay.
///
/// Schema: Custom (primary free-form entry — no Apple Intelligence schema).
struct AskAgentIntent: AppIntent {

    static let title: LocalizedStringResource = "Search with AI Agent"

    nonisolated(unsafe) static var description: IntentDescription =
        "Send a request to AI Agent using Siri, Spotlight, or Shortcuts. Returns an inline Siri response with follow-up actions."

    /// Execute in the background — results come back to Siri/Widget inline.
    static let openAppWhenRun = false

    @Parameter(
        title: "Query",
        description: "What would you like the agent to do?",
        requestValueDialog: IntentDialog("What should AI Agent do?")
    )
    var query: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let idle = EngineAdapter.prepareVoiceLaunch()
            return .result(dialog: "Please say what you want AI Agent to do. For example: \"Search with AI Agent\" and then choose a suggestion below.") {
                SiriAgentView(snapshot: idle.snapshot)
            }
        }

        let result = await EngineAdapter.submitQuery(trimmed)
        return .result(dialog: "\(result.spokenDialog)") {
            SiriAgentView(snapshot: result.snapshot)
        }
    }
}

// MARK: - Notification Name

extension Notification.Name {
    /// Posted when an App Intent delivers a query to the agent.
    static let intentQueryReceived = Notification.Name("intentQueryReceived")
}

#endif
