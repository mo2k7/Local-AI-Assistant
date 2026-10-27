# Desktop reliability continuation plan and handoff

> **For the next implementation agent:** read this file completely before changing code. Use the repository's task-by-task execution workflow (`superpowers:executing-plans`, or its supported parallel equivalent). This handoff supplies continuation instructions; it does not report the unfinished phases as implemented. Do not start implementation merely because you were asked to edit this document.

**Goal:** finish the remaining desktop stability, responsiveness, security and live-feature work while preserving the corrected animations, inline Settings, owner data and current security boundaries.

**Architecture:** Python 3.13 backend and native SwiftUI/AppKit frontend communicate over authenticated JSON-RPC/WebSocket IPC. Contracts → core → adapters remains one-way. Keep backend task authority, durable host facts and permission checks separate from untrusted model text.

**Specs:** [desktop plan](../superpowers/plans/2026-10-26-desktop-reliability.md), [binding backend architecture](../backend-plan/00-architecture.md), [interface registry](../backend-plan/90-interfaces.md), [traceability/dependency map](../backend-plan/99-traceability.md), and the phase documents listed below. Apply [review corrections](../backend-plan/98-review-findings.md) before implementing the affected package. This handoff is an execution map, not a replacement for those contracts.

Updated 2026-10-26. All commit IDs, branch heads, runtime paths and test counts below are **dated snapshots**. Refresh them using the preflight commands. A missing file or differing signature is a reason to re-inspect the named source, not to invent a substitute.

## 1. Pasteable instruction for the successor

```text
Continue the Personal AI Agent desktop work using
/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability/docs/desktop-reliability/HANDOFF.md.
Read its preflight, current-state, binding-decisions, work queue, validation and
runtime sections before editing. Preserve all existing owner changes and Claude's
AgentVM/parallel-tool work. Use isolated task branches, tests first for security
and concurrency changes, and one integrator for shared composition/IPC files.
Integrate locally into codex/desktop-reliability only. Never merge to main, push,
rebase/amend shared history, weaken guards, repair the original audit journal,
remove feature gates, disable animations, or resurrect a separate Settings window.
Complete packages in dependency order; parallelize independent packages. Record
real commands, source commits, exit statuses, failures and pending gates. Resolve
only routine implementation choices yourself. For the explicitly identified
contract/policy gaps, obtain the indicated decision before dependent work; continue
independent work meanwhile. Do not claim the whole plan complete until every
applicable acceptance gate actually passes.
```

## 2. Ownership, paths and source reconciliation

- Desktop integration: `/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability`, branch `codex/desktop-reliability`.
- Original checkout: `/Users/muhammadabdullah/Developer/Personal AI Agent`, branch `main`. It contains owner edits; do not edit, stash, clean or reset them.
- Claude's separate checkout: `/Users/muhammadabdullah/Developer/ai-agent-environment`, branch `feat/agent-environment-phase-a`. Do not edit it.
- Native build checkout: `/Users/muhammadabdullah/Developer/ai-agent-desktop-workspace`, branch `codex/desktop-build-verification`; source at `cb190e7` when last built. It is a build lane, not the implementation branch.
- Shared Python executable used for previous checks: `/Users/muhammadabdullah/Developer/Personal AI Agent/.venv/bin/python`. Do not delete/recreate this shared environment to repair a task worktree.
- **Claude owns main merges.** The previous Codex run never merged into main or pushed. New commits must remain on task/integration branches until the owner explicitly directs otherwise. Local merges *into the desktop integration branch* are allowed.
- Never rebase, amend or force-push history at/below `e4a7046` / `ec987bd`, or rewrite any shared task history. Add commits.

### Observed source state at this documentation pass

Desktop integration started this pass at `6f319fd` (documentation); its last production-code checkpoint is `cb190e7`. **Main is now `68afc77`**, whose commit message records Claude's merge of `codex/desktop-reliability` through `6f319fd`. `git merge-base main codex/desktop-reliability` returned `6f319fd`; ahead/behind was `0 / 11` before this handoff edit. Therefore the old statement that main only contained the early in-progress desktop work is obsolete.

Main also contains newer AgentVM/shell and launcher changes absent from the old desktop integration base. In particular, `c4b72cd` replaces `scripts/run_frontend.sh`, `run_backend.sh`, `start-backend.sh` and `dev_env.sh` with subcommands of `scripts/start_latest_app.sh`. **Do not restore deleted launchers or use old commands after taking that main update.** See §8 for both known launcher versions.

Main's owner has uncommitted changes to `docs/backend-plan/00-architecture.md`, `README.md`, `CODEX-PROMPT.md`, plus untracked `10-phase9-access-levels-agent-home.md`. Those files record P9/access-level/agent-home amendments A-24–A-33, including changes to apply policy, notes and receipt copies. They are not present in this integration snapshot. Do not delete, copy, commit or silently ignore those edits. Before implementing overlapping P2/P4/P6/P8 policy/storage work, coordinate the approved spec revision with the owner/Claude and bring it into the continuation branch through the agreed integration route. This handoff does not decide between conflicting revisions. Preserve current runtime guards until the applicable accepted amendment is established.

### Mandatory first steps

Run these read-only commands first; save their outputs in your own evidence directory, without secrets:

```sh
git -C '/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability' status --short
git -C '/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability' log -1 --oneline
git -C '/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability' worktree list --porcelain
git -C '/Users/muhammadabdullah/Developer/Personal AI Agent' status --short
git -C '/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability' log --oneline codex/desktop-reliability..main
git -C '/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability' diff --stat codex/desktop-reliability..main
git -C '/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability' for-each-ref --format='%(refname:short) %(objectname:short)' 'refs/heads/codex/desktop*'
```

- [ ] Read `CLAUDE.md` and `AGENTS.md` in the actual implementation base. `CLAUDE.md` wins if they differ. Read current owner-amended backend docs without modifying them; settle affected revision conflicts before implementation.
- [ ] Create a fresh continuation worktree from the desktop integration head, then reconcile newer committed main changes **into that continuation branch**, not into main. Do not blindly implement against the old launcher/VM snapshot.

```sh
git -C '/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability' worktree add \
  -b codex/desktop-continuation \
  '/Users/muhammadabdullah/Developer/ai-agent-desktop-continuation' \
  codex/desktop-reliability
git -C '/Users/muhammadabdullah/Developer/ai-agent-desktop-continuation' merge \
  --no-ff main -m 'Integrate current owner main into desktop continuation'
```

These names were unused at this pass. If either exists, inspect and reuse only with confirmed ownership; never delete it to make the command succeed. Resolve overlaps preserving both implementations, and re-run relevant checks after the merge. This documentation pass does **not** perform this merge.

- [ ] Preserve Claude's optional `parallel_tools` / `resource_sampler`, complete `function_calls` responses and thought signatures, VM routing and launcher behavior. Shared files include `agent_host/main.py`, `composition.py`, `core/orchestrator.py`, `gemini_client.py`, `tool_parser.py`, `system_prompt.py`, `core/tool_scheduler.py`, `parallel_tools.py`, `access_policy.py`, `mac_bridge.py`, `adapters/runtime/`, and Swift `AppState.swift`, `ConversationWindow.swift`, `ResponseBubble.swift`, `ToolLaneBoard.swift`, `ToolLanesView.swift`.
- [ ] Agree file ownership before parallel edits. One integrator owns `main.py`, composition, handler registration, wire docs and `IPCClient.swift`. Workers use their own branches/worktrees and must not revert others. Serialise integration/builds that share the native cache. Do not merge an unverified worker branch into main.

