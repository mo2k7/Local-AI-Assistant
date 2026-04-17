// PermissionBroker.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §5.4, §5.10.
//
// Single choke point for all iOS tool invocations. Every call to
// `IOSToolExecutor.execute` must pass through `PermissionBroker.authorize` —
// bypasses are defended in 3 layers (§7.9):
//
// 1. Architectural: `IOSToolExecutor` is the sole tool invoker.
// 2. Unit test (`test_no_tool_bypass.swift`) — parses source for invariants.
// 3. Runtime thread-local `authorizationToken` — tool impls fatal-error in
//    DEBUG / emit `policy_violation_bypass_attempt` in Release when absent.

import Foundation

// MARK: - Public error surface

/// Errors thrown by `PermissionBroker.authorize`.
public enum PermissionError: Error, Equatable, Sendable {
    /// The tool call is at tier >= `.t1` but no attestation was produced by
    /// the LLM (neither inline nor through the injected requestor).
    case attestationRequired(tool: String)
    /// The user explicitly denied the permission card.
    case userDenied(tool: String, resource: ResourceIdentifier)
    /// The user took longer than the broker's timeout to respond.
    case timeout(reasonID: UUID)
    /// Unit-test/hard-fail signal for the §5.10 invariant.
    case bypassAttempt(tool: String, callSite: String)
    /// The broker could not derive a resource from the tool args — only
    /// surfaces in tests that pass ambiguous dicts.
    case resourceUnresolvable(tool: String)
    /// The user has disabled this tool in Settings (Phase 2 P2.5). The
    /// broker surfaces this before any tier resolution so a disabled
    /// tool never prompts a permission card. `reason` is a user-facing
    /// string suitable for direct display in Siri snippets / Live
    /// Activities.
    case toolDisabledByUser(tool: String, reason: String)
}

// MARK: - Async user-response contract

/// Response from the user's permission surface (card, live-activity button,
/// snippet picker).
public enum PermissionUserResponse: Sendable, Equatable {
    /// User tapped allow; `scope` is what they selected (the broker applies
    /// §5.6 T3/T4 downgrade before persisting).
    case allowed(scope: GrantScope)
    /// User tapped deny.
    case denied
}

/// Abstraction the broker uses to wait for a user's response to an attestation
/// card. The default implementation times out — real surfaces (Siri snippet,
/// main-app modal, Live Activity) inject their own conformers.
@available(iOS 16.0, macOS 13.0, *)
public protocol PermissionUserResponseProvider: Sendable {
    /// Wait for the user's decision for the given attestation. Must respect
    /// `timeout` — `PermissionError.timeout` should be thrown if the user
    /// does not respond in time.
    func awaitResponse(
        reasonID: UUID,
        tier: SecurityTier,
        timeout: Duration
    ) async throws -> PermissionUserResponse
}

/// Default provider used when the broker is constructed without an explicit
/// user surface. Always times out immediately — appropriate for tests; real
/// surfaces in Wave 3 provide a proper conformer wired to the `PermissionCard`.
@available(iOS 16.0, macOS 13.0, *)
public struct DefaultUserResponseProvider: PermissionUserResponseProvider {
    public init() {}
    public func awaitResponse(
        reasonID: UUID,
        tier: SecurityTier,
        timeout: Duration
    ) async throws -> PermissionUserResponse {
        throw PermissionError.timeout(reasonID: reasonID)
    }
}

// MARK: - LLM-attestation contract

/// Abstraction for requesting a `PermissionReason` from the LLM via the
/// `request_permission` pseudo-tool (§5.5). When the engine has already
/// produced an attestation inline, the broker uses it directly; otherwise it
/// falls back to this requestor.
public protocol LLMAttestationRequestor: Sendable {
    func requestAttestation(
        tool: String,
        args: [String: Any],
        tier: SecurityTier,
        sessionID: UUID
    ) async throws -> PermissionReason
}

// MARK: - Audit sink (optional)

/// Minimal audit surface the broker emits to — kept as a protocol so the
/// concrete audit logger (in `agent_host/audit_logger.py` on the backend; a
/// Swift wrapper arrives in a later wave) can be plugged in without the
/// Security module importing it directly.
public protocol PermissionAuditSink: Sendable {
    func log(_ event: PermissionAuditEvent)
}

/// Audit event payload. Mirrors the 6 new event types in spec §5.8.
public enum PermissionAuditEvent: Sendable {
    case toolAuthorizedT0(tool: String, sessionID: UUID)
    case grantConsumed(grantID: UUID, tool: String, sessionID: UUID)
    case permissionRequested(reasonID: UUID, tool: String, tier: SecurityTier, sessionID: UUID)
    case permissionGranted(grantID: UUID, reasonID: UUID, tool: String, sessionID: UUID)
    case permissionDenied(reasonID: UUID, tool: String, sessionID: UUID)
    case grantScopeDowngraded(reasonID: UUID, requested: GrantScope, enforced: GrantScope, tier: SecurityTier)
    case policyViolationBypassAttempt(tool: String, callSite: String, sessionID: UUID)
}

