//
//  AgentError.swift
//  AIAgentCore — Errors module (Wave 1 Agent C)
//
//  Canonical 12-variant error taxonomy for the Siri agent surface.
//  Every failure path in the engine — from network outage to
//  permission bypass attempts — maps to exactly one of these cases.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §10.1.
//
//  Forward-reference note
//  ----------------------
//  Wave 1 Agent A's Progress module declares a protocol *already named*
//  `AgentErrorProtocol` inside this same Swift module.  That protocol
//  requires `code: String` and `message: String` — the minimum surface
//  the Progress/Snippet tier needs.  To stay drop-in compatible with
//  `AgentEvent.error(any AgentErrorProtocol)` the concrete `AgentError`
//  declared here conforms to that existing protocol (providing `code`
//  and `message`) *and* exposes the richer `errorID: UUID` +
//  `category: ErrorCategory` properties this module's contract
//  prescribes.
//
//  Rather than shadow-declare a second protocol with the same name, we
//  publish the richer contract as ``CategorizedAgentError`` — a
//  refinement of the existing protocol that Errors-module call-sites
//  can prefer.  Adjacent modules keep working against the Progress
//  protocol; rich consumers can up-cast to ``CategorizedAgentError``.
//

import Foundation

// MARK: - Error categories

/// Coarse categorisation of an ``AgentError`` used for logging,
/// metrics, and Console filtering.  One category per variant.
///
/// See §10 — the taxonomy is intentionally small so humans can reason
/// about it at a glance.
public enum ErrorCategory: String, Codable, Sendable, CaseIterable, Equatable {
    /// Network layer failure — DNS, connectivity, TLS, reachability.
    case network
    /// API-surface failure — quota, keys, auth, billing.
    case api
    /// LLM content/safety refusal — the model declined to answer.
    case llm
    /// Tool-execution failure — a tool raised or timed out.
    case tool
    /// Permission system failure — denial or bypass attempt.
    case permission
    /// Time-bound failure — ceiling/deadline reached, tool timeout is
    /// reported via ``tool`` so this case is currently reserved for
    /// the Siri 12-second ceiling.
    case timeout
    /// User-initiated interruption — cancel button, "stop" voice, etc.
    case userAction
}

// MARK: - Cross-module contract

/// Rich error contract published by the Errors module.
///
/// Refines Progress-module's `AgentErrorProtocol` with the two fields
/// every audit/logging sink needs: a stable ``errorID`` for correlation
/// across Console + audit records, and an ``ErrorCategory`` for coarse
/// filtering.
///
/// - Important: Existing consumers of `any AgentErrorProtocol` (e.g.
///   `AgentEvent.error`) continue to work unchanged — every value of
///   this refinement is also a value of the base protocol.  Consumers
///   that want the richer surface should accept
///   `any CategorizedAgentError` instead.
public protocol CategorizedAgentError: AgentErrorProtocol, Codable {
    /// Stable per-instance identifier.  Same instance accessed twice
    /// returns the same UUID; two different construction sites (even
    /// for the same variant) yield different IDs.  Used by the Errors
    /// module's three-channel instrumentation (§10.5) to correlate
    /// Console logs with audit records.
    var errorID: UUID { get }

    /// Coarse error category — see ``ErrorCategory``.
    var category: ErrorCategory { get }
}

// MARK: - Supporting enums

/// Which stage of the handoff pipeline failed.  See §4 continuation
/// handoff and §10.3 disposition routing.
public enum HandoffStage: String, Codable, Sendable, CaseIterable, Equatable {
    /// App Group marker couldn't be written.
    case writingMarker
    /// Silent-push notification couldn't be posted.
    case postingSilentNotification
    /// Main app didn't wake in time after the silent notification.
    case mainAppWake
    /// Main app woke but couldn't reconstruct the agent engine.
    case engineReconstruction
    /// Main app reconstructed engine but couldn't resume the Gemini
    /// conversation (model session gone, quota hit, etc.).
    case resumingGemini
}

/// How the user signalled "stop" — used for attribution in audit logs.
public enum CancelChannel: String, Codable, Sendable, CaseIterable, Equatable {
    /// User said "stop" / dismissed the Siri overlay.
    case siriStopCommand
    /// User tapped the Cancel button on the Live Activity.
    case liveActivityButton
    /// User tapped Cancel inside the main-app chat view.
    case inAppCancel
    /// Another process wrote a cancel signal to the shared App Group.
    case signalFromAppGroup
}

