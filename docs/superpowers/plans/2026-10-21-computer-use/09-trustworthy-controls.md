# 09. Trustworthy controls — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Keep approvals understandable, owner control reliable and private content protected.

**Architecture:** Use evidence-based approval copy: pending proposed action, reason and exact target; never describe a heuristic as a completed purchase. Keep simple Deny/Allow once/Allow for this task choices, genuine owner input and authentication. Preserve cursor visibility, control-bar avoidance and reliable handback. Surface progress, current milestone and checkpoint state without dumping internal implementation. Treat screen/document text as untrusted, keep secrets out of notes/checkpoints/logs, and test Stop/cancellation across new operations.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 9 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/computer_use/guard.py`
- `agent_host/computer_use/live_session.py`
- `ui/AIAgentUI/Views/ComputerUse/Live/GuardCardView.swift`
- `ui/AIAgentUI/Views/ComputerUse/Live/LiveOverlayModel.swift`
- `ui/AIAgentUI/Services/ComputerUse/LiveSessionGlue.swift`

## Implementation sequence

1. Add unknown-effect approvals with no Allow for task and required owner authentication. Describe purchase prompts as proposed actions that have not run.
2. Keep the existing simple buttons, genuine-input tokens, cancellation, quiet handback, cursor marker/trail and moving control bar. Apply the same stop/generation protections to the new operations.
3. Block recognized secrets from persistent findings/checkpoints and withhold sensitive document chunks from model context. Preserve secure-field redaction and content-minimizing audit behavior.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Accurate warning text, no success before verification, prompt injection through document/page/notes, secret redaction, Stop during batch/read/checkpoint, stale approvals and takeover/resume. Native tests must never post real input.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Accurate warning text, no success before verification, prompt injection through document/page/notes, secret redaction, Stop during batch/read/checkpoint, stale approvals and takeover/resume. Native tests must never post real input.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

Guard and IPC tests; native overlay, guard-card geometry, control-bar placement and handback suites; privacy and stop-during-checkpoint regressions. See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

Secret-pattern detection is not comprehensive DLP. Real HID acceptance, Touch ID and macOS permission behavior were not exercised; the app remains unlaunched.

