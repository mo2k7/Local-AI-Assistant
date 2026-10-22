# 05. Reliable document editing — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Read and edit long documents with exact targeting, recoverable changes and verified results.

**Architecture:** Add bounded text reading with explicit completeness, offsets and revision identifiers. Support exact unique text replacement in native text controls after revision and selection checks; preserve surrounding content and delegate formatting to the app's native editor. Keep recoverable before/after state within task privacy policy. Expose precise errors for unsupported rich/canvas content rather than flattening it. Verify inserted text and subsequent save/reopen evidence before reporting a document completed. File operations, where used, go through existing sandboxed validated tool ports.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 5 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/computer_use/document_actions.py`
- `agent_host/computer_use/actions.py`
- `agent_host/computer_use/ports.py`
- `agent_host/computer_use/live_session.py`
- `ui/AIAgentUI/Services/ComputerUse/Live/LiveActionExecutor.swift`

## Implementation sequence

1. Add read_text with bounded UTF-16 chunks, next_offset, total length, completeness and a SHA-256 document revision; refuse secure or credential-labelled fields before reading values.
2. Add edit_text requiring a fresh revision and one unique match. Recheck text and selection before native AXSelectedText replacement; verify full readback and preserve surrounding text. Never fall back to whole-value replacement.
3. Feed bounded results to the notebook as untrusted observations. Keep inverse edit metadata for Undo, recheck window/scope and revision, and make uncertain writes non-replayable.
4. Keep in-app edit verification distinct from persistence. The planner must observe Save/reopen through the application before claiming a saved artifact.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Documents longer than screen caps, Unicode/UTF-16, ambiguous matches, secure fields, concurrent revision changes, partial typing, unsupported content and failed saves. Reopening must not be claimed from a keypress alone.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Documents longer than screen caps, Unicode/UTF-16, ambiguous matches, secure fields, concurrent revision changes, partial typing, unsupported content and failed saves. Reopening must not be claimed from a keypress alone.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

DocumentActionTests (9 cases), document-result validation, long-task tests and Undo/revision regressions. See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

Supports native nonsecure text controls up to 2000000 UTF-16 units and chunks up to 8000 units. Rich formatting is delegated to native selected-text editing; no universal PDF, canvas or spreadsheet editor is implied. Actual save/reopen and formatting preservation need a later disposable-document live check.

