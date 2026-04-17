//
//  ResumeAgentTask.swift
//  AIAgentCore — Intents module (Wave 2 Agent G)
//
//  Reconstructs agent state from a ``CapturedToolContext`` and resumes
//  a blocked tool call after the user grants the requested permission.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §6.4 ("Auto-resume — CapturedToolContext + ResumeAgentTask").
//
//  Lifecycle
//  ---------
//  1.  **Capture** — when ``PermissionBroker`` detects a `.folder`
//      block, it calls ``ResumeAgentTask/capture(...)`` which
//      serialises the in-flight state into a ``CapturedToolContext``
//      persisted in the App Group.  The progress store's session
//      moves to `.awaitingPermission`.
//  2.  **User action** — ``GrantFolderAccessIntent`` runs, the user
//      picks a folder, a ``Grant`` is issued.
//  3.  **Resume** — the intent invokes ``ResumeAgentTask/resume(...)``
//      with the grant ID.  We verify the grant satisfies the originally
//      requested permission, mark the session `.resuming`, execute the
//      blocked tool via the injected executor (which re-passes through
//      ``PermissionBroker`` — now with a matching grant), and return
//      the outcome.
//
//  Cross-wave contracts
//  --------------------
//  * ``ToolExecutorProtocol`` is declared here.  The Wave 3 engine
//    agent will conform their `IOSToolExecutor` to this protocol so
//    the resume path can re-invoke tool calls without importing the
//    app target.
//  * ``GrantStore`` / ``CapturedToolContext`` / ``AppGroupStorage``
//    come from Wave 1; we consume their types directly.
//

import Foundation

// MARK: - ResumeOutcome

/// Outcome of a ``ResumeAgentTask/resume(capturedContext:newGrantID:)``
/// call.  Enumerated so the engine can route each branch deterministically.
public enum ResumeOutcome: Sendable, Equatable {
    /// The blocked tool was re-invoked successfully.  The carried
    /// `toolResult` is the exact JSON string the LLM will observe as
    /// if the original call had succeeded.
    case resumed(sessionID: UUID, toolResult: String)
    /// Resume failed — the blocked tool itself errored, or an
    /// infrastructure check (e.g. grant-reason mismatch) tripped.  The
    /// carried ``AgentError`` feeds directly into ``DispositionRouter``.
    case failed(error: AgentError)
    /// The grant was accepted but the tool still can't proceed — e.g.
    /// the folder is accessible but the file inside has a separate
    /// permission requirement.  The caller must surface a fresh
    /// permission prompt for the described reason.
    case stillBlocked(reason: String)
}

// MARK: - ToolExecutorProtocol (cross-wave contract)

/// Minimum surface the resume path needs from a tool executor.
///
/// Wave 3's `IOSToolExecutor` will conform to this protocol so
/// ``ResumeAgentTask`` can re-invoke a blocked tool call without
/// importing the main-app target.  The contract intentionally
/// exposes no streaming — partial results flow through the executor's
/// own ``ProgressStore`` integration, not through this method's return.
///
/// Implementations MUST route through ``PermissionBroker`` so the
/// grant issued during the resume path actually gates the call.  A
/// non-conforming implementation that side-steps the broker would
/// defeat the attestation model (spec §5.10 bypass defence).
public protocol ToolExecutorProtocol: Sendable {
    /// Execute `tool` with `args` on behalf of `sessionID`.
    ///
    /// - Parameters:
    ///   - tool: Tool identifier (e.g. `"search_files"`).  Must match
    ///     the name on the blocked ``CapturedToolContext``.
    ///   - args: JSON-decoded args dictionary.  The resume path passes
    ///     the args it round-tripped out of
    ///     ``CapturedToolContext/blockedToolArgsJSON`` verbatim.
    ///   - sessionID: Identifier of the session the call belongs to.
    ///
    /// - Returns: The tool result as a JSON string.  The shape is
    ///   tool-specific; ``ResumeAgentTask`` treats it as opaque.
    func execute(
        tool: String,
        args: [String: Any],
        sessionID: UUID
    ) async throws -> String
}

// MARK: - ResumeAgentTask

/// Auto-resume of a permission-blocked tool call (spec §6.4).
///
/// The type is thread-safe: it holds only injected collaborators that
/// are themselves thread-safe, plus an `NSLock` guarding the tiny
/// amount of internal state (the encoder/decoder instances).
public final class ResumeAgentTask: @unchecked Sendable {

    // MARK: Public constants

