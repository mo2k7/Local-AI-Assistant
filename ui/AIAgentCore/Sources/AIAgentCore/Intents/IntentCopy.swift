// IntentCopy.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §2.5, §2.8,
// §7.7 and §10.2.
//
// This file is the single source of truth for user-facing natural language
// strings rendered in Siri snippets, permission cards and error dialogs.
// Scattered string literals in Siri-adjacent views are a bug (enforced by
// SwiftLint); always route through `IntentCopy`.
//
// Cross-module note (Wave 1, Agent E):
// The file deliberately uses a *primitive-friendly* API. Callers pass
// tool names, tier identifiers and event-kind strings rather than typed
// enums from sibling modules (Progress, Errors, Security). Downstream
// integrations (Engine, Intents) wrap these helpers with typed shims.

import Foundation

// MARK: - Supporting types (local stand-ins)

/// The kind of `AgentEvent` that drives a header update.
///
/// This mirrors the 10-case taxonomy defined in `AgentEvent` (Progress module,
/// spec §3.3) but is intentionally decoupled: we accept the case *name* as a
/// primitive so this module does not take a dependency on the Progress
/// module's concrete type. Upstream callers map `AgentEvent` → `EventHeaderKind`.
public enum EventHeaderKind: String, Sendable, CaseIterable {
    /// `.routed` — Apple Intelligence has parsed the query into a schema.
    case routed
    /// `.thinking` — LLM is composing a plan.
    case thinking
    /// `.toolStart` — a tool is about to run.
    case toolStart
    /// `.toolProgress` — in-progress subtitle update (no header change).
    case toolProgress
    /// `.toolEnd` — a tool finished successfully.
    case toolEnd
    /// `.textDelta` — accumulated LLM text (body only, no header change).
    case textDelta
    /// `.permissionNeeded` — a permission card is being shown.
    case permissionNeeded
    /// `.error` — the agent surfaced an error.
    case error
    /// `.complete` — the session finished.
    case complete
    /// `.cancelled` — the user cancelled.
    case cancelled
}

/// The category of `AgentError` that drives dialog phrasing (see §10.1).
///
/// Same primitive-friendly rationale as `EventHeaderKind`: this is a plain
/// `String` alias so we never import the Errors module here.
public typealias ErrorCategoryString = String

/// Security tier as a raw string identifier (`"t0"` through `"t4"`).
///
/// Mirrors the Security module's `SecurityTier` without importing it.
public typealias SecurityTierString = String

/// A fine-grained key identifying which phrasing variant to use when the same
/// error category has multiple user-facing forms.
///
/// Kept as a distinct enum so call sites are self-documenting and we can
/// extend phrasing without touching the category → case mapping.
public enum ErrorVariantKey: String, Sendable, CaseIterable {
    /// Network is unreachable.
    case networkUnreachable
    /// The AI service quota has been exhausted.
    case apiQuotaExceeded
    /// No API key is configured.
    case apiKeyMissing
    /// API key was rejected by the service.
    case apiAuthFailed
    /// LLM refused to answer.
    case llmRefused
    /// A tool raised an internal error.
    case toolInternalError
    /// A tool timed out.
    case toolTimeout
    /// Permission was denied by the user.
    case permissionDenied
    /// A caller attempted to bypass the permission broker.
    case permissionBypassAttempt
    /// Siri's 30 s ceiling was reached.
    case siriCeilingReached
    /// Extension → main app handoff failed.
    case handoffFailed
    /// User cancelled the operation.
    case userCancelled
}

// MARK: - IntentCopy

/// Centralised natural-language mapping for all user-facing strings produced
/// by the Siri intent pipeline.
///
/// The enum has no cases and no instance; it is a namespace for pure,
/// deterministic functions. Every mapping is verbatim from the design spec —
/// if you change a string here, update the corresponding section of
/// `docs/superpowers/specs/2026-04-16-siri-intents-design.md`.
public enum IntentCopy {

    // MARK: Snippet header (§2.5)

    /// Maps an event kind (plus optional tool name and sub-action) to the
    /// snippet *header* — the single line of action language shown above the
    /// live body text.
    ///
    /// - Parameters:
    ///   - toolName: Tool identifier (e.g. `"search_files"`) when the event is
    ///     `.toolStart` / `.toolEnd`. Ignored for other events.
    ///   - eventKind: Which `AgentEvent` case is being rendered.
    ///   - subAction: For tools that have sub-verbs (notably
    ///     `manage_notes`: `"create"`, `"update"`, `"delete"`).
    /// - Returns: A natural, action-oriented string. Events that deliberately
    ///   do not update the header (e.g. `.textDelta`, `.toolProgress`,
    ///   `.complete`) return an empty string.
    public static func header(
        toolName: String? = nil,
        eventKind: EventHeaderKind,
        subAction: String? = nil
    ) -> String {
        switch eventKind {
        case .routed:
            return "Understanding your request…"
        case .thinking:
            return "Thinking…"
        case .toolStart:
            return headerForToolStart(toolName: toolName, subAction: subAction)
        case .toolEnd:
            return "Done."
        case .textDelta:
            return "" // body text only; header unchanged
        case .permissionNeeded:
            return "Permission needed"
        case .error:
            return "Something went wrong"
        case .complete:
            return "" // header clears on complete
        case .cancelled:
            return "Stopped"
        case .toolProgress:
            return "" // subtitle-only update
        }
    }

