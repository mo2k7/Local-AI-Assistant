//
//  ToolAllowlistChecker.swift
//  AIAgentCore — Phase 2 P2.5 (Per-tool allowlist UI).
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §A.2 P2.5.
//
//  ## Wave 5 wiring (pending)
//
//  This file ships the protocol + default impl but does **not** modify
//  ``PermissionBroker``. Wave 5 will:
//
//  1. Add an optional `ToolAllowlistChecker?` dependency to
//     `PermissionBroker.init(...)`, defaulting to
//     ``DefaultToolAllowlistChecker()``.
//  2. Inside `authorize(tool:args:sessionID:llmAttestation:)`, call
//     `checker.checkAllowed(tool:)` **before** tier resolution. A
//     non-nil return string short-circuits with a new
//     `PermissionError.toolDisabledByUser(tool:reason:)` case.
//  3. Log a new `permissionDeniedByAllowlist` audit event so the
//     denial is traceable.
//
//  Phase 2 stops at shipping the checker so that wiring is a mechanical
//  change in Wave 5 — no behaviour drift for existing callers.
//

import Foundation

/// Synchronous check the ``PermissionBroker`` will consult in Wave 5
/// before tier resolution. Kept protocol-shaped so tests and alternate
/// wirings (e.g. enterprise MDM allowlists) can substitute their own
/// policy without touching `PermissionBroker`.
public protocol ToolAllowlistChecker: Sendable {
    /// Is `tool` allowed by the current user preference?
    ///
    /// - Returns: `nil` when the tool is allowed; a user-facing reason
    ///   string (safe to surface verbatim in a Siri snippet / Live
    ///   Activity) when the tool is blocked.
    func checkAllowed(tool: String) -> String?
}

/// Production checker — reads from the shared
/// ``ToolAllowlistStore``. Safe to construct off the main actor
/// because the read is hopped through `MainActor.assumeIsolated`; the
/// broker's `authorize` is `async` and often already on MainActor by
/// the time it consults the checker.
@available(iOS 17.0, macOS 14.0, *)
public struct DefaultToolAllowlistChecker: ToolAllowlistChecker {

    public init() {}

    public func checkAllowed(tool: String) -> String? {
        // `ToolAllowlistStore.shared` is `@MainActor`. The broker
        // currently dispatches its user-surface hops from MainActor,
        // so `assumeIsolated` is the cheapest bridge that doesn't
        // require flipping the broker to `async` reads here.
        let enabled = MainActor.assumeIsolated {
            ToolAllowlistStore.shared.allowlist.isEnabled(tool)
        }
        if enabled { return nil }
        return Self.blockedReason(for: tool)
    }

    /// User-facing string shown when a tool is disabled. Extracted so
    /// Wave 5 audit logging + tests can assert on the exact copy.
    public static func blockedReason(for tool: String) -> String {
        "You've disabled \(tool) in Settings. Ask AI Agent to use something else."
    }
}

/// Test double — returns a fixed verdict regardless of input. Useful
/// for exercising broker behaviour without spinning up the full
/// `@MainActor` store.
public struct StaticToolAllowlistChecker: ToolAllowlistChecker {
    private let blocked: Set<String>
    private let reasonBuilder: @Sendable (String) -> String

    public init(
        blocked: Set<String> = [],
        reasonBuilder: @escaping @Sendable (String) -> String = { "\($0) is disabled." }
    ) {
        self.blocked = blocked
        self.reasonBuilder = reasonBuilder
    }

    public func checkAllowed(tool: String) -> String? {
        blocked.contains(tool) ? reasonBuilder(tool) : nil
    }
}
