# AIAgentCore

Shared Swift package for the iOS Siri integration. Linked by both the main `AIAgentUI` app and the `AIAgentIntents.appex` App Intents Extension target.

See the canonical design spec at `docs/superpowers/specs/2026-04-16-siri-intents-design.md` for architecture and invariants.

## Module layout

| Folder | Purpose | Key types |
|--------|---------|-----------|
| `Progress/` | Live streaming progress store | `ProgressStore`, `AgentEvent`, `SiriSession` |
| `Security/` | Permission attestation | `PermissionBroker`, `PermissionReason`, `GrantStore`, `TierResolver` |
| `Errors/` | Canonical error taxonomy | `AgentError`, `ErrorComposer`, `DispositionRouter` |
| `Continuation/` | Extension→main-app handoff | `HandoffCoordinator`, `ContinuationMarker`, `CapturedToolContext` |
| `LiveActivity/` | ActivityKit attributes | `AgentActivityAttributes` |
| `Intents/` | Intent-side helpers | `IntentCopy`, `ResumeAgentTask`, `CancelAgentTaskIntent` |
| `Services/` | iOS runtime services (moved from `ui/AIAgentUI/Services/iOS/`) | `SiriAgentEngine`, `IOSToolExecutor`, `IOSGeminiService` |
| `AppGroup/` | Primitive App Group storage | `AppGroupStorage` (primitives only) |

## Invariants (excerpted from spec §D)

1. All tools callable from Siri; destructive/permission-gated tools require LLM-stated reason.
2. Session state lives in `ProgressStore`, keyed by `sessionID`.
3. `ProgressStore` is the single substrate for Siri snippet + Live Activity.
4. Extension target is non-negotiable (cold-start budget).
5. No magic phrases — Apple Intelligence schemas + natural-language delegation.
6. Schema intents always delegate to `SiriAgentEngine.submitQuery()`.
7. Snippet copy is action-oriented, not technical.
8. Background primitive is ActivityKit + `beginBackgroundTask` + silent `UNNotification`.
9. All 8 existing intent names preserved.
10. `SiriAgentEngine` is process-agnostic; state migration via ProgressStore.

## Status

Phase 1 scaffolding in progress. Modules implemented by parallel subagents per the spec's §C file manifest. See commit history for module arrival order.
