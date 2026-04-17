//
//  ToolExecutorBrokerAdapter.swift
//  AIAgentCore — Services module (Wave 3 Agent H)
//
//  Wraps any `ToolExecutorProtocol` and routes every call through
//  `PermissionBroker.authorize(...)`.  This is the implementation of
//  the single-path invariant (spec §D #1, §5.10, §7.9): no tool
//  execution path may skip the broker.
//
//  Runtime guard: a task-local `AuthorizationScope.currentToken`
//  catches nested bypass attempts at runtime and maps them onto
//  `AgentError.permissionBypassAttempt`.
//

import Foundation

/// Task-local authorization scope.  Set by
/// ``ToolExecutorBrokerAdapter/execute(tool:args:sessionID:)``
/// while a tool is authorized; inspected to detect nested bypass
/// attempts (a second tool invocation launched from inside the first
/// would appear with `currentToken` already set — a policy violation).
@available(iOS 13.0, macOS 10.15, *)
public enum AuthorizationScope {
    @TaskLocal public static var currentToken: AuthorizationToken?
}

/// Broker-routing adapter.  Every `execute(...)` call goes through
/// `PermissionBroker.authorize(...)` first.  Conforms to
/// `ToolExecutorProtocol` (from Wave 2's `ResumeAgentTask`) so the
/// engine + resume path treat it as a drop-in executor.
@available(iOS 16.0, macOS 13.0, *)
public final class ToolExecutorBrokerAdapter: ToolExecutorProtocol, @unchecked Sendable {

    private let underlying: ToolExecutorProtocol
    private let broker: PermissionBroker

    /// Optional LLM attestation injector.  When the engine has already
    /// obtained a `PermissionReason` from the LLM via the
    /// `request_permission` pseudo-tool, it passes it here and the
    /// adapter forwards it to the broker.
    public var pendingAttestation: PermissionReason?

    public init(
        underlying: ToolExecutorProtocol,
        broker: PermissionBroker = .shared
    ) {
        self.underlying = underlying
        self.broker = broker
    }

    // MARK: - ToolExecutorProtocol

    public func execute(
        tool: String,
        args: [String: Any],
        sessionID: UUID
    ) async throws -> String {
        // Runtime guard: if we are ALREADY inside an authorization
        // scope, something is calling execute(...) from within another
        // tool's execution.  That's a policy violation — the engine
        // must serialize tool calls, and a tool must not directly
        // dispatch a second tool without going back through the engine.
        if AuthorizationScope.currentToken != nil {
            throw AgentError.permissionBypassAttempt(
                tool: tool,
                callSite: "nested ToolExecutorBrokerAdapter.execute"
            )
        }

        do {
            let token = try await broker.authorize(
                tool: tool,
                args: args,
                sessionID: sessionID,
                llmAttestation: pendingAttestation
            )
            // Clear pending attestation so the next call must
            // re-provide it (prevents accidental reuse).
            pendingAttestation = nil

            // Run the underlying executor inside the authorization
            // scope so any bugged re-entrant call trips the guard.
            return try await AuthorizationScope.$currentToken.withValue(token) {
                try await underlying.execute(
                    tool: tool,
                    args: args,
                    sessionID: sessionID
                )
            }
        } catch let permError as PermissionError {
            // Translate broker errors into AgentError for uniform
            // handling upstream (spec §10 taxonomy).
            switch permError {
            case .userDenied(let tool, let resource):
                throw AgentError.permissionDenied(tool: tool, resource: resource.lookupKey)
            case .attestationRequired(let tool):
                // Engine should have provided LLM attestation before
                // this call.  If we got here without one, treat as an
                // internal-error rather than silently proceeding.
                throw AgentError.toolInternalError(
                    tool: tool,
                    underlying: "permission attestation required but not provided"
                )
            case .timeout(let reasonID):
                throw AgentError.toolTimeout(tool: "permission:\(reasonID)")
            case .bypassAttempt(let tool, let callSite):
                throw AgentError.permissionBypassAttempt(tool: tool, callSite: callSite)
            case .resourceUnresolvable(let tool):
                throw AgentError.toolInternalError(
                    tool: tool,
                    underlying: "could not derive resource identifier from tool args"
                )
            case .toolDisabledByUser(let tool, let reason):
                // Phase 2 P2.5 allowlist denial: the user has disabled
                // this tool in Settings. Surface as a permission denial
                // so the engine's DispositionRouter emits the reason to
                // the LLM, which can then adapt (§7.5 plan-mode bridge).
                throw AgentError.permissionDenied(tool: tool, resource: reason)
            }
        }
    }
}
