# 22. Honest completion receipt — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Report verified changes, artifacts and remaining work.

**Architecture:** Generate the receipt from execution evidence rather than a model summary alone. Include saved paths, changed resources, verification status and unresolved outcomes. Redact secrets and distinguish planned, attempted and confirmed changes.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 22 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future outcome ledger`
- `receipt renderer`
- `artifact verifier`

## Implementation sequence

1. Define a completion receipt backed by action/evidence IDs, requested requirements, changed resources and verification level.
2. Generate deterministic attempted/confirmed/uncertain sections from session state; let the model explain them without upgrading their status.
3. Include validated artifact paths and saved-state evidence, redact secrets and retain explicit incomplete or externally unverifiable outcomes.
4. Test a failed save, partial write, unknown submit, stale quote and model summary that claims more than the evidence supports.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Partial completion, unknown save outcome, failed reopen, cancelled run and fabricated model success.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Partial completion, unknown save outcome, failed reopen, cancelled run and fabricated model success.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

