//
//  ToolAllowlist.swift
//  AIAgentCore — Phase 2 P2.5 (Per-tool allowlist UI).
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §A.2 P2.5.
//
//  Immutable value type describing which tools the user has enabled /
//  disabled from Settings. The `PermissionBroker` consults this before
//  tier resolution — disabled tools short-circuit with a user-friendly
//  error (spec §A.2 P2.5).
//
//  Phase 2 status: this type ships with a default impl checker
//  (``DefaultToolAllowlistChecker``) but the broker is not yet wired.
//  Wave 5 will inject the checker into `PermissionBroker.init`.
//

import Foundation

/// User-preference allowlist toggling individual tools on or off.
///
/// The value is intentionally immutable — mutations return a new
/// instance (`setEnabled(_:_:)`). The canonical live copy lives in
/// ``ToolAllowlistStore`` which owns persistence + `@Observable`
/// updates.
///
/// ## Semantics
///
/// * `isEnabled(_:)` is **permissive by default** — unknown tool names
///   return `true`. The PermissionBroker is the real enforcement
///   point; the allowlist is an extra guardrail that only fires on
///   tools the user has explicitly disabled. A mis-typed or
///   future-shipped tool name must not accidentally be blocked.
/// * Defaults (``default``) enable every tool in ``knownTools``.
public struct ToolAllowlist: Codable, Sendable, Equatable {

    /// Schema version. Bump when the JSON layout changes so the store
    /// can migrate old blobs forward.
    public let version: Int

    /// Map of tool name → enabled flag. Missing keys are treated as
    /// enabled (see ``isEnabled(_:)``).
    public let perToolEnabled: [String: Bool]

    /// Wall-clock timestamp of the last mutation. Surfaced in audit
    /// logs and to help Settings show "last changed" metadata.
    public let updatedAt: Date

    /// Current schema version for newly written allowlists.
    public static let currentVersion: Int = 1

    /// Canonical list of tools the agent may invoke on iOS. Matches
    /// spec §7.2 (12 entries — `manage_notes.read/create/update/delete`
    /// collapse into a single `manage_notes` toggle for the UI; the
    /// broker's tier resolver continues to split them by sub-action).
    public static let knownTools: [String] = [
        "search_files",
        "read_document",
        "browse_web",
        "read_screen",
        "apply_ops",
        "open_item",
        "create_dir",
        "gen_image",
        "manage_notes",
        "metadata",
        "plan_ops",
        "planner"
    ]

    /// Default allowlist — every known tool enabled.
    public static let `default`: ToolAllowlist = {
        var map: [String: Bool] = [:]
        for tool in knownTools {
            map[tool] = true
        }
        return ToolAllowlist(
            version: currentVersion,
            perToolEnabled: map,
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }()

    /// Designated init. Stores fields verbatim — use ``default`` +
    /// ``setEnabled(_:_:)`` when constructing a new live allowlist.
    public init(
        version: Int = currentVersion,
        perToolEnabled: [String: Bool],
        updatedAt: Date
    ) {
        self.version = version
        self.perToolEnabled = perToolEnabled
        self.updatedAt = updatedAt
    }

    /// Is `tool` currently allowed?
    ///
    /// Unknown tools return `true` — the broker is the enforcement
    /// point; the allowlist only blocks tools the user has explicitly
    /// disabled.
    public func isEnabled(_ tool: String) -> Bool {
        perToolEnabled[tool] ?? true
    }

    /// Return a new allowlist with `tool` set to `enabled`. The
    /// `updatedAt` timestamp is refreshed.
    public func setEnabled(
        _ tool: String,
        _ enabled: Bool,
        now: Date = Date()
    ) -> ToolAllowlist {
        var next = perToolEnabled
        next[tool] = enabled
        return ToolAllowlist(
            version: version,
            perToolEnabled: next,
            updatedAt: now
        )
    }
}
