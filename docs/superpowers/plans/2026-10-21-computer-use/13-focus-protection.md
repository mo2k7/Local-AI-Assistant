# 13. Focus protection — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Prevent typing into the wrong app, document or field.

**Architecture:** Extend action context with stable app/window/document/field identity and focus generation. Recheck at dispatch and between multi-key operations, cancel on unexpected dialogs or owner input, and distinguish selection from keyboard focus.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 13 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future focus coordinator`
- `native executor`
- `semantic targets`

## Implementation sequence

1. Add native window IDs, process-launch identity, document identity where available and a focus generation to action context.
2. Bind a prepared action to this context and recheck at the last dispatch boundary and between chunks or multi-key operations.
3. Invalidate on owner input, a modal dialog, window replacement or document switch; separate selected AX element from actual keyboard focus.
4. Test same-titled documents, process-ID reuse, dialog races and a focus change between validation and typing. No silent fallback to a nearby field.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Popup steals focus, window switch, renamed documents, duplicate field labels and focus change during typing.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Popup steals focus, window switch, renamed documents, duplicate field labels and focus change during typing.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

