//
//  SendQueryIntent.swift
//  AIAgentUI
//
//  Follow-up query intent for Siri snippet buttons and Shortcuts.
//  Uses a pre-filled query so Siri can continue the conversation without
//  re-prompting for free-form speech.
//
//  Wave 3b rewrite: routes through `EngineAdapter` and accepts an
//  optional `sessionID` parameter so a follow-up is threaded into an
//  existing session (spec §2.2, §3.7).  When `sessionID` is nil the
//  adapter allocates a fresh UUID and the legacy engine's implicit
//  history is still used (it persists via AppGroupStorage).
//

#if os(iOS)

import AppIntents
import Foundation
import SwiftUI

/// Sends a query to the AI agent and returns the response as Siri dialog.
///
/// This is the primary intent for conversation follow-ups. The
/// `sessionID` parameter lets snippet buttons resume a specific session
/// — Apple Intelligence and Shortcuts donors fill it automatically.
///
/// Schema: Custom (session-threaded follow-up; spec §2.2 row 2).
struct SendQueryIntent: AppIntent {

    static let title: LocalizedStringResource = "Continue with AI Agent"

    nonisolated(unsafe) static var description: IntentDescription = IntentDescription(
        "Continue an AI Agent conversation from Siri or a snippet follow-up button.",
        categoryName: "Agent"
    )

    static let openAppWhenRun = false

    @Parameter(
        title: "Query",
        description: "What would you like the agent to do?",
        requestValueDialog: IntentDialog("What should AI Agent do next?")
    )
    var query: String

    /// Optional session identifier — when non-nil the engine threads
    /// this turn into the existing session rather than starting fresh.
    /// Stored as `String` because `AppIntent` parameters cannot be
    /// `UUID` directly; the adapter parses it on receipt.
    @Parameter(
        title: "Session",
        description: "Identifier of the session to continue"
    )
    var sessionID: String?

    init() {
        self.query = ""
        self.sessionID = nil
    }

    init(query: String, sessionID: String? = nil) {
        self.query = query
        self.sessionID = sessionID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let idle = EngineAdapter.prepareVoiceLaunch()
            return .result(dialog: "Please choose a follow-up or try a supported phrase such as \"Search with AI Agent\".") {
                SiriAgentView(snapshot: idle.snapshot)
            }
        }

        // Save query for widget display (legacy contract — unchanged).
        AppGroupStorage.shared.addRecentQuery(trimmed)

        // Thread into an existing session if a valid UUID was provided.
        let threadedID = sessionID.flatMap(UUID.init(uuidString:)) ?? UUID()
        let result = await EngineAdapter.submitQuery(
            trimmed,
            sessionID: threadedID,
            originatingSchema: "custom"
        )

        return .result(dialog: "\(result.spokenDialog)") {
            SiriAgentView(snapshot: result.snapshot)
        }
    }
}

#endif
