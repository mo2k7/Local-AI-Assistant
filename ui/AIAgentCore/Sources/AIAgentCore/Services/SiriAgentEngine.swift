//
//  SiriAgentEngine.swift
//  AIAgentCore — Services module (Wave 3 Agent H)
//
//  The process-agnostic engine that drives an AI Agent session from
//  a Siri invocation.  Runs identically in the `AIAgentIntents.appex`
//  extension (T=0..10s inline) and in the `AIAgentUI` main app
//  (post-handoff, with Live Activity + beginBackgroundTask budget).
//
//  Integration points
//  ------------------
//  * LLM: `LLMProvider` protocol (real adapter wired in Wave 5).
//  * Tools: `ToolExecutorBrokerAdapter` wrapping `ToolExecutorProtocol`.
//  * Progress: `ProgressStore.apply(_:sessionID:)` — single mutation API.
//  * Escalation: `HandoffCoordinator.escalate(sessionID:snapshot:)` at T=8s.
//  * Errors: `ErrorComposer.dialog(for:partial:)` + `DispositionRouter.route(_:)`.
//  * Cancellation: `CancelSignalStore.pollCancelSignal(for:)` polled at 200ms.
//
//  Spec refs: §1.4, §3.3, §3.7, §4.2-§4.5, §5.4, §6.4, §10.
//

import Foundation

// MARK: - Entry-point result

/// Terminal outcome of one engine run.
public enum EngineOutcome: Sendable, Equatable {
    /// Completed cleanly in-place; `dialog` goes to Siri, `finalText`
    /// is the raw LLM response (may differ if LLM returned empty and
    /// we synthesised a "no text" fallback).
    case completed(dialog: String, finalText: String)
    /// Escalated at T=8s; task continues in main app.  `markerID` is
    /// the `ContinuationMarker` id that handoff reception uses.
    case escalated(dialog: String, markerID: UUID)
    /// Hard-cut at T=10s without escalation success; session suspended
    /// with `reason`.  User can resume conversationally.
    case suspended(dialog: String, reason: SuspendReason)
    /// Catastrophic error path — session aborted or archived.
    case error(dialog: String, category: String)
}

// MARK: - Session context

public struct EnginePreferences: Sendable, Equatable {
    public let model: String
    public let executionMode: String
    public let verbosity: String
    public let browseProfile: String
    public let deepThink: Bool

    public init(
        model: String = "gemini-2.5-flash",
        executionMode: String = "direct",
        verbosity: String = "medium",
        browseProfile: String = "standard",
        deepThink: Bool = false
    ) {
        self.model = model
        self.executionMode = executionMode
        self.verbosity = verbosity
        self.browseProfile = browseProfile
        self.deepThink = deepThink
    }
}

public struct SessionContext: Sendable {
    public let sessionID: UUID
    public let originalQuery: String
    public let preferences: EnginePreferences
    public let historyJSON: String
    public let toolsJSON: String
    /// Stable identifier of the Siri App Intent that initiated this
    /// session (e.g. `"AskAgentIntent"`, `"QuickFileSearchIntent"`).
    /// Nil when the engine is driven from a code path that isn't an
    /// App Intent (in-app chat, test harnesses, etc.) — in that case
    /// the engine skips the donation hook at `.complete`.
    ///
    /// Added in Wave 5 for the Phase 2 P2.3 IntentDonation feedback
    /// loop so the engine can forward `(intentName, originalQuery,
    /// sessionID)` to ``IntentDonor/donateIfReady(intent:originalQuery:sessionID:)``.
    public let intentName: String?

    public init(
        sessionID: UUID = UUID(),
        originalQuery: String,
        preferences: EnginePreferences = EnginePreferences(),
        historyJSON: String = "[]",
        toolsJSON: String = "[]",
        intentName: String? = nil
    ) {
        self.sessionID = sessionID
        self.originalQuery = originalQuery
        self.preferences = preferences
        self.historyJSON = historyJSON
        self.toolsJSON = toolsJSON
        self.intentName = intentName
    }
}

// MARK: - Logging

public enum LogLevel: String, Sendable {
    case debug, info, warning, error
}

public protocol EngineLogger: Sendable {
    func log(_ level: LogLevel, _ message: String, host: HostContext)
}

public struct SilentEngineLogger: EngineLogger {
    public init() {}
    public func log(_ level: LogLevel, _ message: String, host: HostContext) {}
}

// MARK: - Budget clock abstraction

@available(iOS 13.0, macOS 10.15, *)
public protocol BudgetClock: Sendable {
    /// Current moment.  Tests use a fake clock; prod uses `Date()`.
    func now() -> Date
    /// Sleep for `seconds`; MUST be cancellable via `Task.cancel()`.
    func sleep(seconds: TimeInterval) async throws
}

