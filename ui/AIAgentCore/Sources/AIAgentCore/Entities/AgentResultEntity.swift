//
//  AgentResultEntity.swift
//  AIAgentCore — Entities module (Phase 2 P2.2)
//
//  Base protocol + shared display value type for the four concrete
//  agent-result entities (`SearchResultEntity`, `DocumentEntity`,
//  `NoteEntity`, `WebResultEntity`).  These entities are materialized
//  from a session's recorded tool results (see
//  ``EntityMaterializer``) and cached in ``AgentResultStore`` so Siri
//  can resolve phrases like "show the third one" or
//  "open that file" across invocations.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §A.2 P2.2 and §2.2 row 8 (`ViewDocumentIntent → .files.openFile`),
//  which is the primary consumer.
//
//  `AppEntity` conformance is added in sibling files and gated on
//  `canImport(AppIntents)` so this package still builds on a macOS
//  test host.  The base protocol itself is deliberately framework-
//  neutral and carries only `Identifiable`/`Hashable`/`Sendable`/
//  `Codable` requirements — the pieces every entity needs regardless
//  of which platform's `AppEntity` kernel hosts it.
//

import Foundation

// MARK: - AgentResultDisplay

/// Platform-neutral description of how an ``AgentResultEntity`` is
/// surfaced in UI (snippets, permission cards, Shortcuts list rows).
///
/// Mirrors the shape of `DisplayRepresentation` from App Intents but is
/// plain `Codable` + `Sendable` so it can be serialised into the App
/// Group alongside the entity payload.  `AppEntity`-conforming
/// extensions reproject this value into the framework's native type.
public struct AgentResultDisplay: Codable, Sendable, Equatable, Hashable {
    /// Primary title rendered as the row heading.
    public let title: String
    /// Optional subtitle, typically secondary context (path, URL, …).
    public let subtitle: String?
    /// SF Symbol name for the leading icon.
    public let iconName: String

    /// Create a display description.
    ///
    /// - Parameters:
    ///   - title: Primary row text.
    ///   - subtitle: Optional secondary text.  Defaults to `nil`.
    ///   - iconName: SF Symbol name.  Defaults to `"doc"`.
    public init(title: String, subtitle: String? = nil, iconName: String = "doc") {
        self.title = title
        self.subtitle = subtitle
        self.iconName = iconName
    }
}

// MARK: - AgentResultEntity

/// A typed record produced by an agent tool call that Siri can later
/// reference by natural-language pronoun ("that one", "the third
/// file").  Each entity is:
///
/// - `Identifiable` via a stable `UUID` — assigned at materialization
///   time, retained across process boundaries via
///   ``AgentResultStore``.
/// - `Hashable` with identity derived from the UUID so two
///   projections of the same entity compare equal regardless of
///   transient fields.
/// - `Sendable` + `Codable` so the record survives App Group
///   serialisation and cross-actor transfer.
///
/// Conforming types also add `AppEntity` conformance behind
/// `#if canImport(AppIntents)` and publish a matching `EntityQuery`.
/// The base protocol stays framework-neutral so the package can build
/// on platforms where App Intents is unavailable (e.g. the SwiftPM
/// macOS test host used by CI).
@available(iOS 16.0, macOS 13.0, *)
public protocol AgentResultEntity: Identifiable, Hashable, Sendable, Codable {
    /// Stable identifier — used for cross-process lookup and Siri
    /// pronoun resolution.  Assigned at materialization; never mutated.
    var id: UUID { get }

    /// Platform-neutral projection used to render the entity outside of
    /// an App Intents context.  Concrete entities also provide a
    /// framework-native `DisplayRepresentation` via the conditional
    /// conformance in their source file.
    ///
    /// - Note: Named ``agentDisplay`` rather than `displayRepresentation`
    ///   so it does not collide with the App Intents `AppEntity`
    ///   requirement of the same name, which has a platform-specific
    ///   type (`DisplayRepresentation`) that the base package cannot
    ///   mention without importing App Intents.
    var agentDisplay: AgentResultDisplay { get }

    /// Identifier of the ``SiriSession`` that produced this entity.
    /// Used by ``AgentResultStore/recent(ofType:limit:)`` and by purge
    /// logic that scopes to the active session.
    var sessionID: UUID { get }

    /// Timestamp at which the entity was materialized from its source
    /// tool result.  Drives newest-first ordering in
    /// ``AgentResultStore``.
    var capturedAt: Date { get }
}
