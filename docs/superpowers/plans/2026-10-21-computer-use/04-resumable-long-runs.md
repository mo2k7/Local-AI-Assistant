# 04. Resumable long runs — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Support configurable long runs and recovery from interruption without replaying uncertain actions.

**Architecture:** Add validated host-controlled active-time and model-call budgets. Save versioned encrypted checkpoints of the task notebook and execution state using a contract port and adapter wired at composition. Never save live element handles, screenshots, credentials, raw shell commands or approval grants. Before a side effect record an in-flight marker; after verification clear it. Resume needs a fresh task approval and screen, preserves denials and reports uncertain prior outcomes without replay. Budget exhaustion saves progress and returns an actionable checkpoint reference.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 4 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/contracts/ports/computer_checkpoints.py`
- `agent_host/adapters/computer_checkpoints.py`
- `agent_host/computer_use/types.py`
- `agent_host/computer_use/live_session.py`
- `agent_host/core/handlers/infrastructure.py`
- `agent_host/main.py`

## Implementation sequence

1. Add the ComputerCheckpoints contract port and AES-GCM adapter, using a purpose-derived key, private directory/files, no-follow opens and atomic fsync/replace writes.
2. Wire storage at composition and opt in only via the approved save_progress request. Persist notebook, scope, hashed denials and point tolerance; record in-flight state before dispatch, including Undo.
3. Resume only under fresh approval of the same task/scope. Restore no grants, screenshots, commands or handles; refuse uncertain replay. Return a checkpoint reference at budget exhaustion.
4. Use host-only budgets: live defaults of 3600 active seconds and 2000 model calls, no default step cap. Resume expires after seven days, with bounded expired-file removal on subsequent store access.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Encrypted round trip, corruption, schema mismatch, atomic interrupted writes, cross-task isolation, expired state, budget expiry, restart resume and unknown outcome. Test keys only, never production Keychain.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Encrypted round trip, corruption, schema mismatch, atomic interrupted writes, cross-task isolation, expired state, budget expiry, restart resume and unknown outcome. Test keys only, never production Keychain.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

test_cu_checkpoints.py (11 cases), test_cu_review_regressions.py and scope/task-approval checks; test keys and temporary directories only. See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

Resume deliberately refuses an action whose outcome is unknown. Expiry is not a background deletion service. No production Keychain or actual process restart was exercised; lifecycle behavior uses the real session with fake IO.