@available(iOS 13.0, macOS 10.15, *)
public struct SystemBudgetClock: BudgetClock {
    public init() {}
    public func now() -> Date { Date() }
    public func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

// MARK: - The engine

@available(iOS 17.0, macOS 14.0, *)
public final class SiriAgentEngine: @unchecked Sendable {

    // MARK: Dependencies

    public let hostContext: HostContext
    public let session: SessionContext
    private let llmProvider: LLMProvider
    private let toolExecutor: ToolExecutorBrokerAdapter
    private let progressStore: ProgressStore?
    private let clock: any BudgetClock
    private let logger: EngineLogger
    /// Optional donor that observes successful engine runs and feeds
    /// phrasing signatures to ``IntentDonor/donateIfReady(...)``.  When
    /// nil (test harnesses, headless CLI), the engine silently skips
    /// the donation hook.  See Wave 5 spec §A.2 P2.3.
    private let intentDonor: IntentDonor?

    // MARK: Init

    public init(
        hostContext: HostContext,
        session: SessionContext,
        llmProvider: LLMProvider,
        toolExecutor: ToolExecutorProtocol,
        broker: PermissionBroker = .shared,
        progressStore: ProgressStore? = nil,
        clock: any BudgetClock = SystemBudgetClock(),
        logger: EngineLogger = SilentEngineLogger(),
        intentDonor: IntentDonor? = .shared
    ) {
        self.hostContext = hostContext
        self.session = session
        self.llmProvider = llmProvider
        self.toolExecutor = ToolExecutorBrokerAdapter(
            underlying: toolExecutor,
            broker: broker
        )
        self.progressStore = progressStore
        self.clock = clock
        self.logger = logger
        self.intentDonor = intentDonor
    }

    // MARK: - Public entry point

    /// Execute one LLM turn and return a terminal outcome.  Runs the
    /// full budget ladder: liveness probe at T=3s, escalation at T=8s,
    /// hard-cut at T=10s.  Consumes the LLM stream, dispatches tool
    /// calls through the broker-routed executor, and emits every
    /// intermediate event to `ProgressStore`.
    public func submitQuery(_ query: String) async -> EngineOutcome {
        let start = clock.now()
        let sessionID = session.sessionID

        // Open with the schema-routing event (spec §3.3).
        await emit(.routed(schema: .custom, originalText: query))

        // Pre-flight complexity hint (§4.9).
        let verdict = ComplexityEstimator.estimate(
            query: query,
            historyLength: historyTurnCount()
        )
        let systemInstruction = buildSystemInstruction(
            preferences: session.preferences,
            nudge: ComplexityEstimator.systemPromptNudge(for: verdict)
        )

        let config = PromptConfigurationContract(
            text: query,
            model: session.preferences.model,
            executionMode: session.preferences.executionMode,
            historyJSON: session.historyJSON,
            systemInstruction: systemInstruction,
            toolsJSON: session.toolsJSON,
            verbosity: session.preferences.verbosity,
            browseProfile: session.preferences.browseProfile,
            deepThink: session.preferences.deepThink,
            sessionID: sessionID
        )

        // Run the stream consumer + a budget-watchdog timer concurrently.
        // First to produce an outcome wins; the other is cancelled.
        let outcome = await withTaskCancellationHandler {
            await race(
                primary: { [self] in await consumeLLMStream(config: config, start: start) },
                watchdog: { [self] in await budgetWatchdog(start: start) }
            )
        } onCancel: {
            Task { [self] in await self.llmProvider.cancelCurrentRequest() }
        }

        return outcome
    }

    /// Cancel the current execution.  Writes a cancel signal so the
    /// polling loop trips, then cancels the LLM request directly.
    public func cancel(reason: CancelReason) async {
        await CancelSignalStore.shared.writeCancelSignal(
            sessionID: session.sessionID,
            source: reason == .userCancelledViaActivity ? .liveActivityButton : .inAppButton
        )
        await llmProvider.cancelCurrentRequest()
    }

    // MARK: - Stream consumption