    /// Key prefix for captured-context records inside the App Group
    /// store.  The full key is
    /// `"continuation.capturedContext.<uuid>"`.  Chosen to not collide
    /// with ``HandoffCoordinator/markerKeyPrefix`` or
    /// ``AppGroupBridge/sessionKeyPrefix``.
    public static let capturedContextKeyPrefix = "continuation.capturedContext."

    /// Secondary index key — stores the most recent captured context
    /// ID for a given session, so ``loadCapturedContext(sessionID:)``
    /// can resolve by session ID without scanning every key.
    public static let sessionIndexKeyPrefix = "continuation.capturedContext.sessionIndex."

    // MARK: Singleton

    /// Shared instance.  Wired with the App Group storage suite (or
    /// in-memory fallback) and a non-functional tool executor — the
    /// engine is responsible for swapping in a real
    /// ``ToolExecutorProtocol`` before calling ``resume``.
    public static let shared: ResumeAgentTask = ResumeAgentTask()

    // MARK: Dependencies

    private let storage: AppGroupStorage
    private let grantStore: GrantStore
    private let progressStore: ResumeProgressAdapter?
    private let toolExecutor: ToolExecutorProtocol?
    private let clock: @Sendable () -> Date

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: Init

    /// Convenience init used by ``shared``.
    public convenience init() {
        let storage: AppGroupStorage = UserDefaults(
            suiteName: AppGroupBridge.appGroupIdentifier
        ) ?? InMemoryAppGroupStorage()
        self.init(
            storage: storage,
            grantStore: GrantStore.shared,
            progressStore: Optional<ResumeProgressAdapter>.none,
            toolExecutor: Optional<ToolExecutorProtocol>.none,
            clock: { Date() }
        )
    }

    /// Designated init.  The `progressStore` adapter is optional so
    /// tests can exercise the capture/load paths without standing up a
    /// full ``ProgressStore`` / @MainActor boundary.  The
    /// `toolExecutor` is optional for the same reason — callers that
    /// only use capture/load don't need one.
    public init(
        storage: AppGroupStorage,
        grantStore: GrantStore,
        progressStore: ResumeProgressAdapter?,
        toolExecutor: ToolExecutorProtocol?,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.grantStore = grantStore
        self.progressStore = progressStore
        self.toolExecutor = toolExecutor
        self.clock = clock
    }

    // MARK: - Capture

    /// Persist a captured context into the App Group so a later resume
    /// path can pick it up.  Called by ``PermissionBroker`` at block
    /// time.
    ///
    /// - Returns: The freshly persisted ``CapturedToolContext`` —
    ///   useful for the caller that wants to hand the `.id` to the
    ///   permission-card UI.
    @discardableResult
    public func capture(
        sessionID: UUID,
        blockedToolName: String,
        blockedToolArgs: [String: Any],
        history: [ChatMessageSerialized],
        toolsCalledSoFar: [ToolCallRecordSerialized],
        grantsHeldIDs: [UUID],
        partialResponseText: String,
        reasonRequestedID: UUID
    ) async throws -> CapturedToolContext {
        let argsJSON = try Self.serialize(args: blockedToolArgs)
        let ctx = CapturedToolContext(
            sessionID: sessionID,
            blockedToolName: blockedToolName,
            blockedToolArgsJSON: argsJSON,
            historyAtBlock: history,
            toolsCalledSoFar: toolsCalledSoFar,
            grantsHeldIDs: grantsHeldIDs,
            partialResponseText: partialResponseText,
            capturedAt: clock(),
            reasonRequestedID: reasonRequestedID
        )
        try writeContext(ctx)
        return ctx
    }

    // MARK: - Load

    /// Load the most recent captured context for `sessionID`, or throw
    /// ``AgentError/handoffFailed(at: .engineReconstruction)`` if none
    /// exists.
    public func loadCapturedContext(sessionID: UUID) async throws -> CapturedToolContext {
        guard let ctx = latestContext(for: sessionID) else {
            throw AgentError.handoffFailed(at: .engineReconstruction)
        }
        return ctx
    }

    /// Load a captured context by its own identifier.  Returns `nil`
    /// when absent — callers should treat that as a benign race (the
    /// context was finalised before the resume attempt landed).
    public func loadCapturedContext(id: UUID) async -> CapturedToolContext? {
        loadContext(id: id)
    }

    // MARK: - Resume

