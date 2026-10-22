# 06. Complex-app support — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Improve operation of nested windows, menus, tables, dialogs and canvas interfaces.

**Architecture:** Carry bounded ancestor context, window identity and text completeness in perception. Add semantic target resolution with uniqueness and fresh state constraints, plus explicit observation/expectation primitives for app, window, element and text state. Preserve AX-first execution and justified visual fallback. Canvas actions remain explicitly uncertain and consequential unknown effects require confirmation. Support scroll-container targeting and invalidate planned targets on app/window changes.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 6 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/computer_use/screen_state.py`
- `agent_host/computer_use/targets.py`
- `agent_host/computer_use/actions.py`
- `agent_host/computer_use/live_session.py`
- `ui/AIAgentUI/Services/ComputerUse/Live/AXElementMap.swift`

## Implementation sequence

1. Add exact semantic selectors for bundle, window title, role, label and optional ancestor chain. Resolve uniquely on each fresh perceive; reject disabled, missing or ambiguous targets.
2. Retain current generation, app/window/host and native perception identity through validation, precheck and dispatch. Reject equal-distance fallback matches rather than choosing arbitrarily.
3. Add observe for bounded condition waits without input. Preserve targeted scrolling and AX-first execution; treat unresolved canvas actions as uncertain and guard them.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Duplicate labels in different panels/windows, scrolling lists, hidden/disabled controls, overlapping targets, changed window identity, thin AX trees and canvas uncertainty. No claim of universal application support from mock tests.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Duplicate labels in different panels/windows, scrolling lists, hidden/disabled controls, overlapping targets, changed window identity, thin AX trees and canvas uncertainty. No claim of universal application support from mock tests.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

Semantic-selector/observe tests, duplicate-target review regression, existing native AX-map and screen-provider tests. See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

Stable cross-launch window/document identity is deferred to 13. General support means stronger primitives and conservative refusal, not demonstrated compatibility with every complex application.