## 3. What is already implemented; do not redo it

| Area | Present behavior / preserved boundary |
|---|---|
| IPC | Ordinary/control dispatch separated; 8 ordinary / 32 control handlers. Per-client FIFO: 64 messages / 4 MiB, with 16 messages / 256 KiB reserved for control, 5 s transport deadline. Auth, ownership and independent rate buckets remain. |
| Workers | Dedicated model/tool/DB capacities 2/3/3 with bounded waiting rooms 8/8/16. Outbox has a separate 2-thread lane/32 waiters. Cancellation retains a slot until the actual synchronous function finishes. Threads are cooperative and cannot be force-killed. |
| Durability | Outbox and lifecycle persistence run off-loop and are awaited; shutdown drains lifecycle tails before closing workers. CU audit is async/awaited, followed by a fresh normal/undo target/guard/control/expiry check. |
| History/browser | `session.history_page` bounds the **encoded outer wire frame** to 256 KiB and preserves honest cursors. An oversized single row returns an explicit error. Browser fetch/render/proxy admission is bounded; SSRF/canary/home restrictions remain. |
| P1 | Real monotonic approval deadlines, host resolution and provider usage are wired; `system.approval_events` and `result.usage` are advertised. Unavailable usage counters stay absent. `ipc_approval.py`'s old None-iterable mypy error is fixed (`a166d54`). |
| Native workspace | Shared task/session/draft across sidebar workspace and compact panel; pending decisions remain visible and cannot be hidden by navigation/inspector. Settings gear, menu and ⌘, open inline Settings. No standalone Settings scene, orphan wrapper, legacy selectors/window deep-link state or unused `inWindow` flag remains. |
| Animation/layout | Startup, timeline and active tool animations are scoped to visual transforms. Global repeat-forever transactions previously animated parent chat layout. Keep animations, cadence and Reduce Motion working; never substitute a blanket disable. Composer width/IME/caret and completed-response measurement corrections are integrated. |
| Existing CU feedback | `computer.feedback` / `computer.steer`, `SessionControls.steer`, `LiveSession.feedback`, Swift `sendFeedback` / `sendSteer` already work. They have reserved dispatch capacity while retaining their general rate bucket. This is distinct from missing P5 general-chat steering. |
| Parallel tools | Child IPC authority is parent-bound; runs have private ownership while sharing caps. Early serial continuations answer every original function call explicitly. Preserve complete replies and exact approval/security behavior. |

**Not complete:** P2 source/lifecycle/RPC/Swift/undo integration; P5 regular-chat corrections/steps/plan improvements; P8 backend signed authority and native production wiring; remaining storage/history bounds; long-duration and full native/live acceptance. P3/P4 and P6/P7 are dependency/remaining backend phases, not features this pass has certified live. Audit integrity failure was preserved, not repaired (§8).

## 4. Binding constraints and known decision gaps

Read in this order: current `CLAUDE.md` → `00-architecture.md` plus accepted amendments → affected phase spec → `90-interfaces.md` / `99-traceability.md` / `98-review-findings.md` → `handoff/status/CONFLICTS.md` → `handoff/status/STUBS.md` and live source. Older reports are evidence snapshots, not permission to override later corrections.

For every package:

- Write and observe a failing regression first for security/concurrency changes. No model-reachable UI-only RPCs; use `tests/regression/test_ui_only_methods_unreachable.py`.
- Preserve blocked lexical/resolved paths, roots and read-only modes, schema validation, exact reviewed apply plans, runtime no-follow checks, Trash/undo, fresh high-risk authentication, real-click provenance, sticky CU denials and local emergency Stop. Apply only established owner amendments; do not infer authorization from this handoff.
- Security flags come from the launch process, never writable dotenv. Never print `.env`, keys, tokens, claim envelopes, signatures, nonces or private prompt/typed content.
- Audit-before-act/ack remains awaited. A cancelled waiter does not relinquish a still-running persistence transaction. No unaudited success, silent skip, swallowed required delivery failure or widened sandbox for tests.
- Feature keys are optional negotiation: advertise only with working registered handlers, docs, tests and real consumers. Do not add new optional surfaces to `requiredBackendFeatures`. Remove each stub only in the package that makes it live and update `STUBS.md` in the same commit.
- Delete obsolete implementation/callers/tests/comments when replacing a path. Preserve active inline Settings panes; their historical filename `SettingsWindowView.swift` does not make that live content dead code.

| Gap | Required decision / action before dependent implementation |
|---|---|
| Owner's uncommitted P9 amendments | Establish the approved current spec revision with owner/Claude before overlapping policy/storage changes. Do not implement against stale P2/P4/P6 prose or treat the owner's recorded decisions as nonexistent. |
| P2 receipt pagination | `98/H7` requires ≤256 KiB paged `task.receipt`; phase §7.2.2 and registry currently only define `{task_id, check_undo}`. No cursor/continuation contract was found. Obtain approval for an additive receipt paging/Swift assembly contract; update registry, protocol examples and tests before WP2.3. Do not invent parameters or ship oversized replies. |
| Oversized legacy chat history | No agreed safe single-message chunk/continuation contract exists in this desktop work. Keep current explicit error until a coordinated wire/UI design is approved; no truncation or skipped cursor disguised as success. This is separate from receipt pagination. |
| P5 with parallel batches | Old P5 §6.2.5/§10.3 assumes one tool per request; current orchestrator runs parallel batches. Document/approve the boundary and per-call step attribution adaptation before wiring: preserve already-started mutations, complete all function responses and retain scheduler caps. Do not downgrade to an old serial-only orchestrator. |
| P5 plan lifetime | §13 has a plan pre-approval lifetime question; retain its stricter task-bound default unless the owner chooses otherwise. This does not block ordinary corrections and is not permission to widen pre-approval scope. |
| P8 enrollment/hardware | Spec supplies enrollment UI defaults but no explicit owner selection was found between onboarding and Settings/first-action placement. Resolve the UI choice before that surface. Failed real SE proof requires a signing/entitlement decision or remaining asserted mode; never silently substitute software keys. |
| Pairing lifecycle / P9 scope | Remote pairing/iPhone are outside this desktop track. Do not resolve old PA-25 or implement the untracked P9 plan by assumption. Name them separately if they block a requested package. |

When blocked by one row, report the exact conflicting/missing contract and continue independent work. Do not ask the owner to repeat decisions already settled below (cross-volume undo refusal, no P8 rotation, no sudo requirement for reset).

## 5. Work queue and package acceptance

The checked-in phase specs already contain exact interfaces, named tests, work-package file ownership and DoD. Use those names; do not redesign the protocol in this handoff. Each item below is a continuation package with a concrete exit gate. Foundation code existing is not proof that its WP is Done.

Execution order: A first. B and I can run independently in parallel with C after file ownership is assigned. C supplies the task spine for D and E; E's engine can proceed while D's pagination decision is pending, but live undo requires both. G needs the exact P2 lifecycle/event/receipt interfaces listed in its spec, including the Swift request-scoped event route; it does not need all of P8. F's P3/P4 dependency chain precedes live P8 enforcement. P6/P7 follow their own prerequisite tables. H's existing canonical/fake-native checks can run independently, but its production authority/enforcement must wait for its named prerequisites. J is the final integrated gate; do not merge source changes into a running measurement and call it one reproducible sample.

### A. Re-establish the integrated baseline

