# 16. Safe parallel work — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Parallelize independent analysis while one controller drives the desktop.

**Architecture:** Use read-only analysis workers on immutable snapshots with explicit provenance and cancellation. A single serialized executor owns focus/input. Workers return proposals and evidence, never grants or direct UI writes.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 16 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future analysis scheduler`
- `immutable observations`
- `single-driver executor`

## Implementation sequence

1. Introduce read-only analysis jobs over immutable, redacted, provenance-labelled snapshots with task-version and cancellation IDs.
2. Keep one serialized desktop executor as the only focus/input owner. Workers may return evidence or proposals but cannot dispatch or approve.
3. Bound worker count, costs and retention; cancel stale workers when owner instructions or screen versions change.
4. Test conflicting proposals, stale replies, secret redaction and cancellation. Audit proposal origin without storing unnecessary content.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Out-of-order results, stale snapshots, task cancellation, resource limits and conflicting proposals.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Out-of-order results, stale snapshots, task cancellation, resource limits and conflicting proposals.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