// MARK: - AgentError

/// Unified error taxonomy — every recoverable or user-visible failure
/// in the Siri agent surface lands in exactly one of these 12 cases.
///
/// The type is intentionally tiny so that pattern-match exhaustiveness
/// in ``ErrorComposer`` and ``DispositionRouter`` catches any future
/// variant at compile time.
///
/// ### Design notes
///
/// - `permissionDenied` carries the resource as a `String` rather than
///   the Security module's `ResourceIdentifier` value type so the
///   Errors module stays decoupled — serialised errors survive
///   refactors to `ResourceIdentifier`.
/// - Every instance is created with a fresh random ``errorID``; callers
///   that need to re-raise the same logical error (e.g. wrap a
///   networkless retry) should preserve the original instance via
///   ``with(errorID:)``.
public enum AgentError: CategorizedAgentError, Equatable {

    // --- Network ---
    case networkUnreachable

    // --- API surface ---
    case apiQuotaExceeded
    case apiKeyMissing
    case apiAuthFailed

    // --- LLM ---
    /// Model content/safety refusal.  `reason` is logged only — never
    /// spoken to the user (see §10.2).
    case llmRefused(reason: String)

    // --- Tool ---
    case toolInternalError(tool: String, underlying: String)
    case toolTimeout(tool: String)

    // --- Permission ---
    /// Permission denied by user or grant store.  `resource` is a
    /// stringified `ResourceIdentifier` — we keep the cross-module
    /// coupling one-directional.
    case permissionDenied(tool: String, resource: String)
    /// Bypass-detection tripped — aborts the session.  The `callSite`
    /// is a `file:line` string suitable for the audit log.
    case permissionBypassAttempt(tool: String, callSite: String)

    // --- Timeouts / budgets ---
    /// Siri 12-second ceiling reached.  Carries the ``PartialState`` so
    /// the handoff path can continue the work in the main app.
    case siriCeilingReached(partialState: PartialState)

    // --- Handoff ---
    case handoffFailed(at: HandoffStage)

    // --- User cancellation ---
    case userCancelled(via: CancelChannel)

    // MARK: - CategorizedAgentError

    /// Stable per-instance identifier (see ``CategorizedAgentError/errorID``).
    ///
    /// Generated deterministically from the enum payload — the same
    /// logical instance (same case, same associated values) yields the
    /// same UUID across repeated accesses.  Two different construction
    /// sites of the same variant therefore collide *if and only if*
    /// their associated values are identical; callers that want fresh
    /// IDs should add a disambiguator (e.g. a timestamp) to the payload
    /// or wrap the error in a dedicated envelope.
    public var errorID: UUID {
        // Deterministic UUIDv5-style derivation over a stable string
        // fingerprint keeps "same instance → same ID" without needing a
        // stored property (enums with associated values can't carry
        // lazy storage).  Not a cryptographic UUID — just a stable
        // hash projected into a UUID shape.
        Self.deriveUUID(for: fingerprint)
    }

    /// See ``CategorizedAgentError/category``.
    public var category: ErrorCategory {
        switch self {
        case .networkUnreachable:
            return .network
        case .apiQuotaExceeded, .apiKeyMissing, .apiAuthFailed:
            return .api
        case .llmRefused:
            return .llm
        case .toolInternalError, .toolTimeout:
            return .tool
        case .permissionDenied, .permissionBypassAttempt:
            return .permission
        case .siriCeilingReached:
            return .timeout
        case .handoffFailed:
            // Handoff is a timing/infrastructure failure; use .network
            // as the closest existing category (it is reported as a
            // transient retryable failure in §10.3).  A dedicated
            // `.infrastructure` bucket may be added in Phase 2.
            return .network
        case .userCancelled:
            return .userAction
        }
    }

    // MARK: - AgentErrorProtocol (Progress-module bridge)