/// No-op sink — the default when no audit backend is wired in. Real usage
/// injects a backend bridge.
public struct NoOpAuditSink: PermissionAuditSink {
    public init() {}
    public func log(_ event: PermissionAuditEvent) {}
}

/// In-memory audit sink for tests. Keeps the full event sequence.
public final class InMemoryAuditSink: PermissionAuditSink, @unchecked Sendable {
    private var eventsStorage: [PermissionAuditEvent] = []
    private let lock = NSLock()
    public init() {}
    public var events: [PermissionAuditEvent] {
        lock.lock(); defer { lock.unlock() }
        return eventsStorage
    }
    public func log(_ event: PermissionAuditEvent) {
        lock.lock(); defer { lock.unlock() }
        eventsStorage.append(event)
    }
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        eventsStorage.removeAll()
    }
}

// MARK: - Progress sink protocol

/// Minimal surface the broker needs from a progress store. Kept protocol-
/// shaped so the broker can be tested without constructing the full
/// `ProgressStore` (which is `@MainActor` and requires timer wiring).
public protocol PermissionProgressSink: Sendable {
    /// Emit a `.permissionNeeded` event on behalf of the broker. Must be
    /// thread-safe — the broker may call this from any actor.
    func emitPermissionNeeded(_ reason: PermissionReason, sessionID: UUID) async
}

/// Bridge that routes emissions into the real `ProgressStore.shared`.
/// Isolation hop (`@MainActor`) happens inside `emit`.
@available(iOS 17.0, macOS 14.0, *)
public struct ProgressStoreAdapter: PermissionProgressSink {
    public init() {}
    public func emitPermissionNeeded(_ reason: PermissionReason, sessionID: UUID) async {
        await MainActor.run {
            ProgressStore.shared.apply(.permissionNeeded(reason), sessionID: sessionID)
        }
    }
}

/// No-op progress sink — used when the broker runs in a test harness that
/// doesn't care about UI signalling.
public struct NoOpProgressSink: PermissionProgressSink {
    public init() {}
    public func emitPermissionNeeded(_ reason: PermissionReason, sessionID: UUID) async {}
}

/// Capturing progress sink used by unit tests.
public final class CapturingProgressSink: PermissionProgressSink, @unchecked Sendable {
    private var captured: [(PermissionReason, UUID)] = []
    private let lock = NSLock()
    public init() {}
    public var recorded: [(PermissionReason, UUID)] {
        lock.lock(); defer { lock.unlock() }
        return captured
    }
    public func emitPermissionNeeded(_ reason: PermissionReason, sessionID: UUID) async {
        record(reason, sessionID: sessionID)
    }
    /// Synchronous record path — separated from the async entry so the
    /// `NSLock` operation is not flagged for Swift 6 async-context warnings.
    private func record(_ reason: PermissionReason, sessionID: UUID) {
        lock.lock(); defer { lock.unlock() }
        captured.append((reason, sessionID))
    }
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        captured.removeAll()
    }
}

// MARK: - PermissionBroker

/// Authorises tool calls. See class-header doc for the 3-layer bypass
/// defence. Marked `@unchecked Sendable` because the internal dependencies
/// are value-like or thread-safe under their own locks; we do not mutate
/// shared state directly from this class.
@available(iOS 16.0, macOS 13.0, *)
public final class PermissionBroker: @unchecked Sendable {

    // MARK: Dependencies

    private let grantStore: GrantStore
    private let tierResolver: TierResolver
    private let progressSink: PermissionProgressSink
    private let attestationRequestor: LLMAttestationRequestor?
    private let userResponseProvider: PermissionUserResponseProvider
    private let auditSink: PermissionAuditSink
    /// Optional per-tool allowlist checker (Phase 2 P2.5). When
    /// non-nil, the broker consults it as Step 0 of `authorize(...)` —
    /// a blocked tool short-circuits with
    /// ``PermissionError/toolDisabledByUser(tool:reason:)`` before any
    /// tier resolution or grant lookup runs. Passing `nil` preserves
    /// pre-Wave-5 behaviour (no allowlist enforcement).
    private let allowlistChecker: ToolAllowlistChecker?

    /// Timeout applied to `userResponseProvider.awaitResponse` when the broker
    /// surfaces a permission card. 120s matches the Siri session-retention
    /// window (§3.2); the default provider throws synchronously so this value
    /// is only honoured by production surfaces.
    public let userResponseTimeout: Duration

    /// Policy version stamped onto new grants. Broker clients that want to
    /// bump the tool policy version should construct a new broker with the
    /// updated value.
    public let policyVersion: String

    // MARK: Canonical singleton

    /// Shared broker used throughout the agent. Tests should construct their
    /// own instance to inject mocks.
    public static let shared = PermissionBroker()

    // MARK: Init

