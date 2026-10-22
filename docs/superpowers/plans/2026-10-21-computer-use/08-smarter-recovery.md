# 08. Smarter recovery — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Recover from transient failures while verifying intended effects and avoiding duplicate side effects.

**Architecture:** Track semantic attempts and expected outcomes by target/action, distinguish no effect from unknown outcome, and provide the planner bounded recovery guidance. Verify text, navigation and state expectations explicitly. Recognize cycles across multiple states and repeated failures despite incidental animation. Never retry ambiguous mutations or denied actions. Preserve a recovery checkpoint and return precise remaining work when bounded recovery is exhausted.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 8 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/computer_use/recovery.py`
- `agent_host/computer_use/governor.py`
- `agent_host/computer_use/live_session.py`
- `agent_host/computer_use/task_memory.py`

## Implementation sequence

1. Track failures by semantic action identity instead of incidental element IDs. Detect repeated state cycles while recognizing forward document chunks as real progress.
2. Limit automatic no-effect retries to trusted native tab selection. Unknown mutation results block further mutations, Undo, successful completion and automatic checkpoint replay.
3. Require fresh final perception; exact verification needs literal visible evidence, otherwise visual verification requires a screenshot and unchanged planned state. Report unfinished plan steps and remaining uncertainty.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Loading, stale focus, A-B-A cycles, changing element IDs, model waits, successful progress, duplicate submission prevention and owner interruption. Completion requires current evidence and no unfinished requirements.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Loading, stale focus, A-B-A cycles, changing element IDs, model waits, successful progress, duplicate submission prevention and owner interruption. Completion requires current evidence and no unfinished requirements.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

Recovery/long-task tests, eight-chunk and repeated-chunk regressions, existing session/governor and unknown-outcome checks. See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

A visual completion check remains weaker than an exact quote or a native edit readback. The later evidence-backed completion receipt is item 22.

