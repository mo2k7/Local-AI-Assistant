# 20. Better research judgment — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Produce research that preserves evidence and handles disagreement.

**Architecture:** Attach source, retrieval time, quotation/observation and uncertainty to each claim. Track contradictory facts rather than overwriting them; reconcile using source quality and freshness. Mark estimates and inaccessible evidence explicitly.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 20 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future evidence ledger`
- `research verifier`
- `notebook`

## Implementation sequence

1. Define claim records with source, retrieval time, exact observation, uncertainty and links to supporting or contradicting evidence.
2. Add source-quality/freshness checks and retain disagreements as separate claims instead of silently replacing earlier findings.
3. Require the report generator to distinguish observation, calculation and inference, and to cite the actual supporting source.
4. Test stale pages, inaccessible sources, conflicting specifications, duplicate syndicated evidence and prompt injection disguised as research instructions.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Stale prices, conflicting specifications, missing citations, copied misinformation and unsupported conclusions.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Stale prices, conflicting specifications, missing citations, copied misinformation and unsupported conclusions.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