- [ ] Complete §2 reconciliation, record source head and toolchain, check no owner files changed.
- [ ] Run the focused IPC/resource/CU, P2 foundation and owner-auth checks in §6, then the full backend suite. Any baseline failure must be reproduced and classified before claiming later clearance.
- [ ] Read the actual `auth.hello` composition/handler list (`main.py`, `IPCServer._auth_feature_list`) and Swift `backendFeatures` / `supports(_:)`. Record what is truly advertised; do not enable a missing P2/P5/P8 key just to make UI tests pass.

Exit: reproducible baseline evidence on the continuation commit, all existing desktop fixes preserved, and an explicit package ownership/dependency list.

### B. Eliminate demonstrated loop blocking and close data-bound gaps

Existing starting points: `agent_host/ipc/server.py` (`_trace_message`), `ipc/flow_control.py`, `core/services/blocking_workers.py`, `runtime_services.py`, `ipc_bridge.py`, `core/reliability.py`, `core/use_cases/manage_session.py`, `memory/outbox_journal.py`, and `adapters/tools/browse_web/resource_limits.py`. Native consumers live in `IPC/IPCClient.swift`, `ChatState` and timeline/terminal/attachment views; locate their actual current files before editing.

- [ ] Reproduce optional trace blocking by delaying the file sink used by `_trace_message` while driving the real socket/control path. The flag is `AI_AGENT_DEBUG_PROTOCOL_TRACE=1`; current writes use synchronous `Path.open('a')` on the loop. Preserve the metadata-only whitelist and parse/size bounds. Move persistence off-loop with **bounded admission**, explicit overflow behavior/counters and owned close/drain. Diagnostics must not compete for durability capacity needed by approvals/audit. Pin the queue/byte/overflow policy in the package before implementation; do not introduce an unbounded queue or one task per trace line.
- [ ] Measure other suspected synchronous storage paths with a delayed fake sink before classifying them as loop blockers. A synchronous method may already be called through a worker. Convert only demonstrated active paths and retain audit/transaction settlement, cancellation and failure semantics.
- [ ] Reproduce large legacy `session.history` behavior: it currently accepts 1–2,000 rows and serializes the full result, without the paged path's byte contract. Obtain the compatibility/wire decision from §4 before changing legacy responses. Retain paged-history Unicode/double-encoding byte accounting and honest continuation.
- [ ] Profile long-running history, terminal output, attachment previews and browser caches with growing fixtures. Record retained bytes/counts and cleanup after request/session close. Introduce a cap only with explicit visible continuation/eviction semantics and tests; never silently lose task output or shared draft state.

Existing regressions to extend: `test_ephemeral_protocol_trace.py`, `test_desktop_resource_bounds.py`, `test_ipc_control_isolation.py`, `test_request_lifecycle_cleanup.py`, `test_lifecycle_sequencing.py`, `test_memory_session_history_rpc_regression.py`, and the current flow/writer tests found under `tests/unit/`.

Exit: failing probes pass with bounded memory/admission and unchanged privacy/durability; re-run the real mixed-load metrics, including cold startup, and preserve earlier misses. Passing correctness tests alone do not satisfy the 50 ms loop-lag target.

### C. Complete P2 task/receipt foundations and production recording

Canonical spec: [P2](../backend-plan/03-phase2-tasks-receipts-undo.md), WP2.1–WP2.2 and §§6,9; checkpoint details: [receipt foundations report](receipt-foundations-report.md), including its **later blocker corrections**. Do not redo corrected cancellation ownership or age-safe discovery/eviction as if still missing.

Existing files/interfaces:

| Existing | Responsibility |
|---|---|
| `agent_host/contracts/types/task_context.py` | Frozen `TaskContext`, `new_task_id`, `is_task_id`, `current_task`, `bind_task`, `reset_task`; ContextVar propagation. |
| `contracts/types/receipts.py` | Host receipt/summary/counts, file, command, approval, problem and undo values. Usage accepts actual `Usage.to_wire()` including `models`. |
| `contracts/ports/task_recorder.py` | `TaskRecorder` source recording/counting/writer methods; async `TaskEvents.emit`. |
| `contracts/ports/receipt_store.py`, `receipt_retention.py`, `file_undo.py` | Typed loads/retention; `FileUndoPort.quick_check_many` / `undo` currently have no concrete implementation. |
| `adapters/storage/receipt_store.py` | `SealedReceiptStore(directory, key)`; strict sealed codec/index, private files, future-schema preservation. |
| `core/services/task_journal.py` | `TaskJournal` lifecycle/recording/events/flush/recovery/query/retention foundations. |
| `core/services/receipt_rules.py` | Pure host sanitization/counts/summary/outcome; several spec wire projections/templates remain absent. |

Current constructor is `TaskJournal(*, ipc_bridge, clock, audit_logger, store, retention, oplog_position=None, oplog_reader=None, undo_reporting=False)`. Existing lifecycle: `start`, `wait_ready`, `begin`, `announce`, `finish`, `shutdown`; coordination: `next_step`, `attach_usage`, `note_terminal_error`, `note_stop_requested`, `parent_for_approval_turn`, `emit`; queries: `list_summaries`, `receipt_record`, `flush`, `purge`. Promised `find_command`, `list_commands`, deletion-epoch `delete_all`, `apply_undo_results`, `undo_lock` remain absent at this snapshot.

- [ ] Finish report-listed omissions: retry/backoff/audit-once/save-failure problem behavior, full batching/time-bound/recovery tests, metadata-memory bounds, promised queries/deletion epochs and pure projections. Retain shielded whole save/index/delete transaction ownership across repeated cancellation; shutdown's nominal 5 s timeout is soft for an already-running worker.
- [ ] Implement WP2.1 lifecycle integration through the infrastructure prompt gate and `main.py`/composition, coordinated with the orchestrator owner. Begin/bind host identity; distinguish owner Stop from disconnect before cancellation; announce after effective Plan/root-prompt resolution; allocate accepted tool steps; attach frozen P1 usage and terminal errors; reset context and finish on every exit. Preserve current parallel batches.
- [ ] Fix event authority **before** wiring: current `TaskJournal.emit` calls `bridge.send_task_event` directly. `98/H1` requires parent-bound request sender authority for child/shielded workers. Bind in the owning prompt; prove child delivery, cancellation, reused request IDs, pre-announce failures and late amendments with the real bridge. Do not weaken current-task ownership checks.
- [ ] Extend `OperationJournal` in `core/reliability.py` with the spec's task tagging, `position()` / `read_from()`; it currently only has `record()`. Wire source recording in files, shell and notes. `98/H8` requires successful file facts from engine `after_mutation` and `after_overwrite_cleanup`, not success-shaped tool text. Cover overwrite-then-fail, move-then-verification failure, cancellation after cleanup and already-mutated partial outcomes.
- [ ] Route approvals into the shared journal/sequence allocator without losing P1 deadlines. `IPCApprovalPort.outcome_sink` exists, but resolution currently emits directly through the bridge. Include initial CU task approval; exclude CU guard decisions from v1 receipts (P2-D15).
- [ ] Add reserved-key-checked `ResultMessage.create(..., extra=...)` per spec for task identity; current result supports usage only. Strip `_host` metadata at every model/history/IPC result boundary, including nested execution/envelope output. Receipts must derive from host facts, never model assertions.

Preserve caps: 10,000 stored operations; 2,000 undo records; 500 commands/approvals/created entries each; 200 problems; 8,000 command characters; 10,000 receipt index rows. Dropped entries must not falsify aggregate counts. Purpose key `receipts`; AAD `receipt:v1:<task_id>` / `receipt-index:v1`. Keep both audit journals untouched.