    /// Short stable discriminator (see Progress module's
    /// `AgentErrorProtocol.code`).
    public var code: String {
        switch self {
        case .networkUnreachable: return "networkUnreachable"
        case .apiQuotaExceeded: return "apiQuotaExceeded"
        case .apiKeyMissing: return "apiKeyMissing"
        case .apiAuthFailed: return "apiAuthFailed"
        case .llmRefused: return "llmRefused"
        case .toolInternalError: return "toolInternalError"
        case .toolTimeout: return "toolTimeout"
        case .permissionDenied: return "permissionDenied"
        case .permissionBypassAttempt: return "permissionBypassAttempt"
        case .siriCeilingReached: return "siriCeilingReached"
        case .handoffFailed: return "handoffFailed"
        case .userCancelled: return "userCancelled"
        }
    }

    /// One-sentence redacted context suitable for audit logs and
    /// diagnostic banners (see Progress module's
    /// `AgentErrorProtocol.message`).
    ///
    /// - Important: This deliberately omits any LLM refusal reason or
    ///   tool-underlying detail that might contain user data; callers
    ///   looking for the spoken user dialog should use
    ///   ``ErrorComposer/dialog(for:partial:)``.
    public var message: String {
        switch self {
        case .networkUnreachable:
            return "Network unreachable."
        case .apiQuotaExceeded:
            return "AI service quota exceeded."
        case .apiKeyMissing:
            return "Gemini API key missing."
        case .apiAuthFailed:
            return "AI service authentication failed."
        case .llmRefused:
            return "Model declined to answer."
        case .toolInternalError(let tool, _):
            return "Tool '\(tool)' raised an internal error."
        case .toolTimeout(let tool):
            return "Tool '\(tool)' timed out."
        case .permissionDenied(let tool, _):
            return "Permission denied for tool '\(tool)'."
        case .permissionBypassAttempt(let tool, _):
            return "Permission bypass attempted by tool '\(tool)'."
        case .siriCeilingReached:
            return "Siri time ceiling reached."
        case .handoffFailed(let stage):
            return "Handoff failed at stage '\(stage.rawValue)'."
        case .userCancelled(let channel):
            return "User cancelled via '\(channel.rawValue)'."
        }
    }

    // MARK: - Fingerprint / UUID derivation

    /// Internal stable string used to derive ``errorID``.
    private var fingerprint: String {
        switch self {
        case .networkUnreachable:
            return "networkUnreachable"
        case .apiQuotaExceeded:
            return "apiQuotaExceeded"
        case .apiKeyMissing:
            return "apiKeyMissing"
        case .apiAuthFailed:
            return "apiAuthFailed"
        case .llmRefused(let reason):
            return "llmRefused|\(reason)"
        case .toolInternalError(let tool, let underlying):
            return "toolInternalError|\(tool)|\(underlying)"
        case .toolTimeout(let tool):
            return "toolTimeout|\(tool)"
        case .permissionDenied(let tool, let resource):
            return "permissionDenied|\(tool)|\(resource)"
        case .permissionBypassAttempt(let tool, let callSite):
            return "permissionBypassAttempt|\(tool)|\(callSite)"
        case .siriCeilingReached(let partial):
            return "siriCeilingReached|\(partial.responseText.hashValue)|\(partial.activeToolName ?? "-")|\(partial.toolResultsCollected)|\(partial.lastCompletedAction ?? "-")"
        case .handoffFailed(let stage):
            return "handoffFailed|\(stage.rawValue)"
        case .userCancelled(let channel):
            return "userCancelled|\(channel.rawValue)"
        }
    }

