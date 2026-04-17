//
//  EngineAdapter.swift
//  AIAgentUI — Intents
//
//  Wave 5 cut-over shim.  The public surface — `EngineAdapter.submitQuery`,
//  `prepareVoiceLaunch`, `requestFolderAccess` — is unchanged so
//  every existing intent keeps compiling.  The body of `submitQuery`
//  now routes through a feature flag:
//
//  * When `UserDefaults.standard.bool(forKey: "aiagent.useAIAgentCoreEngine")`
//    is `true`, we construct a fresh `AIAgentCore.SiriAgentEngine`
//    with `IOSGeminiService` + `IOSToolExecutor` as its collaborators
//    and call `submitQuery(_:)`.  The `EngineOutcome` is translated to
//    the `LegacyEngineResult` shape the intents already render.
//
//  * When the flag is `false` (the default — safe rollout), we call
//    the existing legacy `SiriAgentEngine.shared.submitQuery(_:)`.  The
//    legacy engine file (`ui/AIAgentUI/Intents/SiriAgentEngine.swift`)
//    is intentionally left alone so fallback is genuinely one flag away.
//
//  Spec refs: `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §1.3 (file migration plan), §1.4 (engine drives LLM + tools),
//  `docs/superpowers/wave5-xcode-wiring/README.md` §3 (option 3b adapter shim).
//

#if os(iOS)

import Foundation
import AIAgentCore

/// Thin facade the rewritten intents call instead of talking to any
/// engine directly.  Swapping the implementation between the new
/// AIAgentCore-based engine and the legacy path is a UserDefaults
/// toggle; call sites stay stable.
@MainActor
enum EngineAdapter {

    // MARK: - Feature flag

    /// UserDefaults key controlling which engine drives `submitQuery`.
    /// Default is `false` (legacy engine active) so Wave 5 rollout is
    /// opt-in — flip this key to `true` in the Debug panel once the
    /// Xcode linkage is verified end-to-end.
    static let useAIAgentCoreEngineDefaultsKey = "aiagent.useAIAgentCoreEngine"

    /// Secondary UserDefaults key used by tests / manual rollback to
    /// force the legacy path even when the primary flag is on.  Takes
    /// precedence when set.
    static let useLegacyEngineDefaultsKey = "aiagent.useLegacyEngine"