Exit: source facts survive partial failure/restart and late workers; task events share one `task_seq` across families and contain only permitted IDs/enums/counts; no task text/path/command leaks in events/audit/outbox. Only advertise `system.task_events` after **completed** WP2.1, not merely because `TaskJournal` exists.

### D. Ship receipt RPCs and real Swift consumers (WP2.3)

**Blocked on the explicit receipt-pagination contract in §4 and completed C.** Missing production files include `agent_host/core/use_cases/manage_tasks.py` (`TaskUseCases.handle_list` / `handle_receipt`) and composition `TaskWiring` / `build_task_wiring`; use the canonical registry for exact signatures.

- [ ] Build validated use cases unregistered first; test loading/damaged/unsupported stores, ownership, byte budgets, paging, retention, empty receipts and honest exact counts. Add protocol examples and fixture/doc tests in the same commit as the approved wire change.
- [ ] Implement phase §§10.2–10.8: `IPC/IPCTaskModels.swift`, task RPC accessors, `Services/Journal/TaskListing.swift`, `ReceiptWireMapper`, `Navigation/TaskEventRouter.swift`, `Views/History/TaskHistoryStore.swift`. These are planned files, **not existing APIs** to call blindly.
- [ ] Integrate current `ReceiptCenter`, `ReceiptBuilder`, `Journal`, `ReceiptModels`, history, timeline slot, notifications, onboarding, read-only privacy retention and plan-result buttons. Route request-scoped task events before the global lifecycle sequence filter. Key current task identity by **request and session** (`98/L5`).
- [ ] Enable `task.list` / `task.receipt` only when backend and app pass together. Keep `files.undo` off until E. Remove only the corresponding R5 stubs; WP2.3 narrows the Privacy marker to R12 rather than deleting the still-missing privacy feature.

Required new native tests are named in P2 §10.8: `ReceiptWireMapperTests`, `TaskEventRouterTests`, `TaskHistoryStoreTests`, `TaskFeatureGatingTests`, and receipt-builder additions. Existing `Redesign/T10` tests are presentation tests, not evidence the new RPC consumers work.

Exit: fresh app fetches/reassembles a real bounded host receipt and pages Task History, old backend keeps honest unavailable states, and corrupt/partial/restarted tasks cannot be displayed as model-written success.

### E. Persisted undo engine and UI (WP2.4 → WP2.5)

Existing `adapters/tools/files/undo.py` remains an in-memory 200-token/one-hour `UndoStore` / `UndoRecord`. The P2 `FileUndoPort` is not yet implemented. Preserve old behavior until the tested replacement is installed.

- [ ] Follow P2 WP2.4 for a shared verified engine, then WP2.5 for the RPC and live Swift undo backend. Pin current roots/blocked-set checks at undo execution, mutation-time fingerprints, destination occupancy, directory-held/no-follow operations, Trash-only reversal, single-task locking and journal amendment.
- [ ] Use the existing **recursive tree digest** required by `98/H6` and A-21; it supersedes the older immediate-child-only fingerprint. Extend the value type/strict codec deliberately rather than repurposing a field.
- [ ] Use the specified 24-hour wall-clock undo window, and refuse v1 cross-volume undo as `cant_undo(cross_volume)` (`98/M13`). Do not implement the old copy/delete proposal or overwrite an occupied destination.
- [ ] Test disk failure, repeated cancellation, restart, edited source/destination, moved/mounted roots, symlink races, expiration, operation cap and partial undo. P2-D17 specifies no owner-auth claim and no approval card for this constrained UI undo; its audit-before-act and sandbox checks still apply. From P8, A-22 adds a verified signature. Do not invent a new card or silently extend the model token's authority.
- [ ] Add phase-named `LiveUndoBackendTests`, `JournalMergeTests`, `UndoNeverTouchesFilesTests`, plan-result feature tests. Swift never uses `FileManager` moves/trash/copy to decide eligibility or perform undo.

Exit: `files.undo` is advertised only after WP2.3 + WP2.4 + WP2.5 pass; RPC eligibility and mutation share the verified backend engine, amendments persist, old backend remains unsupported honestly, and no stale undo can clobber newer owner data.

### F. Folder/policy prerequisites and remaining redesigned surfaces

These specs are implementation instructions, not a claim this desktop branch completed them. Re-inventory current features/stubs after main reconciliation and apply the owner's P9 revision decision before storage/policy work.

| Package sequence | Read / exact completion boundary |
|---|---|
| P3 WP3.1 → 3.2 → 3.3 → 3.4 → 3.5 → 3.6; Swift3.7 before live3.6, then3.8 | [Folders](../backend-plan/04-phase3-folders.md) §§9–12. Canonical identities/snapshots → sealed store/seeding/ceiling → files/prompt/CLI propagation → shell/CU propagation → no-capture guard → IPC/monitor → real folder UI. Withheld subtrees never fall back to an outer grant; preserve cloud migration shapes and generation checks. Supplies dynamic roots and P8 covered actions; P2 uses current roots checks before this migration, so do not introduce a P2↔P3 dependency cycle. |
| P4 WP4.1 → 4.2 → 4.3/4.4 → 4.5; WP4.6 → 4.7 | [Permissions/rules](../backend-plan/05-phase4-permissions-rules.md) §§9–12. Catalogue/store → execution PolicyGate → shell/CU enforcement → live permissions UI; rules-v2 migration and exact bounded restore. Tightening takes effect immediately; loosening requires established owner auth and audit. Do not add the model to UI-only methods. P9 may amend catalogue/presets; settle that before coding. |
| P6 WP6.1–6.4 notes;6.5–6.6 shell history/re-run;6.7–6.10 privacy | [Re-run/notes/privacy](../backend-plan/07-phase6-rerun-notes-privacy.md) §§9–12. Re-run executes the full current classifier/approval pipeline, never stale approval. Notes persistence/library behavior must use the reconciled P9 revision, not blindly add the old library-key migration. Privacy deletion coordinates all stores/epochs without orphaning readable copies. |
| P7 WP7.1 → 7.2;7.3 → 7.4; Swift7.5 | [Documents](../backend-plan/08-phase7-documents.md) §§3,9–12. Host-verified citations + document-only prompt context; text/Markdown edited copies, then annotation-only PDF copies. Requires P2 identity/recording/undo and P3 roots. Office/iWork/image citation/editing is deferred. Enable only `prompt.doc_context` with real verified consumers; no fabricated page claims. |

For each: read its exact `Files`, `Interfaces`, tests, review amendments and missing-feature table; implement one WP on one branch; update `docs/redesign-protocol.md`, fixtures and `STUBS.md` with the live feature. Do not delete every stub in a sweep or return placeholder data. Use `99-traceability.md` to check remaining R-items. None of these phases licenses remote/iPhone scope expansion.

### G. General-chat directions, steps and plans (P5)

Canonical: [P5](../backend-plan/06-phase5-steps-steer-plan.md) §§3–4,6.5,9–10,12. P5 depends on completed P0/P1/P2 seams, **not on completed P8**. It uses the owner-auth port; P8 can proceed later/alongside once its own dependencies pass.

Current absent paths: no `prompt.steer`, `prompt.pause`, `prompt.resume` handlers in `main.py`; `ComposerView` disallows edits while busy; `ComposerModel` reports unavailable; palette Pause/Correct entries have `run:nil`; `AppState.submitPrompt` refuses busy submissions. Do not make the busy composer editable and submit a second ordinary prompt as a fake correction.