    public init(
        grantStore: GrantStore = .shared,
        tierResolver: TierResolver = TierResolver(),
        progressSink: PermissionProgressSink? = nil,
        attestationRequestor: LLMAttestationRequestor? = nil,
        userResponseProvider: PermissionUserResponseProvider = DefaultUserResponseProvider(),
        auditSink: PermissionAuditSink = NoOpAuditSink(),
        userResponseTimeout: Duration = .seconds(120),
        policyVersion: String = "1.0",
        allowlistChecker: ToolAllowlistChecker? = nil
    ) {
        self.grantStore = grantStore
        self.tierResolver = tierResolver
        self.progressSink = progressSink ?? NoOpProgressSink()
        self.attestationRequestor = attestationRequestor
        self.userResponseProvider = userResponseProvider
        self.auditSink = auditSink
        self.userResponseTimeout = userResponseTimeout
        self.policyVersion = policyVersion
        self.allowlistChecker = allowlistChecker
    }

    // MARK: Authorize

    /// Authorize a tool call. Wraps every tool invocation on iOS.
    ///
    /// Flow:
    /// 1. Resolve tier via `TierResolver`.
    /// 2. Look up matching grant → silent success if found.
    /// 3. `.t0` → auto-proceed, audit only.
    /// 4. `.t1+` → require attestation (inline or via requestor).
    /// 5. Surface to user via progress sink, await response.
    /// 6. On allow → create grant, return token. On deny → throw.
    public func authorize(
        tool: String,
        args: [String: Any],
        sessionID: UUID,
        llmAttestation: PermissionReason? = nil
    ) async throws -> AuthorizationToken {
        // Step 0 (Phase 2 P2.5): user allowlist gate.  Short-circuits
        // before tier resolution so disabled tools never prompt a card
        // and never run.  Nil checker means "no allowlist policy" —
        // preserves pre-Wave-5 behaviour.
        if let checker = allowlistChecker,
           let reason = checker.checkAllowed(tool: tool) {
            throw PermissionError.toolDisabledByUser(tool: tool, reason: reason)
        }

        // Step 1: tier resolution.
        let tier = await tierResolver.resolveTier(
            tool: tool,
            args: args,
            sessionID: sessionID
        )

        // Step 2: grant short-circuit.
        if let resource = tierResolver.resolveResource(tool: tool, args: args),
           let grant = grantStore.findMatching(
               tool: tool,
               resource: resource,
               sessionID: sessionID
           ) {
            grantStore.recordUse(grantID: grant.id)
            auditSink.log(.grantConsumed(grantID: grant.id, tool: tool, sessionID: sessionID))
            return AuthorizationToken(
                sessionID: sessionID,
                grantID: grant.id,
                tool: tool
            )
        }

        // Step 3: T0 auto-approve.
        if tier == .t0 {
            auditSink.log(.toolAuthorizedT0(tool: tool, sessionID: sessionID))
            return AuthorizationToken(
                sessionID: sessionID,
                grantID: nil,
                tool: tool
            )
        }

        // Step 4: obtain attestation.
        let reason: PermissionReason
        if let inline = llmAttestation {
            reason = inline
        } else if let requestor = attestationRequestor {
            reason = try await requestor.requestAttestation(
                tool: tool,
                args: args,
                tier: tier,
                sessionID: sessionID
            )
        } else {
            throw PermissionError.attestationRequired(tool: tool)
        }

        auditSink.log(.permissionRequested(
            reasonID: reason.id,
            tool: tool,
            tier: tier,
            sessionID: sessionID
        ))

        // Step 5: surface to user.
        await progressSink.emitPermissionNeeded(reason, sessionID: sessionID)

        // Step 6: await response with broker-owned timeout.
        let response: PermissionUserResponse
        do {
            response = try await userResponseProvider.awaitResponse(
                reasonID: reason.id,
                tier: tier,
                timeout: userResponseTimeout
            )
        } catch {
            // Preserve typed errors (timeout / bypass / denied). Wrap any
            // unexpected error as a timeout so the broker never silently
            // authorises a call after an exception on the user surface.
            if let permissionErr = error as? PermissionError { throw permissionErr }
            throw PermissionError.timeout(reasonID: reason.id)
        }

        switch response {
        case .allowed(let requestedScope):
            let enforced = GrantScope.enforcedScope(requested: requestedScope, tier: tier)
            if enforced != requestedScope {
                auditSink.log(.grantScopeDowngraded(
                    reasonID: reason.id,
                    requested: requestedScope,
                    enforced: enforced,
                    tier: tier
                ))
            }
            let grant = grantStore.createGrant(
                reason: reason,
                scope: enforced,
                source: .userConfirmed,
                planID: nil,
                policyVersion: policyVersion
            )
            auditSink.log(.permissionGranted(
                grantID: grant.id,
                reasonID: reason.id,
                tool: tool,
                sessionID: sessionID
            ))
            return AuthorizationToken(
                sessionID: sessionID,
                grantID: grant.id,
                tool: tool
            )

        case .denied:
            auditSink.log(.permissionDenied(
                reasonID: reason.id,
                tool: tool,
                sessionID: sessionID
            ))
            throw PermissionError.userDenied(tool: tool, resource: reason.resource)
        }
    }
}