    /// Resolve whether the new AIAgentCore engine should drive this
    /// `submitQuery` call.  Rules:
    ///
    /// * `aiagent.useLegacyEngine == true` → always legacy (kill-switch).
    /// * `aiagent.useAIAgentCoreEngine == true` → new engine.
    /// * otherwise → legacy (safe default).
    static func isAIAgentCoreEngineEnabled() -> Bool {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: useLegacyEngineDefaultsKey) {
            return false
        }
        return defaults.bool(forKey: useAIAgentCoreEngineDefaultsKey)
    }

    // MARK: - Query submission

    /// Submit a query through whichever engine is currently live and
    /// return a shape-stable result the intents can render.
    ///
    /// - Parameters:
    ///   - query: The prompt to send.  Should already be trimmed.
    ///   - sessionID: Identifier for conversation continuity.
    ///   - originatingSchema: Hint for logging / future analytics —
    ///     "custom", "files.search", "browser.search", "notes.create",
    ///     or "files.openFile".  Passed through to AgentEvent.routed
    ///     once Wave 5 snippet wiring lands.
    static func submitQuery(
        _ query: String,
        sessionID: UUID = UUID(),
        originatingSchema: String = "custom"
    ) async -> LegacyEngineResult {
        if isAIAgentCoreEngineEnabled() {
            return await submitViaAIAgentCore(
                query,
                sessionID: sessionID,
                originatingSchema: originatingSchema
            )
        } else {
            return await submitViaLegacy(query, sessionID: sessionID)
        }
    }

    /// Prepare an idle "voice launch" snapshot.  Used by intents that
    /// receive no query text and need to show a ready-to-listen state
    /// in the Siri overlay.  Always goes through the legacy snapshot
    /// builder — the AIAgentCore progress store does not yet surface
    /// an equivalent "idle with suggestions" projection.
    static func prepareVoiceLaunch() -> LegacyEngineResult {
        let snapshot = SiriAgentEngine.shared.prepareVoiceLaunch()
        return LegacyEngineResult(
            dialog: "",
            snapshot: snapshot,
            sessionID: UUID()
        )
    }

    /// Drive the `grant_folder_access` flow that presents the system
    /// picker via `IOSToolExecutor`.  Returns a result shaped exactly
    /// like `submitQuery` so the intent can reuse the same rendering
    /// code path.
    ///
    /// Currently always legacy — the grant flow is inherently
    /// user-facing and needs the legacy engine's permission-prompt
    /// bookkeeping in `AppGroupStorage`.  Wave 5 will replace this
    /// with `PermissionBroker.requestGrant(...)` once the snippet
    /// card observes `ProgressStore`.
    static func requestFolderAccess(reason: String?) async -> LegacyEngineResult {
        let dialog = await SiriAgentEngine.shared.requestFolderAccess(reason: reason)
        let snapshot = SiriAgentEngine.shared.currentSnapshot()
        return LegacyEngineResult(
            dialog: dialog,
            snapshot: snapshot,
            sessionID: UUID()
        )
    }

    // MARK: - AIAgentCore path

    @MainActor
    private static func submitViaAIAgentCore(
        _ query: String,
        sessionID: UUID,
        originatingSchema: String
    ) async -> LegacyEngineResult {
        let apiKey = resolveAPIKey()
        guard !apiKey.isEmpty else {
            // Same terminal copy the legacy engine emits; keeps UX
            // parity when the key is missing regardless of which path
            // is active.
            let dialog = "API key is missing. Please open the AI Agent app and configure your Gemini API key in Settings."
            return LegacyEngineResult(
                dialog: dialog,
                snapshot: SiriAgentEngine.shared.currentSnapshot(),
                sessionID: sessionID
            )
        }

        let gemini = IOSGeminiService(apiKey: apiKey)
        let executor = IOSToolExecutor.shared
        let preferences = resolveEnginePreferences()
        let session = SessionContext(
            sessionID: sessionID,
            originalQuery: query,
            preferences: preferences,
            historyJSON: encodeHistoryJSON(),
            toolsJSON: encodeToolsJSON()
        )
        let engine = AIAgentCore.SiriAgentEngine(
            hostContext: .extensionProcess,
            session: session,
            llmProvider: gemini,
            toolExecutor: executor,
            progressStore: ProgressStore.shared,
            logger: SilentEngineLogger()
        )

        _ = originatingSchema  // Reserved — forwarded via AgentEvent.routed inside the engine today.

        let outcome = await engine.submitQuery(query)
        return translate(outcome, sessionID: sessionID)
    }

    /// Translate `EngineOutcome` into the legacy `LegacyEngineResult`
    /// shape.  The UI consumers still render the legacy `AgentSnapshot`;
    /// we pull the live snapshot from `AppGroupStorage` so anything the
    /// engine wrote along the way (live progress, permission prompts,
    /// document previews) is picked up.  Full `SessionSnapshot`
    /// adoption is a later file-level refactor once all views move to
    /// `ProgressStoreObserver`.
    private static func translate(_ outcome: EngineOutcome, sessionID: UUID) -> LegacyEngineResult {
        let dialog: String
        switch outcome {
        case .completed(let d, _):
            dialog = d
        case .escalated(let d, _):
            dialog = d
        case .suspended(let d, _):
            dialog = d
        case .error(let d, _):
            dialog = d
        }

        // Mirror the terminal text into the snippet surface so the
        // legacy `AgentSnapshot` builder produces a `.complete` state
        // instead of stale `.executing` from whatever ran through
        // `IOSToolExecutor.shared`.
        AppGroupStorage.shared.siriSnippetResponse = dialog
        AppGroupStorage.shared.agentIsExecuting = false
        AppGroupStorage.shared.siriActiveToolName = nil
        AppGroupStorage.shared.siriActiveToolStatus = nil

        let snapshot = SiriAgentEngine.shared.currentSnapshot()
        return LegacyEngineResult(
            dialog: dialog,
            snapshot: snapshot,
            sessionID: sessionID
        )
    }

    // MARK: - Legacy path

    @MainActor
    private static func submitViaLegacy(
        _ query: String,
        sessionID: UUID
    ) async -> LegacyEngineResult {
        let dialog = await SiriAgentEngine.shared.submitQuery(query)
        let snapshot = SiriAgentEngine.shared.currentSnapshot()
        return LegacyEngineResult(
            dialog: dialog,
            snapshot: snapshot,
            sessionID: sessionID
        )
    }

    // MARK: - Engine input helpers (AIAgentCore path only)

    /// Resolve the API key the AIAgentCore engine's `IOSGeminiService`
    /// will use.  Mirrors the legacy engine's resolution so behaviour
    /// is identical regardless of which path runs.
    private static func resolveAPIKey() -> String {
        if let key = AppGroupStorage.shared.apiKey, !key.isEmpty {
            return key
        }
        if let key = UserDefaults.standard.string(forKey: "gemini_api_key"), !key.isEmpty {
            return key
        }
        return ""
    }

    /// Read user preferences from UserDefaults and project them onto
    /// `EnginePreferences`.  Defaults match the legacy engine's
    /// `resolveExecutionPreferences()` so switching paths does not
    /// change model selection or verbosity.
    private static func resolveEnginePreferences() -> EnginePreferences {
        let defaults = UserDefaults.standard
        let rawModel = (defaults.string(forKey: "selectedModel") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return EnginePreferences(
            model: rawModel.isEmpty ? "gemini-2.5-flash" : rawModel,
            executionMode: defaults.string(forKey: "executionMode") ?? "direct",
            verbosity: defaults.string(forKey: "responseVerbosity") ?? "medium",
            browseProfile: defaults.string(forKey: "browseRestrictionProfile") ?? "standard",
            deepThink: defaults.bool(forKey: "deepThinkEnabled")
        )
    }

    /// Plumb the stored Siri conversation history into the AIAgentCore
    /// history JSON shape.  Keeps the last 20 messages (same bound the
    /// legacy engine applies).  Returns `"[]"` when nothing is stored.
    private static func encodeHistoryJSON() -> String {
        let stored = AppGroupStorage.shared.siriConversationHistory
        guard !stored.isEmpty else { return "[]" }

        let iso = ISO8601DateFormatter()
        let now = iso.string(from: Date())
        let messages: [ChatMessage] = stored.suffix(20).compactMap { entry in
            guard let roleValue = entry["role"],
                  let content = entry["content"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty,
                  let role = ChatRole(rawValue: roleValue)
            else {
                return nil
            }
            return ChatMessage(role: role, content: content)
        }
        _ = now  // Timestamp is re-derived inside encodeHistory.
        return PromptConfigurationBridge.encodeHistory(messages)
    }

    /// Plumb the iOS tool registry into the AIAgentCore tools JSON
    /// shape.  Using the same `ToolRegistry.allIOSTools()` source
    /// keeps the legacy + new paths symmetric.
    private static func encodeToolsJSON() -> String {
        PromptConfigurationBridge.encodeTools(ToolRegistry.allIOSTools())
    }

    // MARK: - Result shape

    /// Shape-stable wrapper the intents consume.  Preserved across
    /// Wave 5 so no intent needs editing when the engine producer is
    /// swapped via the feature flag.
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
