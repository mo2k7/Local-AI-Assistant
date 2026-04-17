//
//  EngineAdapter.swift
//  AIAgentUI — Intents
//
//  Temporary adapter for Wave 3b intent rewrites.  Real
//  `IOSGeminiService` + `IOSToolExecutor` conformances to
//  `AIAgentCore.LLMProvider` / `AIAgentCore.ToolExecutorProtocol`
//  land in Wave 5 (see `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §1.3 "File migration plan" and the Wave-5 Xcode-wiring runbook).
//
//  For now this adapter wraps the EXISTING legacy `SiriAgentEngine`
//  (`ui/AIAgentUI/Intents/SiriAgentEngine.swift`) so every rewritten
//  App Intent keeps working end-to-end until the real
//  `AIAgentCore.SiriAgentEngine` is wired through the Xcode project.
//
//  Wave 5 replacement plan
//  -----------------------
//  1. Add `AIAgentCore` as a Swift Package dependency of the main
//     `AIAgentUI` target (and the future `AIAgentIntents.appex`).
//  2. Add conformances:
//       extension IOSGeminiService: AIAgentCore.LLMProvider { … }
//       extension IOSToolExecutor: AIAgentCore.ToolExecutorProtocol { … }
//  3. Replace `EngineAdapter.submitQuery` body with:
//
//         import AIAgentCore
//         let session = SessionContext(sessionID: sessionID, originalQuery: query)
//         let engine = SiriAgentEngine(
//             hostContext: .extensionProcess,
//             session: session,
//             llmProvider: IOSGeminiService.shared,
//             toolExecutor: IOSToolExecutor.shared,
//             progressStore: ProgressStore.shared
//         )
//         let outcome = await engine.submitQuery(query)
//         return LegacyEngineResult.from(outcome, sessionID: sessionID)
//
//  4. Translate `EngineOutcome.completed/escalated/suspended/error` into
//     the `LegacyEngineResult` shape.  The rest of the intent code stays
//     identical because it only consumes `LegacyEngineResult`.
//

#if os(iOS)

import Foundation

// NOTE: `import AIAgentCore` intentionally deferred to Wave 5.  The
// AIAgentCore Swift Package is not yet linked into the `AIAgentUI`
// target via the Xcode project (the package compiles standalone under
// `ui/AIAgentCore/` and is exercised by its own test suite).  Importing
// it here before the Xcode wiring lands would break the main-app build.

/// Thin facade the rewritten intents call instead of talking to any
/// engine directly.  Swapping the implementation at Wave 5 cutover is a
/// one-file change; the call sites stay stable.
@MainActor
enum EngineAdapter {

    // MARK: - Query submission

    /// Submit a query through whichever engine is currently live and
    /// return a shape-stable result the intents can render.
    ///
    /// - Parameters:
    ///   - query: The prompt to send.  Should already be trimmed.
    ///   - sessionID: Identifier for conversation continuity.  Defaults
    ///     to a fresh UUID.  Schema intents pass the same ID across a
    ///     multi-turn follow-up so the session is threaded.
    ///   - originatingSchema: Hint for logging / future analytics —
    ///     "custom", "files.search", "browser.search", "notes.create",
    ///     or "files.openFile".  Not user-visible today; Wave 5 forwards
    ///     it to `AgentEvent.routed(schema:)`.
    /// - Returns: Snapshot + dialog + session id ready to hand back to
    ///   `AppIntent.perform()`.
    static func submitQuery(
        _ query: String,
        sessionID: UUID = UUID(),
        originatingSchema: String = "custom"
    ) async -> LegacyEngineResult {
        // Legacy path (Wave 3b).  The legacy engine persists its own
        // conversation history via AppGroupStorage, so session threading
        // is implicit for now.  Wave 5 replaces this with explicit
        // SessionContext wiring.
        _ = originatingSchema  // reserved for Wave 5 event emission
        let dialog = await SiriAgentEngine.shared.submitQuery(query)
        let snapshot = SiriAgentEngine.shared.currentSnapshot()
        return LegacyEngineResult(
            dialog: dialog,
            snapshot: snapshot,
            sessionID: sessionID
        )
    }

    /// Prepare an idle "voice launch" snapshot.  Used by intents that
    /// receive no query text and need to show a ready-to-listen state
    /// in the Siri overlay.
    static func prepareVoiceLaunch() -> LegacyEngineResult {
        let snapshot = SiriAgentEngine.shared.prepareVoiceLaunch()
        return LegacyEngineResult(
            dialog: "",
            snapshot: snapshot,
            sessionID: UUID()
        )
    }

    /// Drive the legacy `grant_folder_access` flow that presents the
    /// system picker via `IOSToolExecutor`.  Returns a result shaped
    /// exactly like `submitQuery` so the intent can reuse the same
    /// rendering code path.
    static func requestFolderAccess(reason: String?) async -> LegacyEngineResult {
        let dialog = await SiriAgentEngine.shared.requestFolderAccess(reason: reason)
        let snapshot = SiriAgentEngine.shared.currentSnapshot()
        return LegacyEngineResult(
            dialog: dialog,
            snapshot: snapshot,
            sessionID: UUID()
        )
    }

    // MARK: - Result shape

    /// Shape-stable wrapper the intents consume.  Wave 5 preserves this
    /// public surface while swapping the producer from the legacy
    /// `SiriAgentEngine` to `AIAgentCore.SiriAgentEngine`.
    struct LegacyEngineResult: Sendable {
        let dialog: String
        let snapshot: AgentSnapshot    // Legacy snapshot shape; see `SiriAgentEngine.swift`.
        let sessionID: UUID

        /// Truncate for Siri TTS.  Keeps dialog readable when spoken.
        var spokenDialog: String {
            dialog.count > 600 ? String(dialog.prefix(600)) + "…" : dialog
        }

        /// Shorter truncation used for permission-style responses where
        /// the snippet is the primary surface and the dialog is a
        /// brief spoken summary.
        var shortSpokenDialog: String {
            dialog.count > 400 ? String(dialog.prefix(400)) + "…" : dialog
        }
    }
}

#endif