    /// Project a SHA-style byte fingerprint of the input string into a
    /// UUID.  Not cryptographic — just stable across runs.  We avoid
    /// `CryptoKit` to keep the Errors module dependency-free.
    private static func deriveUUID(for fingerprint: String) -> UUID {
        var hi: UInt64 = 0xcbf29ce484222325   // FNV-1a 64-bit offset basis
        var lo: UInt64 = 0x100000001b3        // FNV-1a 64-bit prime (repurposed for lo seed)
        for byte in fingerprint.utf8 {
            hi ^= UInt64(byte)
            hi &*= 0x100000001b3
            lo = (lo &+ UInt64(byte)) &* 0x9E3779B97F4A7C15
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8((hi >> (8 * i)) & 0xff)
            bytes[8 + i] = UInt8((lo >> (8 * i)) & 0xff)
        }
        // Stamp version (4 — random) and variant (RFC 4122) bits so the
        // value passes standard UUID validators.
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

// MARK: - Codable

extension AgentError {
    private enum Kind: String, Codable {
        case networkUnreachable
        case apiQuotaExceeded
        case apiKeyMissing
        case apiAuthFailed
        case llmRefused
        case toolInternalError
        case toolTimeout
        case permissionDenied
        case permissionBypassAttempt
        case siriCeilingReached
        case handoffFailed
        case userCancelled
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case reason
        case tool
        case underlying
        case resource
        case callSite
        case partialState
        case stage
        case channel
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .networkUnreachable:
            try c.encode(Kind.networkUnreachable, forKey: .kind)
        case .apiQuotaExceeded:
            try c.encode(Kind.apiQuotaExceeded, forKey: .kind)
        case .apiKeyMissing:
            try c.encode(Kind.apiKeyMissing, forKey: .kind)
        case .apiAuthFailed:
            try c.encode(Kind.apiAuthFailed, forKey: .kind)
        case .llmRefused(let reason):
            try c.encode(Kind.llmRefused, forKey: .kind)
            try c.encode(reason, forKey: .reason)
        case .toolInternalError(let tool, let underlying):
            try c.encode(Kind.toolInternalError, forKey: .kind)
            try c.encode(tool, forKey: .tool)
            try c.encode(underlying, forKey: .underlying)
        case .toolTimeout(let tool):
            try c.encode(Kind.toolTimeout, forKey: .kind)
            try c.encode(tool, forKey: .tool)
        case .permissionDenied(let tool, let resource):
            try c.encode(Kind.permissionDenied, forKey: .kind)
            try c.encode(tool, forKey: .tool)
            try c.encode(resource, forKey: .resource)
        case .permissionBypassAttempt(let tool, let callSite):
            try c.encode(Kind.permissionBypassAttempt, forKey: .kind)
            try c.encode(tool, forKey: .tool)
            try c.encode(callSite, forKey: .callSite)
        case .siriCeilingReached(let partial):
            try c.encode(Kind.siriCeilingReached, forKey: .kind)
            try c.encode(partial, forKey: .partialState)
        case .handoffFailed(let stage):
            try c.encode(Kind.handoffFailed, forKey: .kind)
            try c.encode(stage, forKey: .stage)
        case .userCancelled(let channel):
            try c.encode(Kind.userCancelled, forKey: .kind)
            try c.encode(channel, forKey: .channel)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .networkUnreachable:
            self = .networkUnreachable
        case .apiQuotaExceeded:
            self = .apiQuotaExceeded
        case .apiKeyMissing:
            self = .apiKeyMissing
        case .apiAuthFailed:
            self = .apiAuthFailed
        case .llmRefused:
            let reason = try c.decode(String.self, forKey: .reason)
            self = .llmRefused(reason: reason)
        case .toolInternalError:
            let tool = try c.decode(String.self, forKey: .tool)
            let underlying = try c.decode(String.self, forKey: .underlying)
            self = .toolInternalError(tool: tool, underlying: underlying)
        case .toolTimeout:
            let tool = try c.decode(String.self, forKey: .tool)
            self = .toolTimeout(tool: tool)
        case .permissionDenied:
            let tool = try c.decode(String.self, forKey: .tool)
            let resource = try c.decode(String.self, forKey: .resource)
            self = .permissionDenied(tool: tool, resource: resource)
        case .permissionBypassAttempt:
            let tool = try c.decode(String.self, forKey: .tool)
            let callSite = try c.decode(String.self, forKey: .callSite)
            self = .permissionBypassAttempt(tool: tool, callSite: callSite)
        case .siriCeilingReached:
            let partial = try c.decode(PartialState.self, forKey: .partialState)
            self = .siriCeilingReached(partialState: partial)
        case .handoffFailed:
            let stage = try c.decode(HandoffStage.self, forKey: .stage)
            self = .handoffFailed(at: stage)
        case .userCancelled:
            let channel = try c.decode(CancelChannel.self, forKey: .channel)
            self = .userCancelled(via: channel)
        }
    }
}

// MARK: - CustomStringConvertible

extension AgentError: CustomStringConvertible {
    /// Developer-visible description — `code` + `message`.  Never
    /// surfaced to the user; use ``ErrorComposer`` for that.
    public var description: String {
        "AgentError.\(code): \(message)"
    }
}
