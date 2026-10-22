# 03. Full task memory — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Preserve every task requirement and relevant evidence through hundreds of steps.

**Architecture:** Remove the 500-character truncation for the validated task while preserving untrusted-text quoting. Add a structured task notebook with requirements, milestones, observations, sources and unresolved work. Keep owner instructions separate from observed/model-authored notes. Provide bounded lookup/update actions and render a compact notebook alongside recent actions. Do not silently drop requirements when history rolls over. Retain provenance and mark model claims unverified until observed.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 3 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/computer_use/reasoner.py`
- `agent_host/computer_use/task_memory.py`
- `agent_host/computer_use/actions.py`
- `agent_host/computer_use/live_session.py`

## Implementation sequence

1. Retain the complete validated task (up to 200000 characters); reject oversized input explicitly instead of cutting off requirements.
2. Own a TaskNotebook per LiveSession with append-only requirements and findings, source provenance, pending steps and bounded recall. Render notes as untrusted JSON separately from owner steering.
3. Handle set_plan, remember, recall and complete_step inside the backend. Completion needs visible evidence; pending steps prevent done. Keep one full document chunk volatile without automatically saving it.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Long instructions survive intact; a requirement beyond character 500 and evidence older than 25 actions remain available; forged owner markers, excessive entries, malformed IDs, secrets and inconsistent milestone updates are handled safely.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Long instructions survive intact; a requirement beyond character 500 and evidence older than 25 actions remain available; forged owner markers, excessive entries, malformed IDs, secrets and inconsistent milestone updates are handled safely.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

test_cu_task_memory.py (6 cases), long-task feature tests and reasoner regressions. See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

Bounds are explicit: 100 requirements, 200 findings, 4000 characters per finding. A compact index does not delete retained findings. Semantic truth of a quote is not established merely by observing it.

