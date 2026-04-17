//
//  CapturedToolContext.swift
//  AIAgentCore — Continuation module (Wave 1 Agent D)
//
//  Snapshot written by ``PermissionBroker`` the moment a
//  `.folder`-scoped tool call is blocked awaiting user approval.  The
//  main app (or a fresh extension invocation) reads it to resume the
//  exact same tool call with identical args once a satisfying grant
//  arrives.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §6.4 ("Auto-resume — CapturedToolContext + ResumeAgentTask").
//
//  Shares ``ChatMessageSerialized`` / ``ToolCallRecordSerialized`` with
//  ``ContinuationMarker``; see that file for the rationale behind
//  those wire types.
//

import Foundation

/// Snapshot of an in-flight session at the moment a permission-gated
/// tool call was blocked, suitable for cross-process resume after the
/// user grants the requested permission.
///
/// Written to the App Group container by ``PermissionBroker`` when
/// `.folder` tier attestation fires; read by `ResumeAgentTask.resume`
/// once a satisfying ``Grant`` is created (typically via the
/// `IntentFile` picker in `GrantFolderAccessIntent`).
///
/// Scope vs. ``ContinuationMarker``
/// --------------------------------
/// ``ContinuationMarker`` captures a *whole session* for time-budget
/// escalation (§4).  ``CapturedToolContext`` captures a *single
/// blocked tool call* for permission-gated auto-resume (§6).  They
/// deliberately share the serialised history / tool-record types so
/// that ``ResumeAgentTask`` and ``HandoffCoordinator`` can share
/// rehydration code.
public struct CapturedToolContext: Codable, Identifiable, Sendable, Hashable {

    // MARK: Identity

    /// Stable identifier for this captured context.  Used as the App
    /// Group filename discriminator and cross-referenced by
    /// ``reasonRequestedID`` so the resume path can verify it is
    /// satisfying the correct prompt.
    public let id: UUID

    /// Identifier of the session whose tool call was blocked.
    public let sessionID: UUID

    // MARK: Blocked tool call

    /// Name of the tool that was blocked (e.g. `"search_files"`).  The
    /// resume path re-invokes the tool with the same name.
    public let blockedToolName: String

    /// JSON-encoded args of the blocked call, ready to be replayed
    /// verbatim.  An empty object `"{}"` is legal for zero-arg tools.
    public let blockedToolArgsJSON: String

    // MARK: Captured state

    /// Conversation history at the moment of the block, oldest first.
    public let historyAtBlock: [ChatMessageSerialized]

    /// Tool calls that had completed (or were in flight) on this
    /// session before the block.
    public let toolsCalledSoFar: [ToolCallRecordSerialized]

    /// IDs of grants held on the session at block time.  The resume
    /// path adds the newly issued grant and re-runs the blocked call.
    public let grantsHeldIDs: [UUID]

    /// Accumulated assistant text deltas emitted before the block.
    /// May be empty.
    public let partialResponseText: String

    /// Wall-clock time at which the block was recorded.
    public let capturedAt: Date

    // MARK: Permission cross-reference

    /// Identifier of the `PermissionReason` that triggered the block.
    ///
    /// The resume path uses this to confirm the new grant satisfies
    /// the *same* prompt — protects against the user granting a
    /// different folder and the engine accidentally resuming anyway.
    public let reasonRequestedID: UUID

    // MARK: Init

    /// Memberwise initialiser.
    ///
    /// - Parameters:
    ///   - id: Context identifier.  Defaults to a fresh `UUID()` — pass
    ///     explicitly only when deserialising or in tests.
    ///   - sessionID: Session whose tool call is blocked.
    ///   - blockedToolName: Identifier of the blocked tool.
    ///   - blockedToolArgsJSON: JSON-encoded args of the blocked call.
    ///   - historyAtBlock: Conversation history at block time.
    ///   - toolsCalledSoFar: Tool calls issued so far on the session.
    ///   - grantsHeldIDs: Active-grant IDs at block time.
    ///   - partialResponseText: Accumulated assistant text deltas.
    ///   - capturedAt: Wall-clock block time.
    ///   - reasonRequestedID: Identifier of the `PermissionReason`
    ///     that triggered the block.
    public init(
        id: UUID = UUID(),
        sessionID: UUID,
        blockedToolName: String,
        blockedToolArgsJSON: String,
        historyAtBlock: [ChatMessageSerialized] = [],
        toolsCalledSoFar: [ToolCallRecordSerialized] = [],
        grantsHeldIDs: [UUID] = [],
        partialResponseText: String = "",
        capturedAt: Date = Date(),
        reasonRequestedID: UUID
    ) {
        self.id = id
        self.sessionID = sessionID
        self.blockedToolName = blockedToolName
        self.blockedToolArgsJSON = blockedToolArgsJSON
        self.historyAtBlock = historyAtBlock
        self.toolsCalledSoFar = toolsCalledSoFar
        self.grantsHeldIDs = grantsHeldIDs
        self.partialResponseText = partialResponseText
        self.capturedAt = capturedAt
        self.reasonRequestedID = reasonRequestedID
    }
}
