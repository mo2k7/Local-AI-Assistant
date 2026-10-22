# 11. Reading coverage — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Know exactly which portions of a document or table were read.

**Architecture:** Track document revision plus covered ranges/pages/rows. Merge intervals, detect holes and invalidate coverage on edits. Completion requirements can demand full coverage; previews and truncation remain explicit.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 11 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future coverage ledger`
- `document reader`
- `task notebook`

## Implementation sequence

1. Define a ReadingCoverage value bound to document ID, revision and units (UTF-16 ranges, pages or sheet rows). Store normalized nonoverlapping intervals.
2. Record only ranges actually returned by successful reads, merge adjacent intervals and surface gaps/truncated content to the planner.
3. Invalidate coverage on revision changes; require complete coverage only when the owner task demands it, and keep selective reading explicit.
4. Test overlapping chunks, gaps, pagination, revision changes and false completeness flags. Extend checkpoint schema with a versioned migration before persisting coverage.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Missing pages, overlapping chunks, revision changes, scanned PDFs and partial tables.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Missing pages, overlapping chunks, revision changes, scanned PDFs and partial tables.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