    private func consumeLLMStream(
        config: PromptConfigurationContract,
        start: Date
    ) async -> EngineOutcome {
        var responseText = ""
        let stream = llmProvider.sendPrompt(config)

        do {
            for try await event in stream {
                try Task.checkCancellation()

                // Check cross-process cancel signal every iteration.
                if let signal = await CancelSignalStore.shared.pollCancelSignal(for: session.sessionID) {
                    await CancelSignalStore.shared.clearCancelSignal(for: session.sessionID)
                    await emit(.cancelled(reason: cancelReason(from: signal.source)))
                    await llmProvider.cancelCurrentRequest()
                    return .error(
                        dialog: ErrorComposer.dialog(for: .userCancelled(via: cancelChannel(from: signal.source))),
                        category: "userAction"
                    )
                }

                switch event {
                case .text(let delta):
                    responseText += delta
                    await emit(.textDelta(delta))

                case .toolCall(let name, let argsJSON, let status):
                    await emit(.toolStart(name: name, humanStatus: status.isEmpty ? "Starting" : status))
                    do {
                        let args = decodeArgs(argsJSON)
                        let result = try await toolExecutor.execute(
                            tool: name,
                            args: args,
                            sessionID: session.sessionID
                        )
                        await emit(.toolEnd(name: name, summary: abbreviated(result)))
                    } catch let agentError as AgentError {
                        return await handle(agentError, partial: partialState(responseText: responseText))
                    } catch {
                        let ae = AgentError.toolInternalError(tool: name, underlying: "\(error)")
                        return await handle(ae, partial: partialState(responseText: responseText))
                    }

                case .toolResult(let name, let resultJSON):
                    // Mirror of toolEnd for providers that stream both.
                    await emit(.toolEnd(name: name, summary: abbreviated(resultJSON)))

                case .statusUpdate(let tool, let detail):
                    if let tool, let detail, !detail.isEmpty {
                        await emit(.toolProgress(name: tool, detail: detail))
                    }

                case .complete(let finalContent):
                    let final = finalContent ?? responseText
                    let terminal = final.isEmpty
                        ? "The agent finished, but no text was returned."
                        : final
                    await emit(.complete(finalText: terminal))
                    // Phase 2 P2.3 donation hook — opt-in: nil intentName
                    // or nil donor both cleanly short-circuit.
                    await donateOnSuccess(
                        intentName: session.intentName,
                        originalQuery: session.originalQuery
                    )
                    return .completed(dialog: terminal, finalText: terminal)

                case .error(let message):
                    let ae = AgentError.toolInternalError(tool: "llm", underlying: message)
                    return await handle(ae, partial: partialState(responseText: responseText))

                case .cancelled:
                    await emit(.cancelled(reason: .userCancelledViaSiri))
                    return .error(
                        dialog: ErrorComposer.dialog(for: .userCancelled(via: .siriStopCommand)),
                        category: "userAction"
                    )
                }
            }

            // Stream ended without .complete — treat as finished with whatever we have.
            let terminal = responseText.isEmpty
                ? "The agent finished, but no text was returned."
                : responseText
            await emit(.complete(finalText: terminal))
            await donateOnSuccess(
                intentName: session.intentName,
                originalQuery: session.originalQuery
            )
            return .completed(dialog: terminal, finalText: terminal)

        } catch is CancellationError {
            await emit(.cancelled(reason: .timeout))
            return .suspended(
                dialog: FallbackDialog.compose(style: responseText.isEmpty
                    ? .timeoutWithNothing
                    : .timeoutWithPartialResponse(responseText)),
                reason: .timeout
            )
        } catch {
            let ae = AgentError.toolInternalError(tool: "stream", underlying: "\(error)")
            return await handle(ae, partial: partialState(responseText: responseText))
        }
    }

    // MARK: - Budget watchdog

    private func budgetWatchdog(start: Date) async -> EngineOutcome {
        // T=3s — liveness probe
        try? await clock.sleep(seconds: BudgetLadder.livenessProbeAt)
        await emit(.thinking)

        // T=8s — escalation (attempt Live Activity + handoff if still running)
        try? await clock.sleep(seconds: BudgetLadder.escalationAt - BudgetLadder.livenessProbeAt)
        let snapshot = HandoffSnapshot(
            originalQuery: session.originalQuery,
            history: [],
            toolResultsSoFar: [],
            partialResponseText: "",
            grantsActiveIDs: []
        )
        let result = await HandoffCoordinator.shared.escalate(
            sessionID: session.sessionID,
            snapshot: snapshot
        )
        if result.isSuccessful {
            let dialog = result.liveActivityStarted
                ? FallbackDialog.compose(style: .timeoutWithEscalationSucceeded)
                : FallbackDialog.compose(style: .timeoutWithEscalationFailed)
            return .escalated(dialog: dialog, markerID: result.markerID)
        }

        // T=10s — hard cut
        try? await clock.sleep(seconds: BudgetLadder.hardCutAt - BudgetLadder.escalationAt)
        return .suspended(
            dialog: FallbackDialog.compose(style: .timeoutWithNothing),
            reason: .handoffFailed
        )
    }

