# 07. Faster execution — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Reduce planning overhead without changing the selected model or its thinking settings.

**Architecture:** Allow bounded short action sequences with semantic targets and per-step expectations. Resolve each step against fresh state; run the existing validation, guard, audit and stop checks for every action. Discard the remaining sequence on mismatch, guard boundary, owner input or unknown outcome. Add condition-based waits and avoid unnecessary extra reasoning calls during deterministic observations. Instrument timings without recording content. Preserve capture privacy and fresh prechecks.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 7 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/computer_use/action_plan.py`
- `agent_host/computer_use/actions.py`
- `agent_host/computer_use/reasoner.py`
- `agent_host/computer_use/live_session.py`

## Implementation sequence

1. Expose sequence for 2–5 navigation/read actions with semantic selectors and an expectation after every step. The provider schema describes nested arguments explicitly.
2. Execute queued steps through the existing validator, scope, guard, audit and native precheck. Stop before any approval boundary; discard remaining steps on failed expectations, owner control or changed surfaces.
3. Use observe to wait for UI conditions without repeated planning calls. Count actual model calls and planning time in content-free session telemetry; preserve the owner-selected model and thinking settings.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Fewer model calls for a valid routine; sequence halts on changed target, risky step, pause/takeover/steering, failure and unknown outcome. Batch cannot contain hidden shell/purchase/credential operations or reuse stale IDs.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Fewer model calls for a valid routine; sequence halts on changed target, risky step, pause/takeover/steering, failure and unknown outcome. Batch cannot contain hidden shell/purchase/credential operations or reuse stale IDs.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

Long-task feature tests cover two actions per planning call, malformed routines, guard boundaries, failed expectations, pause and steering. See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

This reduces planning calls for eligible routines. No live latency benchmark was run; arbitrary writes, submit keys and shell commands cannot be batched.