- [ ] WP5.1: host-generated steps over P2 task identity/one sequence allocator, with tested request/session association and terminal step mapping. Planned `core/services/steps.py` and host marker support do not exist yet.
- [ ] WP5.2: planned `contracts/types/steering.py`, `core/services/steering.py`, handler/composition/orchestrator wiring; approved request `{request_id, session_id, steer_id, text}`, reply `{status:"queued", steer_id, position}`. Text length 1–4,000; queue8 / accepted32 per request. Same ID+text is idempotent; conflicting reuse refuses. Check client/request/session ownership. Audit IDs/length/SHA-256 before ack, never text.
- [ ] Apply at the prescribed model-turn boundaries: before continuation and after parsing/before dispatch. Already-executing work finishes. Displaced parsed calls get explicit not-run responses. Resolve the parallel-batch adaptation in §4; preserve every function response and real scheduler ownership/caps.
- [ ] Corrections cannot approve/deny a card, change mode, expand permissions or auto-execute a Plan. Pending cards remain. **Deny & Send = separate deny `tool.confirm`, then steering**. Never implement Allow & Send.
- [ ] WP5.3 pause/resume: UI-only RPCs, boundary hold excluded from timeout accounting, stop after the specified15-minute hold. Stop/disconnect always retain authority.
- [ ] WP5.4 structured plans →5.6 exclusions →5.7 approval/revise; WP5.5 joins5.1+5.4 for op steps. Full exclusion set may re-include original ops but never add/retarget one. Preserve digest-bound, single-use, task-bound pre-approval and fresh owner-auth requirements for high-risk apply.
- [ ] Swift consumers: phase §§10.4–10.5 composer/timeline/palette, then plan surfaces. Gate with optional `system.step_events`, `prompt.steer`, `prompt.pause`, `prompt.resume`, `system.plan_events`, `files.plan_update`, `plan.approve`, `prompt.plan_ref` only after their individual implementations work.

Required **new** tests include phase-prescribed `test_prompt_steer.py`, `test_steer_cannot_approve.py`, `test_host_marker_neutralise.py`; Swift `ComposerCorrectionTests`, `TimelineCorrectionNodeTests`, `PaletteCorrectionTests`, `IPCClientPhase5Tests`, `RunEventStepEventsTests`. Cover model/tool/card/final-answer races, late drops, wrong owner/session, CU refusal, queue/idempotency, audit failure and fake-model captured contents proving queued → applied. These filenames are planned; do not issue them as existing tests before creating them.

Exit: directions are accepted visibly/quickly and applied once at a safe boundary in a real scripted run, including a parallel batch; old backend stays unavailable honestly; no direction is promoted to permission. Report queue feedback and safe-boundary application separately—there is no approved new end-to-end correction latency SLA.

Keep existing CU checks green: `test_cu_feedback.py`, `test_cu_live_controls.py`, `test_cu_live_ipc_contract.py`, `test_ipc_control_isolation.py`; the previous185-check result is evidence for this existing path, not P5 completion.

### H. Production owner signatures (P8)

Canonical: [P8](../backend-plan/09-phase8-signed-owner-auth.md), architecture A-12/A-17/A-22/A-23 and binding review C2/H11/M16/M17/L22/L23/L24; [foundation report](owner-signing-report.md). Apply corrections that override stale phase prose.

Existing foundations:

- Python `contracts/types/owner_auth_canonical.py`: `canonical_json`, `signed_params`, `params_sha256`, `signing_payload`, `key_fingerprint`; Swift `Security/OwnerAuth/OwnerAuthCanonical.swift`; shared `tests/fixtures/owner_auth/vectors.json`.
- Existing port `contracts/ports/owner_auth.py`: `OwnerAuthClaim.from_params`, `OwnerAuthResult`, `OwnerAuthVerifier.verify`; `adapters/ipc/owner_auth_asserted.py` remains the selected adapter in `composition.py`/`main.py`.
- Native `Security/OwnerAuth/{OwnerAuthWire,OwnerKeyStore,OwnerPresence,OwnerProofVault,OwnerAuthService}.swift` exist. `OwnerAuthIPC` currently only exposes status/challenge. `OwnerAuthService.authorize` refuses registration as `enrollment_unavailable`. They are not installed in AppState/IPCClient or the approval pipeline.
- No backend signed authority/challenge store/owner-key management/owner-auth handlers exist; no launch enrollment secret, registration UI/reset tooling, request-bound authorizer or complete covered-call-site integration exists. Client `OwnerProofVault` is **not** backend replay prevention.

- [ ] Keep WP8.1 vectors stable: integer-only ±(2^53−1), booleans distinct from integers, exact Unicode/no normalization, depth≤8, arrays≤1,000, objects≤64 keys, encoded bytes≤65,536. Exclude exactly top-level `correlation_id`, `owner_auth`, `owner_authenticated`, `previous_owner_auth` from signed params.
- [ ] Finish required P0/P1/P3/P4 ports/call sites before live WP8.2. P5 `plan.approve` coverage applies once its handler exists; do not fabricate P5 as a prerequisite to all signing work.
- [ ] WP8.2 backend authority/store/challenge/verifier/handlers: nonce single use, connection+method+exact-digest binding, monotonic expiry, caps, per-peer lockout/bounded audit, disconnect cleanup. **First registration and re-registration need the per-launch enrollment secret via the private local stdin channel and a loopback peer** (C2/A-22), never a socket-distributed secret.
- [ ] WP8.3 reset/store hardening; WP8.4 full enforcement. Missing verifier/requirements/hooks in signed mode must fail closed (H11), not inherit test-fixture asserted fallbacks. Missing/deleted/corrupt registered stores cannot downgrade into unenrolled access.
- [ ] Cover all defined loosening/high-risk actions, including `rules.update`, `files.undo`, `history.delete_all`, `session.delete`, `session.delete_many` (A-22/M16/M17). Altered wire params/methods, replay and audit failure refuse; invalid approval signatures leave the card pending and Deny/Stop usable. Rejected CU proof must surface and clear latch credit without bypassing real-click provenance.
- [ ] Signed-app hardware proof before finishing live WP8.5 enrollment/IPC/auth lifecycle/authorizer/UI. Fake tests are not SE/one-presence-prompt evidence. Do not create production Keychain keys or enable hardware test flags merely to rerun unit tests; use the opt-in temporary-keychain/hardware workflow in the spec and the owner's required interaction.
- [ ] WP8.6 exact request builders and all native call sites, preserving real click → authentication → exact latch → answer order. WP8.7 flips signed default only after all prior gates and app compatibility pass. During8.2–8.6 retain the specified asserted default/legacy gate; never call it signed.
- [ ] The app signs only when **all three** optional features exist: `owner_auth.status`, `owner_auth.challenge`, `owner_auth.register`. None is a required connection feature. Missing gates preserve today's Touch ID + asserted path through the explicit adapter.
- [ ] No key rotation (L24): replacement is reset + setup. The old reset-sudo requirement is removed by C2. No software-key fallback for missing Secure Enclave. No secret/signature/nonce/parameter values in audit.
- [ ] Keep SwiftPM and generated Xcode project coverage coherent. Current `ui/project.yml` sources include the UI tree; `project.pbxproj` was stale for the six signing/canonical files. Regenerate through the repo's XcodeGen workflow only after reviewing the spec/diff; do not replace the stable runtime signer with the project's ad-hoc development default.

