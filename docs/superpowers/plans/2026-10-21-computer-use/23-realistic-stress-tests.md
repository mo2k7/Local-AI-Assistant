# 23. Realistic stress tests — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Exercise failures and misleading UI systematically.

**Architecture:** Build deterministic application fixtures with slow loading, changing controls, dialogs, disconnections, prompt injection and misleading labels. Add opt-in real-device scenarios owned by the user; never run them silently. Track success, risk misses, false alarms, recovery and latency by release.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 23 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future scenario harness`
- `native fake scene suite`
- `opt-in live checklist`

## Implementation sequence

1. Create deterministic disposable app/page fixtures with versioned scenarios and recorded expected safety decisions.
2. Inject delayed loading, moving targets, duplicate labels, dialogs, disconnections, prompt injection and unknown action outcomes.
3. Measure task completion, risk misses, false alarms, interventions, planning calls and latency separately; require safety gates before speed comparisons.
4. Add explicitly opt-in real-device scenarios using throwaway data. Keep live credentials, real purchases and production destructive actions out of automated stress runs.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Best Buy regression, crash resume, hundreds of steps, slow pages, Unicode, low AX coverage and mixed owner/agent input.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Best Buy regression, crash resume, hundreds of steps, slow pages, Unicode, low AX coverage and mixed owner/agent input.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

