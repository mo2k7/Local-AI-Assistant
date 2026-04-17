//
//  LaunchAgentIntent.swift
//  AIAgentUI
//
//  Primary Siri entry point — "Launch AI Agent" / "Start AI Agent".
//  If a query is provided, processes it immediately.
//  Otherwise prompts the user for free-form speech.
//
//  Wave 3b rewrite: uses `EngineAdapter` so the same engine surface
//  is shared with `AskAgentIntent` / `SendQueryIntent`.  Preserves the
//  legacy behaviour of falling back to an idle "voice launch" snapshot
//  when Siri returns an empty follow-up.
//

#if os(iOS)

import AppIntents
import SwiftUI

/// Primary intent triggered by "Launch AI Agent".
///
/// When triggered with a query parameter (via Shortcuts or follow-up),
/// processes it and returns the AI response. When triggered without
/// a query (pure "launch" phrase), returns a ready prompt snapshot so
/// the Siri overlay still renders a useful live surface.
///
/// Schema: Custom (entry-point launch; spec §2.2 row 3).
struct LaunchAgentIntent: AppIntent {

    static let title: LocalizedStringResource = "Launch AI Agent"

    nonisolated(unsafe) static var description: IntentDescription = IntentDescription(
        "Start the AI Agent for voice commands. The agent runs directly in Siri — no app opening needed.",
        categoryName: "Agent"
    )

    static let openAppWhenRun = false

    @Parameter(
        title: "Query",
        description: "Optional initial query to process immediately",
        requestValueDialog: IntentDialog("What should AI Agent do?")
    )
    var query: String?

    init() {}

    init(query: String?) {
        self.query = query
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        var trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if trimmedQuery.isEmpty {
            trimmedQuery = try await $query.requestValue(
                IntentDialog("What should AI Agent do?")
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if !trimmedQuery.isEmpty {
            let result = await EngineAdapter.submitQuery(trimmedQuery)
            return .result(dialog: "\(result.spokenDialog)") {
                SiriAgentView(snapshot: result.snapshot)
            }
        }

        // Fallback: Siri returned an empty follow-up — show the ready
        // state so the snippet still renders a useful UI.
        let idle = EngineAdapter.prepareVoiceLaunch()
        return .result(dialog: "AI Agent is ready. Say a task like \"search my resume\" or tap a suggestion below.") {
            SiriAgentView(snapshot: idle.snapshot)
        }
    }
}

#endif