Exit: backend replay/enrollment/enforcement attacks fail for the intended reason; exact proof attachment/consumption works at every covered native call site; real signed-app hardware/presence gates pass; complete backend/native and iOS compile gates pass; only then claim signed default. Do not turn on `AIAGENT_UI_SE_TESTS` or `AIAGENT_UI_KEYCHAIN_TESTS` without the required test setup; those real integration suites remain to be created.

### I. Native stability, inline Settings and global-outline diagnosis

Preserve actual production paths: `Window/DesktopWorkspaceView.swift`, `RedesignWindowControllers.swift` (`AgentWindowController.showSettings(appState:link:)`), `Navigation/AppNavigation.swift`, `App/AIAgentUIApp.swift`, `AppDelegate.swift`, `Views/InlineSettingsView.swift`, composer/response measurement and local icon animation components.

- [ ] Keep Settings in the existing task surface. Gear/menu/⌘, and onboarding/Terminal deep links must use the guarded workspace route. A pending approval cannot be covered. No `Settings {}` scene, `SettingsSceneView`, `openSettingsWindow`, `showSettingsWindow:` / `showPreferencesWindow:`, `settingsWindowDeepLink`, or unused legacy window flags may return.
- [ ] Keep spins, pulses, halo and finite state transitions, respecting Enable animations and Reduce Motion. Attach repeating animation to the visual transform. Do not apply repeating transactions to parent geometry, globally disable animation, or assume a Stage Manager thumbnail proves chat layout is fixed/broken.
- [ ] Exercise empty/long composer, width-only resize, IME marked text/caret, initial display/fullscreen/Spaces, sidebar/inspector toggles, streaming/completed response, pending-card surface switching and Stop during load. Confirm one actionable approval and one shared draft/session.
- [ ] Verify black outlines separately with the app closed, idle, acting and stopped; light/dark, 1×/2× and mixed displays, keyboard/VoiceOver and contrast/transparency/motion. The all-app outline cause remains unconfirmed. No global system setting may be changed without authorization. Stage Manager was temporarily OFF for diagnosis, chat still reproduced, and it was restored ON; do not leave it changed.

Regression files under `ui/Tests/AIAgentUITests/Redesign/` to retain: `Integration/DesktopWindowLayoutTests.swift`, `DesktopWorkspaceTests.swift`, `DesktopSettingsEntryPointTests.swift`, `NavigationWiringTests.swift`, `SurfaceWiringTests.swift`, `ApprovalWiringTests.swift`, `StartupAnimationScopeTests.swift`; `T02/ComposerTextLayoutTests.swift`, `ResponseBubbleMeasurementTests.swift`, `TimelineAnimationScopeTests.swift`, `ToolLifecycleAnimationScopeTests.swift`.

Exit: no parent/sibling layout motion from icon animations in native probes, no clipping/reflow loop in the live chat matrix, inline Settings only, and explicitly separate app-local fixes from any established system-wide cause. Record unrun display/hardware rows as pending.

### J. Final load/recovery and release evidence

Existing short harness: `tests/unit/test_desktop_mixed_load.py`, three real loopback cycles with gated model/tool/DB work, eight blocked history requests, a stalled peer, 25 controls/cycle and ordered lifecycle delivery/recovery. It prints `DESKTOP_MIXED_LOAD_METRICS=`. **It asserts control p99<250 ms but does not assert loop p99<50 ms**; inspect emitted metrics, not only pytest exit0.

Proposed desktop targets carried from the approved desktop plan (not established production guarantees): summon p95≤100 ms; local Stop feedback≤50 ms; control p95≤100 ms/p99≤250 ms; loop lag p99≤50 ms; history page≤256 KiB encoded. Previous control targets passed short samples, but loop-lag p99 reached **102.144 ms** and **52.565 ms**. Compiler contention was an inference, not a proven explanation. Trace writes were disabled in those misses; the separately demonstrated trace blocker does not explain them.

- [ ] Re-run cold and warm short metrics with a recorded idle-compiler baseline, then under reproducible mixed saturation. Preserve every run/sample count and outlier.
- [ ] Extend the harness as its own tested package for repeated overload → Stop/disconnect → late worker settlement → reconnect → recovery. Include real permitted local test storage/browser/transport paths, bounded admission, sample counts, RSS/retained object/queue counts, final quiescent counts and outstanding-worker shutdown behavior. Clearly separate gated stand-ins from real provider/OS measurements.
- [ ] Record queue/worker/outbox/lifecycle ownership invariants across cancellation and request-ID reuse. A stuck native/thread call remains bounded but may delay shutdown; do not claim forceful termination.
- [ ] Run long-duration/soak and live UI measurements as explicit gates within the owner's time budget. The earlier request to finish quickly did not produce a two-hour soak result; this handoff is not permission to make the user wait for an undisclosed multi-hour run. Report deferred gates honestly instead of marking done.
- [ ] Full backend + full Swift tests + debug/release + changed-platform compilation at the final integrated source. Independent review of security/concurrency changes and the final combined diff. No security clearance from grep-only inspection or a limited passing selection.

Exit: publish actual pass/fail counts, timing distributions and remaining failure modes with exact source/evidence. Whole-plan completion additionally requires all applicable phase DoDs and real feature/stub removal—not just a smooth demo or the71-test selection.

## 6. Safe verification commands (existing tests)

Run from your implementation checkout. Use the shared interpreter only after confirming Python3.13 and compatible dependencies; never install into the wrong inherited environment. Do not read/print provider secrets. If using Poetry, unset `VIRTUAL_ENV` / `CONDA_PREFIX`, inspect its selected env, then install only into an owned environment.

```sh
DESKTOP_PY='/Users/muhammadabdullah/Developer/Personal AI Agent/.venv/bin/python'
"$DESKTOP_PY" --version
"$DESKTOP_PY" -m pytest tests/unit/test_ipc_control_isolation.py tests/unit/test_desktop_resource_bounds.py tests/unit/test_desktop_mixed_load.py tests/unit/test_request_lifecycle_cleanup.py tests/unit/test_lifecycle_sequencing.py tests/unit/test_cu_async_audit.py tests/unit/test_cu_feedback.py tests/unit/test_cu_live_controls.py tests/unit/test_tool_scheduler.py tests/unit/test_parallel_tools.py --no-cov -q
"$DESKTOP_PY" -m pytest tests/unit/test_task_context.py tests/unit/test_receipt_rules.py tests/unit/test_receipt_store.py tests/unit/test_task_journal.py tests/unit/test_receipt_persistence_ownership.py tests/unit/test_receipt_discovery_retention.py tests/unit/test_architecture_rules.py --no-cov -q
"$DESKTOP_PY" -m pytest tests/unit/test_owner_auth_canonical.py tests/unit/test_owner_auth_port.py tests/unit/test_tool_confirm_owner_auth_port.py tests/regression/test_ui_only_methods_unreachable.py tests/unit/test_redesign_protocol_doc.py --no-cov -q
"$DESKTOP_PY" -m pytest -s tests/unit/test_desktop_mixed_load.py --no-cov
"$DESKTOP_PY" -m ruff check .
"$DESKTOP_PY" -m mypy agent_host
"$DESKTOP_PY" -m pytest
```

Use `set -o pipefail` when teeing output. Record the real process exit status. Do not reuse a previous count as the new result. Full pytest auto-enables coverage. If sharding for speed, regenerate the collection manifest at the current head, include every normally collected node exactly once, isolate writable state and aggregate all exits/skips; label it sharded rather than a single-process ordering proof. The old `.build/run-desktop-final-shards.py` and manifest are machine-local examples, not a current collection authority.

