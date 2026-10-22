# 01. Accurate safety classifier — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Identify the actual effect of a proposed action using native provenance and context; fix Best Buy tab-switch false positives without exempting purchase controls.

**Architecture:** Add ancestry/provenance to the native element map and validated Python ScreenState. Recognize native browser tabs only from native AX ancestry outside web content, never from a title or the model's intent. Treat exact browser navigation separately from activation keys, retaining credential, dialog, terminal and unknown-surface gates. Preserve landing-target checks. Explain the evidence behind each verdict and distinguish possible risk from confirmed purchase intent.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 1 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/computer_use/screen_state.py`
- `agent_host/computer_use/guard.py`
- `ui/AIAgentUI/Services/ComputerUse/Live/AXElementMap.swift`
- `docs/computer-use-live-protocol.md`

## Implementation sequence

1. Carry actual ancestor roles from the Swift AX walker to validated Python elements; older payloads default to no provenance.
2. Use native window/tab-group provenance for tab navigation. Web content, sheets, overlays and consequential controls still follow the guard; opaque activation gets an unknown-effect approval.
3. Keep exact native previous/next-tab shortcuts distinct from activating a purchase control. Add positive purchase fixtures alongside negative retail-tab fixtures.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Best Buy native tab passes; a web control with the same title stays guarded; Buy/Pay/Checkout, wrappers, Return/Space activation, unknown provenance, spoofed ancestors and stale targets fail closed. Native fake AX trees verify provenance without live UI.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Best Buy native tab passes; a web control with the same title stays guarded; Buy/Pay/Checkout, wrappers, Return/Space activation, unknown provenance, spoofed ancestors and stale targets fail closed. Native fake AX trees verify provenance without live UI.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

test_cu_navigation_safety.py (17 cases), existing guard/state suites; NativeNavigationProvenanceTests (2 cases). See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

Classification still uses bounded structural rules and English labels. Multilingual and icon-only interpretation beyond unknown-effect gating belongs to 19. This does not prove that every possible purchase UI is detectable.