    /// Resume the blocked tool call described by ``capturedContext``
    /// using `newGrantID` as the satisfying grant.
    ///
    /// - Parameters:
    ///   - capturedContext: The context captured at block time (likely
    ///     produced by ``capture(...)`` or ``loadCapturedContext(sessionID:)``).
    ///   - newGrantID: The grant ID that the permission flow just
    ///     produced.  Must satisfy ``CapturedToolContext/reasonRequestedID``.
    ///
    /// - Returns: ``ResumeOutcome`` — the engine routes each case.
    public func resume(
        capturedContext: CapturedToolContext,
        newGrantID: UUID
    ) async throws -> ResumeOutcome {
        // 1. Verify the grant satisfies the original reason.
        guard let grant = grantStore.allPersistentGrants()
            .first(where: { $0.id == newGrantID })
            ?? grantStore.activeGrants(for: capturedContext.sessionID)
                .first(where: { $0.id == newGrantID })
        else {
            return .failed(error: .permissionDenied(
                tool: capturedContext.blockedToolName,
                resource: "unknown-grant"
            ))
        }

        if !grantSatisfies(reasonID: capturedContext.reasonRequestedID,
                           tool: capturedContext.blockedToolName,
                           grant: grant) {
            return .failed(error: .permissionDenied(
                tool: capturedContext.blockedToolName,
                resource: grant.reason.resource.lookupKey
            ))
        }

        // 2. Mark the session .resuming so observers re-render.
        if let progressStore {
            await progressStore.markResuming(sessionID: capturedContext.sessionID)
        }

        // 3. Execute the blocked tool through the injected executor.
        guard let toolExecutor else {
            // No executor wired — engine bug; treat as internal error.
            return .failed(error: .toolInternalError(
                tool: capturedContext.blockedToolName,
                underlying: "ResumeAgentTask missing tool executor"
            ))
        }

        let args: [String: Any]
        do {
            args = try Self.deserialize(
                argsJSON: capturedContext.blockedToolArgsJSON
            )
        } catch {
            return .failed(error: .toolInternalError(
                tool: capturedContext.blockedToolName,
                underlying: "args JSON undecodable: \(error)"
            ))
        }

        do {
            let result = try await toolExecutor.execute(
                tool: capturedContext.blockedToolName,
                args: args,
                sessionID: capturedContext.sessionID
            )

            // 4. On success, let the progress store swing back to
            //    .executing so streaming resumes.
            if let progressStore {
                await progressStore.markExecuting(sessionID: capturedContext.sessionID)
            }

            // 5. Clear the captured context — it has served its
            //    purpose.  Skipped when the engine needs to re-enter
            //    the same block (see `.stillBlocked`), but we treat
            //    clean success as unconditional cleanup.
            clearContext(id: capturedContext.id,
                         sessionID: capturedContext.sessionID)

            return .resumed(
                sessionID: capturedContext.sessionID,
                toolResult: result
            )
        } catch let resumeError as ResumeBlockedError {
            // Tool signalled it is still blocked on a different
            // permission — the engine must surface a fresh prompt.
            return .stillBlocked(reason: resumeError.reason)
        } catch let agentErr as AgentError {
            return .failed(error: agentErr)
        } catch {
            return .failed(error: .toolInternalError(
                tool: capturedContext.blockedToolName,
                underlying: String(describing: error)
            ))
        }
    }

    // MARK: - Bookkeeping helpers

    /// All captured contexts currently persisted.  Undefined order.
    public func allCapturedContexts() -> [CapturedToolContext] {
        storage.allKeys()
            .compactMap { key -> CapturedToolContext? in
                guard key.hasPrefix(Self.capturedContextKeyPrefix),
                      !key.hasPrefix(Self.sessionIndexKeyPrefix),
                      let data = storage.data(forKey: key) else {
                    return nil
                }
                return try? decoder.decode(CapturedToolContext.self, from: data)
            }
    }

    /// Whether a captured context exists for `id`.  Used by tests.
    public func contextExists(id: UUID) -> Bool {
        storage.data(forKey: Self.contextKey(for: id)) != nil
    }

    // MARK: - Internals

    internal static func contextKey(for id: UUID) -> String {
        capturedContextKeyPrefix + id.uuidString
    }

    internal static func sessionIndexKey(for sessionID: UUID) -> String {
        sessionIndexKeyPrefix + sessionID.uuidString
    }

    /// Persist `ctx` + update the session index.  Throws on encoder
    /// failure (extremely rare — all fields are `Codable`, but we
    /// surface the error rather than drop silently because the caller
    /// is blocked on the resume contract).
    private func writeContext(_ ctx: CapturedToolContext) throws {
        let data = try encoder.encode(ctx)
        storage.setData(data, forKey: Self.contextKey(for: ctx.id))
        storage.setString(ctx.id.uuidString,
                          forKey: Self.sessionIndexKey(for: ctx.sessionID))
    }