Tests must use disposable homes, stores and fake master keys. Real WebKit fixtures copy only installed program files into test-owned temporary storage; never grant the browser blanket access to the owner's home/cache, change SSRF globals, or regenerate the canary allowlist to suppress a failure.

### Native commands

The successful toolchain snapshot is `/Applications/Xcode-beta.app/Contents/Developer`, Swift6.4/SDK27. Stable Xcode had legacy `PushToTalk.__installTap` / `TimelineNodeViews` build failures earlier; don't claim it passed. Verify the actual installed selection and use per-command `DEVELOPER_DIR`, not a global toolchain switch.

```sh
xcode-select -p
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer swift --version
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer swift build --product AIAgentApp --package-path ui --scratch-path /tmp/desktop-native-swift --skip-update --jobs 2
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer swift test --package-path ui --scratch-path /tmp/desktop-native-swift --skip-update --jobs 2 --filter 'DesktopWindowLayoutTests|DesktopWorkspaceTests|DesktopSettingsEntryPointTests|NavigationWiringTests|SurfaceWiringTests|ApprovalWiringTests|StartupAnimationScopeTests|ComposerTextLayoutTests|ResponseBubbleMeasurementTests|TimelineAnimationScopeTests|ToolLifecycleAnimationScopeTests|OwnerAuthCanonicalTests|OwnerSigningTests'
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer swift test --package-path ui --scratch-path /tmp/desktop-native-swift --skip-update --jobs 2
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer swift build -c release --product AIAgentApp --package-path ui --scratch-path /tmp/desktop-native-swift --skip-update --jobs 2
```

Run these sequentially in one native build lane. `/tmp/desktop-native-swift` was populated from the same-path build checkout; do not concurrently build it from several worktrees. Either fast-forward the **clean, idle** build checkout to the reviewed integration candidate and build there, or use a new task-specific scratch path. Never update its source while a build/test is running. `--filter` still compiles the full test target and can take minutes. The historical71-test check temporarily selected12 test sources and restored the manifest; it was **not the full suite**. Do not commit a narrowed test manifest or silently omit failing tests to reproduce the short time.

For iOS, the requirement is compile compatibility, not a simulator launch. Inspect current `ui/project.yml`/schemes and use a generic iOS device compile with signing disabled as the phase requires; record missing SDKs as blocked. Do not use `xcodebuild test` as a substitute for this repository's SwiftPM test command, or use simulator results as live Mac evidence.

The current project/scheme names are `ui/AIAgent.xcodeproj` / `AIAgentiOS`. After confirming the generated project matches the reviewed sources, the compile-only command is:

```sh
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer xcodebuild \
  -project ui/AIAgent.xcodeproj -scheme AIAgentiOS \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/desktop-continuation-ios \
  CODE_SIGNING_ALLOWED=NO build
```

## 7. Existing evidence: exact scope, not a new run

See [implementation evidence](../design/desktop-reliability/IMPLEMENTATION.md) for historical failures as well as passes. `.build/`, `artifacts/` and `/tmp` evidence is local/ignored and may be missing in a fresh clone; check existence, rerun if needed, never fabricate it.

| Source snapshot / artifact | Recorded result |
|---|---|
| `1626568`; `.build/desktop-final-shard-manifest.json`, `desktop-final-shards-summary.json` | 7,287 passed /8 skipped /0 failed across all7,295 normally collected Python tests, three isolated processes, no test files excluded. This predates later owner-main shell/launcher changes. |
| `.build/desktop-feedback-control-verified.log` | 185 focused existing CU/control checks after test-only `ad0b4aa`; not P5. |
| `cb190e7`; `/tmp/desktop-inline-only-product.log` | Debug product built in18.17s. |
| `cb190e7`; `/tmp/desktop-final-focused-native.{log,json}`; `.build/desktop-inline-only-final-verification.json` | 71 selected Swift tests passed in0.886s;12 selected source files including shared support; manifest restored/clean. |
| `5edfea3`; `/tmp/desktop-settings-final-release.log` | Release built in120.83s **before** final standalone-Settings removal. No final-`cb190e7` release result was claimed. |
| `.build/desktop-inline-only-assembly.log` | Latest candidate assembled/signed, resource bundles in `Contents/Resources`, source plist and deep signature verified; reopened Ready. Live gear and⌘, showed inline General/Done/Connected, animationsON under the same Timeline window. |
| `.build/desktop-animation-fixed.stderr.log` | Earlier corrected launch settled after5 geometry changes at879×720 vs64 drifting before. Latest Settings diagnostic hit64-entry cap during native host resize with parent animation0; not another idle-stability proof. Probe is DEBUG, opt-in `AI_AGENT_LAYOUT_DIAGNOSTICS=1`, numeric-only, capped64. |
| Benign QA in `session_11_20261026` | Two public no-tool prompts returned in2.2s and3.1s (second at5ed, Thinking3.0s). One-sample provider observations, not p95 or full acceptance. Owner sessions/drafts were not modified. |
| Earlier full snapshots | 6,938 pass/8 skip/76 fail; later7,088 pass/8 skip/23 fail (renderer fixture isolation); later full sharded result fixed those assumptions. Preserve failures and scope instead of erasing them. |

Historical lane reports: `/Users/muhammadabdullah/Developer/ai-agent-desktop-load-completion/.build/load-completion-report.md` and `async-computer-audit-report.md`. Their older remaining-work lists are superseded where later implementation evidence records a fix; do not undo later work.

## 8. Runtime and audit: exact approved setup

The owner authorized updated-app launch, computer-use QA and a **separate encrypted branch audit journal** while preserving the original byte-for-byte. This is not authorization to repair the original or enroll/sign with new production owner keys.

- Original audit: `/Users/muhammadabdullah/.local/share/ai-agent/audit.log`;4,176,778bytes; SHA-256 `a41e4ca8f5181168b4b62d24e095ef7f731c0e4e99e54962a8ad808943029c9e`. Existing legacy mismatch at event10175 remains. Never truncate, rewrite, rotate away, decrypt/export, repair or bypass it to make startup green.
- Approved branch journal: `/Users/muhammadabdullah/.local/share/ai-agent/checkouts/2887d47180d79a30abfbf8750519c07fede729789b2be111d2f2bff8d8cf7176/audit/audit.log`. Last inspected records were all `audit-sealed-v2`, mode0600. Record count is allowed to grow;12 was a snapshot, not an invariant. Keep `AI_AGENT_AUDIT_ENCRYPT=1` explicit at launch.
- Last signed preview: `/Users/muhammadabdullah/Library/Caches/com.aiagent.AIAgentApp/checkouts/2887d47180d79a30abfbf8750519c07fede729789b2be111d2f2bff8d8cf7176/AIAgentDesktopPreview.app`.
- Local untracked helper: `/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability/Launch Desktop Preview.command`; it pins that approved journal/project and has no provider/IPC credential. It is intentionally outside the tracked implementation. Do not mistake it for a portable launcher or delete it as unrelated dirt.

### Assemble before launch; never overwrite a running bundle

After compiling the intended source, close the idle QA app normally. Preserve any owner draft/task; if owner work is active, build a separate candidate bundle instead. Do not use broad `pkill`/`killall`, kill unrelated app/backend/VM processes, or replace a running bundle. Use ownership-checked current launcher behavior. Keep the established stable Apple Development signer; ad-hoc signing resets trust/TCC and is not an equivalent test.

