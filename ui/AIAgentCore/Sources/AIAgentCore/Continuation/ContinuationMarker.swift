//
//  ContinuationMarker.swift
//  AIAgentCore — Continuation module (Wave 1 Agent D)
//
//  The on-disk payload written to the App Group container at T=8s when
//  `SiriAgentEngine` escalates from the Siri extension to the main app.
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §4.3 step 1 ("Capture current context") and §4.4 ("Main-app
//  reception").
//
//  Everything the main app needs to reconstruct the in-flight session
//  lives in this struct.  It MUST stay pure-data, `Codable`, and
//  `Sendable` so it can be written from the extension process and read
//  from the main app process without shared runtime types.
//
//  Cross-agent coupling notes
//  --------------------------
//  * Uses ``ChatMessageSerialized`` / ``ToolCallRecordSerialized``
//    (defined below) rather than the Progress module's ``ChatMessage``
//    / ``ToolCallRecord` so the on-disk format survives future schema
//    changes in the richer runtime types.
//  * Grant identity is referenced by UUID only — the Security module's
//    `Grant` value itself is re-read from `GrantStore` on the main-app
//    side.  Keeps this payload small and forward-compatible with grant
//    schema changes.
//

import Foundation

// MARK: - Serialised supporting types

/// A chat message serialised for cross-process transport.
///
/// Mirrors the fields the continuation path needs from the Progress
/// module's ``ChatMessage`` while staying independent of it.  We use
/// plain `String` for the role (rather than an enum) so future roles
/// — e.g. `"tool"` — can be added without breaking forward
/// compatibility with already-persisted markers.
public struct ChatMessageSerialized: Codable, Sendable, Hashable {
    /// Role of the message author.  Canonical values are `"user"`,
    /// `"assistant"`, and `"system"`; additional values may appear in
    /// future schema revisions.
    public let role: String
    /// Full message text.  No redaction is applied here — that's the
    /// writer's responsibility.
    public let content: String
    /// Wall-clock time at which the message was first recorded.
    public let timestamp: Date

    /// Memberwise initialiser.
    ///
    /// - Parameters:
    ///   - role: Author role (`"user"`, `"assistant"`, `"system"`, …).
    ///   - content: Message body.
    ///   - timestamp: Wall-clock capture time.
    public init(role: String, content: String, timestamp: Date) {
        self.role = role
        self.content = content
        self.timestamp = timestamp
    }
}

/// A completed (or in-flight) tool invocation serialised for
/// cross-process transport.
///
/// `resultJSON` and `completedAt` are `nil` when the tool call is still
/// in flight at the moment of capture — the main app re-runs the call
/// with the captured args in that case.
public struct ToolCallRecordSerialized: Codable, Sendable, Hashable {
    /// Tool identifier (e.g. `"search_files"`).
    public let toolName: String
    /// JSON-encoded arguments passed to the tool.
    ///
    /// Stored as a `String` (not `Data` or `[String: AnyCodable]`) so
    /// the payload is both human-auditable and stable across Swift
    /// JSON encoder versions.  An empty JSON object `"{}"` is valid.
    public let argsJSON: String
    /// JSON-encoded tool result, or `nil` if the tool was still
    /// executing at capture time.
    public let resultJSON: String?
    /// Completion time, or `nil` if the tool was still executing at
    /// capture time.
    public let completedAt: Date?

    /// Memberwise initialiser.
    public init(
        toolName: String,
        argsJSON: String,
        resultJSON: String? = nil,
        completedAt: Date? = nil
    ) {
        self.toolName = toolName
        self.argsJSON = argsJSON
        self.resultJSON = resultJSON
        self.completedAt = completedAt
    }

    /// `true` when the tool call finished before capture (both
    /// ``resultJSON`` and ``completedAt`` are non-`nil`).
    public var isComplete: Bool {
        resultJSON != nil && completedAt != nil
    }
}

// MARK: - ContinuationMarker

/// Self-contained snapshot of a Siri session, persisted to the App
/// Group container when the extension escalates to the main app at
/// T=8s (see spec §4.3).
///
/// The main app reads this marker in
/// `HandoffCoordinator.resume(markerID:)` (Wave 2) to rehydrate a
/// fresh `SiriAgentEngine` and resume the streaming Gemini request
/// from the captured point.
///
/// The ``id`` is cross-referenced via the silent notification's
/// `userInfo["continuation_marker_id"]` payload, so the main app can
/// look up the correct marker even if multiple handoffs race.
public struct ContinuationMarker: Codable, Identifiable, Sendable, Hashable {

    // MARK: Identity

    /// Stable identifier for this marker.
    ///
    /// Used as the notification payload's
    /// `continuation_marker_id` and as the App Group filename
    /// discriminator.  Generate a fresh `UUID()` per escalation — do
    /// not reuse across handoffs.
    public let id: UUID

    /// Identifier of the session being continued.  The main app uses
    /// this to locate the matching `ProgressStore.sessions[sessionID]`
    /// entry so Live Activity observers keep rendering the same
    /// stream.
    public let sessionID: UUID

    // MARK: Captured state

    /// Conversation history at the moment of capture, oldest first.
    /// An empty array is legal (first-turn escalations).
    public let capturedHistory: [ChatMessageSerialized]

    /// Tool calls that had been issued on this session before the
    /// escalation.  Entries for in-flight calls carry `nil` result /
    /// completion fields.
    public let toolResultsSoFar: [ToolCallRecordSerialized]

    /// The original query text that started the session — shown in
    /// the Live Activity header and used by the resume prompt to
    /// remind the LLM of the user's intent.
    public let originalQuery: String

    /// Accumulated assistant response text (concatenated `textDelta`
    /// payloads) at the point of capture.  May be empty if the LLM
    /// hadn't begun streaming yet.
    public let partialResponseText: String

    /// IDs of grants that were active on this session at capture time.
    /// The main app re-reads them from `GrantStore` rather than
    /// serialising grant bodies inline — keeps the payload small and
    /// forward-compatible with grant schema changes.
    public let grantsActiveIDs: [UUID]

    /// Wall-clock time at which the marker was written.  Used by the
    /// stale-marker sweeper (`HandoffCoordinator.checkStaleMarkers`,
    /// §4.8) to archive handoffs where the main app never woke.
    public let capturedAt: Date

    // MARK: Init

    /// Memberwise initialiser.
    ///
    /// - Parameters:
    ///   - id: Marker identifier.  Defaults to a fresh `UUID()` — pass
    ///     an explicit value only when deserialising or in tests.
    ///   - sessionID: The session being continued.
    ///   - originalQuery: The text that kicked off the session.
    ///   - capturedHistory: Conversation history at capture time.
    ///   - toolResultsSoFar: Tool calls issued so far on the session.
    ///   - partialResponseText: Accumulated assistant text deltas.
    ///   - grantsActiveIDs: Active-grant IDs at capture time.
    ///   - capturedAt: Wall-clock capture time.
    public init(
        id: UUID = UUID(),
        sessionID: UUID,
        originalQuery: String,
        capturedHistory: [ChatMessageSerialized] = [],
        toolResultsSoFar: [ToolCallRecordSerialized] = [],
        partialResponseText: String = "",
        grantsActiveIDs: [UUID] = [],
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.sessionID = sessionID
        self.originalQuery = originalQuery
        self.capturedHistory = capturedHistory
        self.toolResultsSoFar = toolResultsSoFar
        self.partialResponseText = partialResponseText
        self.grantsActiveIDs = grantsActiveIDs
        self.capturedAt = capturedAt
    }
}