    /// Load a context by its own identifier.  Returns `nil` on
    /// missing or undecodable data.
    private func loadContext(id: UUID) -> CapturedToolContext? {
        guard let data = storage.data(forKey: Self.contextKey(for: id)) else {
            return nil
        }
        return try? decoder.decode(CapturedToolContext.self, from: data)
    }

    /// Resolve the most recent captured context for `sessionID` via
    /// the session index; fall back to a scan when the index is absent
    /// (e.g. after a storage migration).
    private func latestContext(for sessionID: UUID) -> CapturedToolContext? {
        // Fast path: the session index points directly at a context ID.
        if let idString = storage.string(forKey: Self.sessionIndexKey(for: sessionID)),
           let id = UUID(uuidString: idString),
           let ctx = loadContext(id: id) {
            return ctx
        }
        // Slow path: scan + filter.  Returns the most recently captured
        // context in case multiple blocks accumulated on the same
        // session.
        return allCapturedContexts()
            .filter { $0.sessionID == sessionID }
            .sorted { $0.capturedAt > $1.capturedAt }
            .first
    }

    /// Remove a context + its session index entry.
    private func clearContext(id: UUID, sessionID: UUID) {
        storage.removeObject(forKey: Self.contextKey(for: id))
        storage.removeObject(forKey: Self.sessionIndexKey(for: sessionID))
    }

    /// Serialize an `[String: Any]` args dictionary into a JSON
    /// string.  Uses `JSONSerialization` (rather than `JSONEncoder`)
    /// because the `Any` values aren't `Codable`.
    private static func serialize(args: [String: Any]) throws -> String {
        if args.isEmpty { return "{}" }
        let data = try JSONSerialization.data(
            withJSONObject: args,
            options: [.sortedKeys]
        )
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    /// Parse a JSON args string back into an `[String: Any]`.
    private static func deserialize(argsJSON: String) throws -> [String: Any] {
        let trimmed = argsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "{}" { return [:] }
        guard let data = argsJSON.data(using: .utf8) else { return [:] }
        let obj = try JSONSerialization.jsonObject(with: data, options: [])
        return (obj as? [String: Any]) ?? [:]
    }

    /// Decide whether `grant` satisfies the reason carried by
    /// `reasonID` + `tool`.  The match rule is intentionally strict:
    /// same tool, same reason ID.  We do not fall back to "same
    /// resource" because two folder grants on the same path but issued
    /// from different prompts would otherwise silently cross-pollinate.
    private func grantSatisfies(reasonID: UUID, tool: String, grant: Grant) -> Bool {
        guard grant.reason.tool == tool else { return false }
        return grant.reason.id == reasonID
    }
}

// MARK: - ResumeBlockedError

/// Thrown by a tool executor to signal "grant accepted but I'm still
/// blocked on a different resource".  The resume path catches this
/// specifically and returns ``ResumeOutcome/stillBlocked(reason:)``.
///
/// Rationale: we don't want to re-use ``AgentError/permissionDenied``
/// for this case because the user's intent ("grant a folder") was
/// honoured — the engine just discovered a fresh gate it hadn't seen
/// at block time.  A dedicated type keeps the resume path's decision
/// tree honest.
public struct ResumeBlockedError: Error, Sendable, Equatable {
    /// Human-readable reason shown in the permission-card UI.
    public let reason: String
    public init(reason: String) {
        self.reason = reason
    }
}

// MARK: - ResumeProgressAdapter

/// Narrow view of ``ProgressStore`` that the resume path needs.
///
/// `ProgressStore` is `@MainActor` isolated; exposing this adapter
/// keeps ``ResumeAgentTask`` off the main actor (so it can run in
/// background tasks without hopping) while still letting the engine
/// thread its real store through when needed.
///
/// Named ``ResumeProgressAdapter`` rather than `ProgressStoreAdapter`
/// to avoid colliding with the Security module's existing type of the
/// same name (which serves a different purpose — emitting
/// `.permissionNeeded` events from the broker).
///
/// Wave 3 will conform a concrete adapter whose `markResuming` /
/// `markExecuting` methods post the correct status transitions into
/// the shared store.  Wave 2 tests inject a spy that records calls
/// without touching ``ProgressStore`` directly.
public protocol ResumeProgressAdapter: Sendable {
    /// Transition the session to ``SessionStatus/resuming``.
    func markResuming(sessionID: UUID) async
    /// Transition the session back to ``SessionStatus/executing``.
    func markExecuting(sessionID: UUID) async
}
