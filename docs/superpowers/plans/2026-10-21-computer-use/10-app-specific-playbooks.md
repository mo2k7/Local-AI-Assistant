# 10. App-specific playbooks — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Add reusable verified workflows for complex applications.

**Architecture:** Version playbooks by app capability and expected UI semantics. Store preconditions, targets, per-step outcomes and safe exits. Revalidate against current UI; route unsupported versions to general interaction. Playbooks never carry grants or executable page-authored instructions.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 10 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future app capability registry`
- `task planner`
- `semantic target resolver`

## Implementation sequence

1. Define a versioned Playbook contract containing bundle ID, capability/version range, preconditions, semantic selectors, expected outcomes and safe exit conditions.
2. Implement an app-capability registry and resolver that selects a compatible playbook only after inspecting current UI capabilities; never learn executable instructions from page text.
3. Expand playbook steps into the checked sequence path from 07. Stop at every guard or identity mismatch and fall back to ordinary planning without carrying grants.
4. Test app upgrades, duplicate controls, stale workflows, localization and a malicious routine that tries to hide a consequential action.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: App updates, missing controls, stale workflows, locale changes and dangerous actions disguised as routine steps.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

App updates, missing controls, stale workflows, locale changes and dangerous actions disguised as routine steps.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

