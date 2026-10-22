# 18. Download management — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Track downloads and keep opening/running them a separate decision.

**Architecture:** Observe download identity, origin, expected filename, completion and final sandboxed path. Handle partial files and collisions, verify file identity/type and distinguish viewing from executing. Never trust extension alone or open automatically.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 18 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future download observer`
- `browser adapter`
- `path-security integration`

## Implementation sequence

1. Define a download record with source origin, browser identity, expected name/type, status and a sandbox-validated final path.
2. Observe completion and identify the actual resulting file; handle partial files, duplicate names and redirects without trusting extension alone.
3. Keep download, view, install and execute as distinct actions. Reuse path security and explicit approval before opening or executing when required.
4. Test deceptive extensions, symlinks, path traversal, interrupted transfers, name collisions and origin changes. Do not auto-open completed downloads.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Redirects, filename traversal, incomplete downloads, duplicate names, spoofed extensions and executable content.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Redirects, filename traversal, incomplete downloads, duplicate names, spoofed extensions and executable content.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