    // MARK: - Error handling

    private func handle(_ error: AgentError, partial: PartialState?) async -> EngineOutcome {
        let dialog = ErrorComposer.dialog(for: error, partial: partial)
        let disposition = DispositionRouter.route(error)
        await emit(.error(error))

        switch disposition {
        case .suspend(let reason):
            return .suspended(dialog: dialog, reason: reason)
        case .archive(let reason):
            return .error(dialog: dialog, category: "archived:\(reason.rawValue)")
        case .abort(let reason):
            return .error(dialog: dialog, category: "aborted:\(reason.rawValue)")
        case .continueExecuting:
            // Permission denied — LLM should adapt.  Return completed
            // with the denial dialog as the user-visible text.
            return .completed(dialog: dialog, finalText: dialog)
        case .remainExecuting:
            // siriCeilingReached — should be handled by escalation path.
            return .escalated(dialog: dialog, markerID: session.sessionID)
        }
    }

    // MARK: - Intent donation hook (Phase 2 P2.3)

    /// Forward a successful engine run to the ``IntentDonor`` so
    /// Siri can learn the user's personal phrasing of this intent.
    ///
    /// Called from the success paths of ``consumeLLMStream`` — both
    /// the explicit `.complete(...)` case and the fallthrough when
    /// the LLM stream ends without an explicit completion event.
    ///
    /// Cleanly no-ops when either side of the pair is missing:
    ///   - `intentName == nil`: session wasn't initiated from an
    ///     App Intent (in-app chat, unit test) — nothing to donate.
    ///   - `intentDonor == nil`: engine constructed without a donor
    ///     dependency (headless smoke tests).
    ///
    /// Errors thrown by the donor are swallowed inside the actor;
    /// a donation failure must never surface to the user.
    func donateOnSuccess(intentName: String?, originalQuery: String) async {
        guard let donor = intentDonor, let intentName else { return }
        await donor.donateIfReady(
            intent: intentName,
            originalQuery: originalQuery,
            sessionID: session.sessionID
        )
    }

    // MARK: - Progress-store glue

    private func emit(_ event: AgentEvent) async {
        guard let store = progressStore else { return }
        await MainActor.run {
            store.apply(event, sessionID: session.sessionID)
        }
    }

    // MARK: - Helpers

    private func historyTurnCount() -> Int {
        // Historically-accurate count would parse historyJSON; for now
        // we approximate by JSON-array element count via a shallow scan.
        return session.historyJSON.filter { $0 == "{" }.count
    }

    private func buildSystemInstruction(preferences: EnginePreferences, nudge: String?) -> String {
        var parts: [String] = [
            "You are AI Agent running on iPhone through Siri.",
            "Verbosity: \(preferences.verbosity). Execution mode: \(preferences.executionMode).",
            "Browse profile: \(preferences.browseProfile). Deep think: \(preferences.deepThink)."
        ]
        if let nudge { parts.append(nudge) }
        return parts.joined(separator: "\n\n")
    }

    private func decodeArgs(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return [:]
        }
        return obj
    }

    private func abbreviated(_ text: String, limit: Int = 200) -> String {
        if text.count <= limit { return text }
        return String(text.prefix(limit)) + "…"
    }

    private func partialState(responseText: String) -> PartialState {
        PartialState(
            responseText: responseText,
            activeToolName: nil,
            activeToolSummary: nil,
            toolResultsCollected: 0,
            lastCompletedAction: nil
        )
    }

    private func cancelReason(from source: CancelSignalStore.Source) -> CancelReason {
        switch source {
        case .liveActivityButton: return .userCancelledViaActivity
        case .inAppButton:        return .userCancelledViaSiri
        case .siriStopCommand:    return .userCancelledViaSiri
        case .watchButton:        return .userCancelledViaActivity
        }
    }

    private func cancelChannel(from source: CancelSignalStore.Source) -> CancelChannel {
        switch source {
        case .liveActivityButton: return .liveActivityButton
        case .inAppButton:        return .inAppCancel
        case .siriStopCommand:    return .siriStopCommand
        case .watchButton:        return .liveActivityButton
        }
    }
}

// MARK: - Concurrent race helper

@available(iOS 17.0, macOS 14.0, *)
private func race<T: Sendable>(
    primary: @Sendable @escaping () async -> T,
    watchdog: @Sendable @escaping () async -> T
) async -> T {
    await withTaskGroup(of: T.self) { group in
        group.addTask(operation: primary)
        group.addTask(operation: watchdog)
        let first = await group.next()!
        group.cancelAll()
        return first
    }
}
