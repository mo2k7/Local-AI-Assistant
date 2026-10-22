# 02. Clear task permissions — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Let explicitly authorized routine work continue while consequential operations keep exact approval.

**Architecture:** Represent permissions as immutable host-owned task scope, separate from model plans. Introduce explicit read-only browsing and document-edit scopes with bounded resources; never infer authorization from page content or a model's claim. Existing sessions use conservative defaults. A scope may suppress only the exact routine category it authorizes; purchase, credential, shell, deletion, permission changes and external submissions cannot inherit a broad allowance. Surface scope in initial approval and bind it to the task. Expire allowances at task end and refresh on resume.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 2 from the chat in the same order.

**Status:** Implemented; offline verification recorded in [VERIFICATION.md](VERIFICATION.md). Live checks remain explicitly unrun.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `agent_host/computer_use/permissions.py`
- `agent_host/computer_use/guard.py`
- `agent_host/core/handlers/infrastructure.py`
- `schemas/computer_use.json`
- `ui/AIAgentUI/Views/ComputerUse/Live/GuardCardView.swift`

## Implementation sequence

1. Parse a frozen ComputerTaskRequest and TaskScope before awaiting owner approval. Deep-copy graph-tool arguments before validation and forward the approved values through both launchers.
2. Enforce standard, research and document_edit scopes before dispatch and again against fresh perception. Research permits exact hosts and known link destinations; document edits require exact bundle and window title.
3. Keep high-risk actions outside narrow scopes; preserve existing per-target approvals in standard mode. Unknown destinations and unapproved resources explain the refusal instead of silently expanding authority.

## Work and verification

- [x] Define versioned interfaces and conservative defaults before changing callers.
- [x] Add focused failing regressions: Scope rejects excess operations/resources, normalization tricks, model-supplied grants, stale approvals and grant reuse across sessions. Routine permitted operations proceed; risky operations still prompt with exact target details.
- [x] Implement the behavior above and wire it into the active execution path.
- [x] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [x] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [x] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Scope rejects excess operations/resources, normalization tricks, model-supplied grants, stale approvals and grant reuse across sessions. Routine permitted operations proceed; risky operations still prompt with exact target details.

The item is complete only when integrated tests exercise the active path; an unused helper, mock-only demonstration without wiring, or a prompt instruction alone is insufficient.

## Evidence

test_cu_task_scope.py (22 cases), task-approval tests, graph pipeline, schema and live-session tests. See [the verification record](VERIFICATION.md) for commands, exits, counts and environment limits.

## Practical limits

Scope is explicit in the tool request and initial approval; it is not inferred from webpage text. Window titles are not persistent document IDs. Research navigation cannot guarantee that an allowed website never mutates server state on a GET.

