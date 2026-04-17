//
//  HostContext.swift
//  AIAgentCore — Services module (Wave 3 Agent H)
//
//  Tiny marker type used by ``SiriAgentEngine`` to identify which
//  process it is running in.  The engine is deliberately
//  process-agnostic (spec §D invariant #10) — it uses this value only
//  for logging prefixes and for deciding which ``FallbackDialog`` shape
//  to emit when a user-visible path differs between extension and
//  main-app contexts.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §4.5 (process-agnostic engine) and §1.1 (three-tier structure).
//

import Foundation

/// Which process is currently hosting a ``SiriAgentEngine``.
///
/// The engine itself is the same class in both — nothing branches on
/// this value for *behaviour*; it only affects logging + fallback copy.
/// Code that wants to gate logic on the host (e.g. "only start a Live
/// Activity from the extension") should inject the appropriate
/// collaborators instead, keeping the engine free of environment
/// sniffing.
public enum HostContext: String, Sendable, Codable, CaseIterable, Equatable {
    /// Running inside `AIAgentIntents.appex`, the Siri App Intents
    /// extension.  Cold-start is fast (~500 ms) but the Siri ceiling
    /// forces escalation at T=8s (spec §4.2).
    case extensionProcess
    /// Running inside the main `AIAgentUI` app target.  Cold-start is
    /// slower but the process retains control for the full
    /// `beginBackgroundTask` / ActivityKit extension budget.
    case mainApp

    /// Human-readable label suitable for log prefixes and debug
    /// diagnostics.  Not surfaced to users.
    public var displayName: String {
        switch self {
        case .extensionProcess: return "AIAgentIntents.appex"
        case .mainApp:          return "AIAgentUI"
        }
    }
}
