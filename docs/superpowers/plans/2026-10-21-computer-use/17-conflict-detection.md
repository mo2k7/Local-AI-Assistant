# 17. Conflict detection — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Avoid overwriting work changed by the owner or another application.

**Architecture:** Track revision/digest before every edit; compare at commit. Detect external changes and produce a three-way difference when a safe merge is supported. Preserve both versions when intent cannot be reconciled.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 17 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future revision store`
- `document adapter`
- `merge preview`

## Implementation sequence

1. Bind edits to a base revision/digest and keep the intended patch separate from the current observed resource.
2. Compare again at commit. On mismatch, read the new revision and compute a three-way difference only for explicitly supported formats.
3. Apply a nonoverlapping merge only when requested intent remains clear; preserve both versions and ask for a decision on conflicting edits.
4. Test concurrent owner typing, autosave, external modification, overlapping replacements and partial write failures; reuse uncertain-outcome protection.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Autosave, external edits, file replacement, concurrent spreadsheet edits and ambiguous merge conflicts.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Autosave, external edits, file replacement, concurrent spreadsheet edits and ambiguous merge conflicts.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

