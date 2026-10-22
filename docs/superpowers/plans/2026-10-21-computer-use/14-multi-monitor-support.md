# 14. Multi-monitor support — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Operate correctly across displays, scaling and fullscreen spaces.

**Architecture:** Represent displays and coordinate transforms explicitly; place overlays and approvals on the target display. Handle disconnect/rearrangement by invalidating coordinates and perceiving again. Preserve visible controls and never grant because a target is offscreen.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 14 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future display geometry contract`
- `capture service`
- `overlay controller`

## Implementation sequence

1. Define DisplayInfo and coordinate-space contracts with display IDs, point/pixel bounds, rotation and scale.
2. Update capture, target conversion and hit testing to name their coordinate space explicitly; reject stale transforms after display changes.
3. Place cursor, control bar and approval panel on the target display while keeping owner controls reachable; handle fullscreen spaces without hidden activation.
4. Test mixed Retina scale, negative origins, rotation, reconnect and display removal. Require later real multi-display acceptance before claiming hardware support.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Mixed Retina scales, negative coordinates, detached monitors, rotation and fullscreen spaces.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Mixed Retina scales, negative coordinates, detached monitors, rotation and fullscreen spaces.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

