# 19. Multilingual safety — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Recognize consequential operations across languages and icon-only controls.

**Architecture:** Prefer structural semantics and native operation identity, supplement with normalized multilingual labels and contextual OCR. Evaluate uncertainty separately from permission. Maintain locale-specific positive/negative adversarial fixtures.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 19 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future semantic classifier`
- `localization rules`
- `visual evidence adapter`

## Implementation sequence

1. Extend classifier evidence with locale and native operation semantics; normalize multilingual labels without destroying meaningful distinctions.
2. Add reviewed locale fixtures and icon/OCR evidence only as corroboration. Uncertain effects stay unknown instead of guessing benign.
3. Keep risk classification separate from permission: a confident translation cannot create an owner grant.
4. Measure high-risk misses and false positives per locale, including homographs, mixed scripts, negation, RTL layouts and native tabs containing dangerous words.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Mixed scripts, Unicode confusables, RTL labels, icons, translated purchase/send/delete controls and benign brand names.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Mixed scripts, Unicode confusables, RTL labels, icons, translated purchase/send/delete controls and benign brand names.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