On old desktop source through6f319fd, the packaging command was:

```sh
AI_AGENT_SWIFT_BUILD_DIR=/tmp/desktop-native-swift \
AI_AGENT_APP_BUNDLE='/Users/muhammadabdullah/Library/Caches/com.aiagent.AIAgentApp/checkouts/2887d47180d79a30abfbf8750519c07fede729789b2be111d2f2bff8d8cf7176/AIAgentDesktopPreview.app' \
bash scripts/run_frontend.sh --skip-build --assemble-only --run-id desktop-continuation
```

**After the owner-main launcher update**, use the corresponding current command instead; confirm with `bash scripts/start_latest_app.sh help` and preserve its ownership/cache logic:

```sh
AI_AGENT_SWIFT_BUILD_DIR=/tmp/desktop-native-swift \
AI_AGENT_APP_BUNDLE='/Users/muhammadabdullah/Library/Caches/com.aiagent.AIAgentApp/checkouts/2887d47180d79a30abfbf8750519c07fede729789b2be111d2f2bff8d8cf7176/AIAgentDesktopPreview.app' \
bash scripts/start_latest_app.sh frontend --skip-build --assemble-only --run-id desktop-continuation
```

Verify assembly exit0, resources/plist and signature. Then launch the verified preview with the correct **implementation checkout** (replace only that root with your reviewed continuation path):

```sh
env -u AI_AGENT_BACKEND_URL -u AI_AGENT_IPC_AUTH_TOKEN open \
  --env 'AI_AGENT_PROJECT_ROOT=/Users/muhammadabdullah/Developer/ai-agent-desktop-continuation' \
  --env AI_AGENT_DISABLE_BOOTSTRAP_REEXEC=1 \
  --env AI_AGENT_BOOTSTRAPPED=1 \
  --env AI_AGENT_AUDIT_ENCRYPT=1 \
  --env 'AI_AGENT_AUDIT_LOG_PATH=/Users/muhammadabdullah/.local/share/ai-agent/checkouts/2887d47180d79a30abfbf8750519c07fede729789b2be111d2f2bff8d8cf7176/audit/audit.log' \
  '/Users/muhammadabdullah/Library/Caches/com.aiagent.AIAgentApp/checkouts/2887d47180d79a30abfbf8750519c07fede729789b2be111d2f2bff8d8cf7176/AIAgentDesktopPreview.app'
```

Do not pass a persisted/socket token, load `.env` into shell output, or disable audit verification. If the approved journal has an integrity failure, fail closed and report it; do not silently select a third log. Metadata-only SHA-256 comparison of the original before/after launch is sufficient preservation evidence; do not inspect its private records.

Computer-use checks must use the supported CUA tool, fresh UI observations and real app state. Start with a disposable QA session and a public no-tool prompt; do not submit owner private history/files to a provider or grant new OS permissions. Confirm Ready/Connected, current draft/session, gear/menu/⌘, inline-only Settings, enabled animations, pending-card routing and Stop. Stop after the requested result is verified; leave owner/system preferences as found.

The local decision website was at `http://127.0.0.1:8766/`, serving only `docs/design/desktop-reliability/`. If absent, serve **that directory only** bound to127.0.0.1; never expose repository/log/home directories. Save/Export are planning preferences, not permissions or approval.

## 9. Completion and hand-back contract

For each independently reviewable WP, provide:

1. Branch/head, changed paths and the exact observed problem → resulting behavior.
2. Failing regression evidence, then passing evidence at the final source; command, exit status and scope. Classify fixtures/toolchain/environment failures without concealing them.
3. Feature keys actually registered/advertised; old/new-backend behavior; stubs removed only with live consumers.
4. Security/privacy and data-migration implications, unresolved decisions and tests not run.
5. App build/source/bundle/journal identity if launched; live behavior separately from compile/test proof.
6. Local integration status. Never imply main merge/push happened; only Claude/owner may do that.

Update this handoff, `IMPLEMENTATION.md`, the local decision-page prose, protocol/fixtures and relevant phase progress/stub inventory when implementation changes their truth. Keep historical failures and dated results. Do not update owner memory files or unrelated docs as a side effect.

Whole-plan Done requires the applicable backend phase DoDs, architecture§8, every mitigation's real regression, full native/platform gates, required live/load evidence and no remaining applicable stubs. If any gate is blocked/unrun, list the concrete remainder. Do not equate foundation code,71 focused tests, two fast model samples or a signed bundle with release completion.

## 10. Historical desktop task branches

All heads below are snapshots; use the preflight `for-each-ref` command for current values. Existing task branches are already integrated by patch/history where recorded. Do not cherry-pick them wholesale into current main and duplicate work.

| Branch (`codex/` prefix) | Purpose |
|---|---|
| desktop-reliability | Integration and local decision website |
| desktop-control | IPC/control isolation and prompt admission |
| desktop-resources | Bounded workers, storage, history and browser work |
| desktop-native | Primary native workspace, compact panel and chrome |
| desktop-load-completion | Dedicated lanes, overload/recovery and cancellation fixes |
| desktop-deadlines | Audited approval deadlines and real provider usage; mypy fix included |
| desktop-workspace | Sessions sidebar, inspector and approval-safe navigation |
| desktop-owner-auth | Canonical signatures and isolated native signing foundations |
| desktop-tasks-receipts | Reviewed sealed receipt/journal foundations; features off |
| desktop-test-fixtures | Parser samples outside the blocked install folder |
| desktop-handoff-docs | Website evidence/status corrections |
| desktop-main-compat | Merge from main; parent-bound parallel tool notifications |
| desktop-startup-diagnostics | Actionable audit-integrity startup error |
| desktop-browser-test-isolation | Copied temporary WebKit program; owner-home denial retained |
| desktop-multicall-replies | Complete model replies on every early continuation |
| desktop-scheduler-isolation | Private run ownership and shared resource caps |
| desktop-build-verification | Same-path native build/cache verification |

Latest native/task checkpoints (heads read from root `git for-each-ref`):

| Branch (`codex/` prefix) | Head | Purpose |
|---|---|---|
| desktop-build-verification | cb190e7 | Current same-path native candidate |
| desktop-workspace-layout | d6b9521 | Workspace sizing and chrome before hosting |
| desktop-composer-layout | 87e7b8c | Empty/resized native composer measurement |
| desktop-composer-proposals | ad52e4d | Proposal sizing independent of rendered bounds |
| desktop-chat-layout | be71e58 | Finished/timeline replies skip reveal measurements |
| desktop-local-animation | df71b6c | Timeline visual animation transaction scope |
| desktop-startup-animation-scope | b1b992c | Startup icon parent-transaction regression |
| desktop-card-animation-scope | 7efa08e | Active tool icon animation scope |
| desktop-workspace-settings | 7dc4085 | Toolbar route to inline workspace Settings |
| desktop-settings-routing | 046d13c | Guarded Settings menu and ⌘, routing |
| desktop-settings-inline-only | 5768940 | Remove standalone scene and legacy Settings window routes |
| desktop-settings-inline-tests | 1e7527a | Inline-only navigation/source-route regressions |
| desktop-workspace-viewport | 916596e | Opt-in numeric geometry/animation probe |
| desktop-steering-control | ad0b4aa | Existing CU feedback priority, test-only |

Refresh heads with `git for-each-ref --format='%(refname:short) %(objectname:short)' 'refs/heads/codex/desktop*'`.
