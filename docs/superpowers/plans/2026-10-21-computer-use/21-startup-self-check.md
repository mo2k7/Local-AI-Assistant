# 21. Startup self-check — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Detect readiness failures before starting long work.

**Architecture:** Check IPC connection, permissions, capture availability, selected-model capability and control readiness without posting input. Report a specific actionable failure and retry only the failed probe after owner correction.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 21 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future readiness service`
- `existing permission and IPC ports`

## Implementation sequence

1. Define a read-only readiness result for IPC, screen capture, Accessibility, selected-model capabilities and owner controls.
2. Run bounded independent probes before accepting long work; do not post input, open apps or auto-change permissions during probes.
3. Show the specific failing prerequisite and retry only that probe after owner correction, without duplicating consent prompts.
4. Test revoked permissions, disconnected IPC, unavailable models, blank capture, blocked controls and race conditions between readiness and dispatch.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Permission revoked, disconnected backend, capture timeout, unsupported model and unavailable Stop controls.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Permission revoked, disconnected backend, capture timeout, unsupported model and unavailable Stop controls.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

