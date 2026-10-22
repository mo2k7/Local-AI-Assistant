# 15. Live task changes — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Apply owner corrections immediately and consistently.

**Architecture:** Version requirements and the execution plan on each owner edit. Cancel affected pending actions, preserve completed verified work, show the revised objective and re-evaluate permissions when scope grows. Never interpret page text as a correction.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 15 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future requirement revision controller`
- `controls`
- `task notebook`

## Implementation sequence

1. Represent owner task edits as authenticated versioned changes to requirements, distinct from model notes and observed content.
2. Cancel queued or pending work affected by an edit; retain verified completed work and explicitly invalidate superseded results.
3. Recalculate scope requirements and ask only for newly needed authority, preserving denials and existing task boundaries.
4. Test an edit during planning, approval, observation and a write. Never reinterpret website text as owner correction.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Correction during inference, approval, typing or save; conflicting instructions and scope expansion.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Correction during inference, approval, typing or save; conflicting instructions and scope expansion.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

