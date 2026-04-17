//
//  PartialState.swift
//  AIAgentCore — Errors module (Wave 1 Agent C)
//
//  Snapshot of the agent's in-flight state captured at the moment an
//  error is raised.  Used by ``ErrorComposer`` to prepend useful
//  partial-progress context to the user-facing dialog, and by
//  ``AgentError/siriCeilingReached(partialState:)`` to survive the
//  Siri 12-second ceiling into the continuation path.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §10.2 (partial-state augmentation) and §4.3 (continuation marker).
//

import Foundation

/// A snapshot of the agent's in-flight state at the moment an error is
/// raised.
///
/// Carried inside ``AgentError/siriCeilingReached(partialState:)`` and
/// passed separately to ``ErrorComposer/dialog(for:partial:)`` to
/// augment transient-error dialogs with the work already accomplished.
///
/// The struct is deliberately narrow — it only contains values that are
/// safe to show to the user (redacted LLM text, completed tool summary).
/// No raw tool output, no file paths, no sensitive content.
public struct PartialState: Codable, Sendable, Equatable {

    /// Accumulated assistant text deltas emitted before the error.
    ///
    /// Concatenation of every ``AgentEvent/textDelta(_:)`` payload
    /// observed on the session up to the point of failure.  Empty string
    /// when the LLM hadn't streamed anything yet.
    public let responseText: String

    /// Name of the tool that was executing when the error was raised, if
    /// any.  `nil` means the error did not arise from a tool call (e.g.
    /// network / auth / LLM refusal before any tool ran).
    public let activeToolName: String?

    /// Last human-readable status line from the active tool (mirrors the
    /// `humanStatus` field of ``ToolProgress``).  `nil` when
    /// ``activeToolName`` is `nil` or the tool emitted no status yet.
    public let activeToolSummary: String?

    /// Count of completed tool calls (`toolEnd` events) observed on this
    /// session before the error.
    public let toolResultsCollected: Int

    /// Short summary of the most recently completed action, suitable for
    /// inclusion in a user-facing dialog.  Example:
    /// `"Found 3 candidate files"`.  `nil` means no tool has produced a
    /// user-visible result yet.
    public let lastCompletedAction: String?

    /// Memberwise initialiser.
    ///
    /// - Parameters:
    ///   - responseText: Accumulated assistant text before the error.
    ///   - activeToolName: Tool running at error time, if any.
    ///   - activeToolSummary: Last status line from the active tool.
    ///   - toolResultsCollected: Count of completed tool calls.
    ///   - lastCompletedAction: Summary of the last completed action.
    public init(
        responseText: String = "",
        activeToolName: String? = nil,
        activeToolSummary: String? = nil,
        toolResultsCollected: Int = 0,
        lastCompletedAction: String? = nil
    ) {
        self.responseText = responseText
        self.activeToolName = activeToolName
        self.activeToolSummary = activeToolSummary
        self.toolResultsCollected = toolResultsCollected
        self.lastCompletedAction = lastCompletedAction
    }

    /// `true` when this partial state carries something worth surfacing
    /// to the user.  Used by ``ErrorComposer`` to decide whether to
    /// prepend partial-progress context to the dialog.
    ///
    /// The rule is intentionally loose: a non-empty ``responseText``
    /// *or* a non-`nil` ``lastCompletedAction`` is enough.  Active-tool
    /// metadata on its own is not useful context — the user only cares
    /// about concluded work.
    public var hasUsefulContent: Bool {
        !responseText.isEmpty || lastCompletedAction != nil
    }

    /// Convenience empty value — no progress captured.
    public static let empty = PartialState()
}