    /// Header for `.toolStart` events, split out for readability.
    ///
    /// - Note: `manage_notes` branches on `subAction`; an unknown sub-action
    ///   falls back to the generic "Working with your notes…".
    private static func headerForToolStart(toolName: String?, subAction: String?) -> String {
        switch toolName {
        case "search_files":
            return "Searching your files…"
        case "read_document":
            return "Reading your document…"
        case "browse_web":
            return "Looking up the web…"
        case "manage_notes":
            switch subAction {
            case "create":
                return "Writing a note…"
            case "update":
                return "Updating your note…"
            case "delete":
                return "Removing your note…"
            default:
                return "Working with your notes…"
            }
        case "apply_ops":
            return "Applying changes…"
        case "gen_image":
            return "Generating an image…"
        case "create_dir":
            return "Creating a folder…"
        case "open_item":
            return "Opening…"
        case "read_screen":
            return "Reading the screen…"
        case "metadata":
            return "Checking file details…"
        case "plan_ops", "planner":
            return "Planning…"
        default:
            return "Working…"
        }
    }

    // MARK: Action verb for error composition (§10.2)

    /// Maps a tool identifier to the gerund verb phrase used in error
    /// messages of the form "Something went wrong while `<verb>`".
    ///
    /// - Parameter tool: Tool identifier (matching the registry name).
    /// - Returns: Gerund phrase suitable for sentence interpolation.
    ///   Falls back to "working on that" for unknown tools.
    public static func actionVerb(tool: String) -> String {
        switch tool {
        case "search_files":   return "searching your files"
        case "read_document":  return "reading your document"
        case "browse_web":     return "browsing the web"
        case "manage_notes":   return "working with your notes"
        case "apply_ops":      return "applying changes"
        case "gen_image":      return "generating the image"
        case "create_dir":     return "creating the folder"
        case "open_item":      return "opening"
        case "read_screen":    return "reading the screen"
        case "metadata":       return "checking file details"
        case "plan_ops",
             "planner":        return "planning"
        default:               return "working on that"
        }
    }

    // MARK: Permission card action button (§7.7)

    /// Maps a tool + tier + LLM-authored action to the card's action-verb
    /// button text, optionally augmenting with an item count for bulk
    /// destructive operations (e.g. "Delete 3 files").
    ///
    /// - Parameters:
    ///   - tool: Tool identifier (e.g. `"apply_ops"`).
    ///   - action: The verb authored by the LLM in `PermissionReason.action`.
    ///   - tier: Raw tier string (`"t0"` … `"t4"`).
    ///   - itemCount: Optional count used by bulk-destructive tooling
    ///     (`apply_ops`). Only applied when `count > 1`.
    /// - Returns: The button label, or the empty string when no button should
    ///   be rendered (T0 auto, T1 notice-only banner, `gen_image` T1).
    public static func actionButton(
        tool: String,
        action: String,
        tier: SecurityTierString,
        itemCount: Int? = nil
    ) -> String {
        // T0 never renders a button; T1 uses a non-blocking banner — see §5.2.
        guard tier != "t0" && tier != "t1" else { return "" }

        switch tool {
        case "apply_ops":
            if let count = itemCount, count > 1 {
                let verb = action.isEmpty ? "Apply" : action
                return "\(verb) \(count) files"
            }
            return action.isEmpty ? "Apply" : action
        case "manage_notes":
            return action.isEmpty ? "Continue" : action
        case "open_item":
            return "Open"
        case "read_screen":
            return "Capture screen"
        case "browse_web":
            return "Visit site"
        case "gen_image":
            return "" // T1 banner only, no button (spec §7.7)
        default:
            return action.isEmpty ? "Allow" : action
        }
    }

    // MARK: Error dialog (§10.2)

    /// Composes the user-facing dialog string for an error category.
    ///
    /// This is the primitive-friendly counterpart to
    /// `ErrorComposer.dialog(for:partial:)` (Agent C's Errors module). The
    /// Errors module wraps this with typed `AgentError` variants and partial
    /// state augmentation; this function only maps the *category* to a
    /// baseline phrase.
    ///
    /// - Parameters:
    ///   - errorCategory: Logical category (e.g. `"tool"`, `"network"`). Not
    ///     currently used for switching — kept for forward-compatibility so
    ///     callers don't need to refactor call sites when new variants land.
    ///   - variant: Which specific error variant to phrase.
    ///   - toolName: Tool name, required for `toolInternalError` / `toolTimeout`.
    /// - Returns: Baseline dialog text. `permissionBypassAttempt` returns the
    ///   empty string (never shown to the user).
    public static func errorDialog(
        errorCategory: ErrorCategoryString = "",
        variant: ErrorVariantKey,
        toolName: String? = nil
    ) -> String {
        _ = errorCategory // reserved for future disambiguation; see §10.2 note.
        switch variant {
        case .networkUnreachable:
            return "I can't reach the network right now. Want to try again?"
        case .apiQuotaExceeded:
            return "The AI service hit its limit. Check your API settings."
        case .apiKeyMissing:
            return "Open AI Agent and add your Gemini API key."
        case .apiAuthFailed:
            return "AI service rejected the key. Check the app's settings."
        case .llmRefused:
            return "I can't help with that request."
        case .toolInternalError:
            let verb = actionVerb(tool: toolName ?? "")
            return "Something went wrong while \(verb). The app has the details."
        case .toolTimeout:
            let verb = actionVerb(tool: toolName ?? "")
            return "That \(verb) took too long. Want me to try a quicker version?"
        case .permissionDenied:
            return "Okay, skipping that. I'll try without."
        case .permissionBypassAttempt:
            return "" // policy violation; never surfaced
        case .siriCeilingReached:
            return "I'm on it — watch the Dynamic Island. I'll let you know when done."
        case .handoffFailed:
            return "I got interrupted — ask me again and I'll pick up."
        case .userCancelled:
            return "Stopped."
        }
    }
}
