# 03 · Phase 2: Task identity, per-task receipts and persisted undo

Status: **draft for review**, 2026-10-23. Implements D-03, D-04 and D-05 of
`00-architecture.md` and builds X-6. This is the spine that P5 (steps, plan review), P6
(re-run, history, privacy) and P7 (edited copies) build on, so its contracts are written to stay
stable: later phases add fields and event families, they never rename or repurpose these.

Precedence: `CLAUDE.md` > `00-architecture.md` > this file > `handoff/requests/BACKEND.md` §R5.
Where this file differs from BACKEND.md §R5, this file wins (BACKEND.md predates D-03…D-05).

---

## 1. Outcome

After this phase the owner can:

- **See a receipt for every task.** It appears at the end of the run in the timeline, as a system
  notification when the panel is hidden, and in the receipt window. It is built only from host
  data: the file changes the engine made (with their outcome), every shell command with its full
  text, every approval the owner gave or refused, the notes and folders the task created, problems,
  counts and (when P1 is merged) token usage. The one-line sentence is built from counts only.
- **Browse Task History** (`task.list`): every task kept for the retention period (30 days by
  default; P6 lets the owner choose 7 / 30 / 90 days or forever), newest first, searchable by title.
- **Undo for 24 hours, across restarts.** Per file, per folder group, or the whole task, from the
  receipt and from the plan review result sheet ("Undo All", "Open Receipt"). Items moved to the
  Trash can be put back. Undo is refused, with a reason, unless the item is exactly as the task
  left it and its old place is empty, inside the folders the agent may change, and not blocked.
- **Trust the numbers.** Counts, outcomes and problems come from the engine's own results. Nothing
  the model writes can change them.

The model's existing one-hour `undo_token` for its own direct changes keeps working, now through
the same undo engine, and the receipt reflects it.

**`STUB(Txx)` markers removed** (all 10 R5 rows of `handoff/status/STUBS.md`, plus row 10, the
`PrivacySettingsPane.swift:207` marker that names both R5 and R12 and that STUBS.md lists under
R12: P2 narrows it to R12 and P6 WP6.10 removes it; paths under `ui/AIAgentUI/`, lines verified
on `redesign/main` d74e315):

| # | Marker | Removed in | Replaced by |
|---|---|---|---|
| 1 | `Services/Journal/UndoBackend.swift:36` (T01) | WP2.5 | `LiveUndoBackend` over `files.undo` / `task.receipt {check_undo}` |
| 2 | `Views/History/TaskHistoryModels.swift:6` (T10) | WP2.3 | `TaskHistoryStore` over `task.list` |
| 3 | `Views/History/TaskHistoryModels.swift:86` (T10) | WP2.3 | `TaskHistorySource.live` deleted; rows come from the store |
| 4 | `Views/History/TaskHistoryWindow.swift:8` (T10) | WP2.3 | live window (sidebar + `ReceiptView(.window)`) |
| 5 | `Views/History/TaskHistoryWindow.swift:194` (T10) | WP2.3 | live `TaskHistoryView` |
| 6 | `Views/Onboarding/OnboardingModel.swift:124` (T12) | WP2.3 | receipt row shown when the backend advertises receipts |
| 7 | `Views/Onboarding/OnboardingModel.swift:273` (T12) | WP2.3 | `OnboardingCapabilities.live` reads the negotiated features |
| 8 | `Views/Onboarding/OnboardingView.swift:184` (T12) | WP2.3 | same |
| 9 | `Views/PlanReview/PlanReviewSheets.swift:120` (T04) | WP2.5 | live "Undo All" and "Open Receipt" |
| 10 | `Views/Settings/PrivacySettingsPane.swift:207` (T11) | WP2.3 (narrowed, not removed) | read-only retention value from `task.list`; the marker now names **R12** only; P6 WP6.10 removes it with `privacy.set` |
| 11 | `Views/Timeline/TimelineNodeViews.swift:958` (T13) | WP2.3 | `TimelineReceiptSlot` receives live receipts |

After P2, STUBS.md shows R5 = 0 and R12 = 2.

---

## 2. Scope

**In scope**
- X-6 `TaskContext` ContextVar and task identity (`task_id`, `parent_task_id`, origin) for every
  `prompt` (D-03). The context carries the task's `recorder` and its `events` emitter (P2-D13).
- Request-scoped `task.started` / `task.updated` / `task.finished` events with `task_seq` (D-10),
  and `task_id` on the prompt's final `result`.
- A per-task step counter and `task_seq` allocator that P1 and P5 reuse (§6.2.2).
- An encrypted per-task receipt store on `SealedDocument` (X-1), with an encrypted index, caps,
  batching, crash recovery, retention purge at startup and every 6 h, and a retention port (D-04).
- Recording points: files apply and direct actions, shell decisions and ends, approvals (T0 port,
  `request_permission`, computer-use task approval, legacy destructive confirms), notes created by
  `manage_notes`, folders created by `files create_folder`.
- Persisted undo (D-05): fingerprints captured at change time, a no-clobber undo engine on the
  files engine, trash put-back, `files.undo`, `task.receipt {check_undo}`, and the model's token
  path re-routed through the same engine.
- `OperationJournal` events tagged with `task_id` and a byte offset for recovery.
- Swift: wire models and mapping, `TaskEventRouter`, live Task History, receipts at run end and in
  notifications, live undo, plan-review Undo All / Open Receipt, "Open in Terminal Tab" and
  "Created › Open" selection, the 11 stub removals.

**Out of scope**
- The retention **setting** UI and `privacy.get` / `privacy.set`, and `history.delete_all`: P6 (R12,
  D-17). P2 defines the `ReceiptRetentionPolicy` port and `ReceiptStore.delete_all()` they use.
- `shell.rerun` and `shell.history`: P6 (R8, D-14). P2 reserves `origin: "shell_rerun"` and stores
  full command text so P6 can read history from receipts.
- Step events and corrections (`step.*`, `prompt.steer`): P5 (R7, D-13). P2 provides the step
  counter and `TaskJournal.emit`.
- Plan pre-approval (`plan.approve`), `plan.ready`, `files.plan_update`: P5 (R4, D-12). P2 reserves
  `ApprovalEntry.via = "plan_review"`.
- Token usage collection: P1 (R6, D-16). P2 stores what P1 attaches (`TaskJournal.attach_usage`).
- Folder access list and read-only roots: P3 (R10, D-07). P2's undo checks read the current
  **write** roots through an injected callable that P3 rewires to `RootsProvider`.
- Edited copies (`files edit_copy`): P7. P2's `create` op kind and `CreatedEntry(kind="file")`
  are what P7 records.
- Computer-use guard-card decisions inside a live session: not recorded in receipts in v1
  (P2-D15). The computer-use protocol is not touched.
- Note edits and appends (only new notes are "created"): not recorded (P2-D20).

---

## 3. Preconditions

| Needed | From | Used for |
|---|---|---|
| `SealedDocument`, `SealedLoad` (X-1) | P0 WP0.2 | receipt files and index |
| Purpose-key derivation for `receipts` (D-09) | P0 (with X-1) | the receipt key |
| `IPCBridge.send_task_event` (X-2, request-scoped) | P0 | every `task.*` event |
| Error reasons helper (X-3) | P0 | `invalid_params`, `not_found`, `busy`, `store_unavailable` replies |
| `Clock` port (X-5) | P0 | wall time for windows, retention and timestamps; monotonic for budgets |
| `IPCApprovalPort` with `outcome_sink(outcome, request)` and step 10; `UsageMeter` and `_final_result` | P1 WP1.2, WP1.4 | approval receipt rows and events (§6.3.3), task usage (§6.2.4 item 14) |
| Always-blocked set in `_path_security.py` (X-7, D-07 hotfix) | P0 WP0.1 | the `blocked` undo reason |
| UI-only reachability test (X-9) | P0 | extended with `task.list`, `task.receipt`, `files.undo` |
| `docs/redesign-protocol.md` + doc test (X-10) | P0 | P2 wire section and examples |
| Swift: `IPCClient.backendFeatures`, `AppState.supportsBackendFeature(_:)`, `IPCRequestError.refused(reason:message:data:)` | P0 WP0.6 | feature gating; branching on `data.reason` |
| `IPCServer.advertise_feature(name)` | P0 WP0.4 | `system.task_events` |
| Baseline `poetry run pytest` green | — | record pass/skip counts in each PR |

**P0 names this spec uses** (P0 is canonical for X-1…X-10, A-13):

| Name | Component |
|---|---|
| `SealedDocument(path, key, aad, max_bytes)`, `.load() -> SealedLoad`, `.save(document) -> None` (raises `AdapterError`), `SealedLoad.state ∈ ok \| missing \| damaged`, `SealedLoad.document` | X-1 |
| `MemoryStore.purpose_key(purpose: KeyPurpose) -> bytes` (`hmac(master, b"<purpose>-key:v1")`) | D-09 |
| `IPCBridge.send_task_event(*, client, request_id, domain, action, payload, require_in_flight=True, task_seq=None) -> bool`, `release_task_events(request_id)` | X-2 |
| `reason_error(request_id, reason, message, *, extra=None) -> ErrorMessage`, `RequestRefused`, `refusal_error` in `contracts/types/ipc_errors.py` | X-3 |
| `Clock.wall_ms() -> int`, `Clock.monotonic_ms() -> int`; `SystemClock` (`agent_host/memory/clock.py`), `ManualClock` (`tests/support/clock.py`) | X-5 |
| `BlockedSet.match(path) -> BlockedEntry \| None`; the composed set from `composition.build_blocked_paths(config)`; `default_blocked_set()` | X-7 |
| `IPCClient.backendFeatures: Set<String>`, `IPCClient.supports(_:)`, `AppState.supportsBackendFeature(_:)` (Swift) | D-11 |
| `IPCRequestError.refused(reason:message:data:)`, `IPCRequestError.reason` (Swift) | D-24 |

**Features the app needs** (all advertised by `auth.hello`; none goes into
`requiredBackendFeatures`):

| Feature key | Advertised from | Enables |
|---|---|---|
| `system.task_events` | WP2.1 | `TaskEventRouter` (task ids for plan review, receipt fetch on finish) |
| `task.list` | WP2.3 | Task History, Privacy retention value |
| `task.receipt` | WP2.3 | receipts at run end / notification / window; Onboarding receipt row |
| `files.undo` | WP2.5 | live undo and `check_undo`; plan sheet Undo All |

---

## 4. Decisions applied

| Decision | How this phase applies it |
|---|---|
| D-03 | `task_id = "task-" + uuid4().hex` minted in `TaskJournal.begin` when a `prompt` task starts (P6 calls the same for `shell.rerun`). One task per request. A Plan Mode approval turn (`plan_mode_auto_execute`) gets `parent_task_id` = the planning task and `plan_id`, and inherits its title. X-6 lives in `contracts/types/task_context.py`, bound by the prompt task, read by deep code. |
| D-04 | Per-task `SealedDocument` files plus a sealed index under `receipts/`, purpose key `receipts`, AAD `receipt:v1:<task_id>` / `receipt-index:v1`. Command text stored in full inside the sealed file. Retention default `days30`, read through `ReceiptRetentionPolicy` by the purge job at startup and every 6 h. The sentence is built from counts only (Swift `ReceiptBuilder`, P2-D6). The audit log is unchanged and receives only ids, counts and enums. |
| D-05 | Undo records persist inside the receipt. Window = 24 h of `Clock` wall time from the change. Fingerprint captured at change time (dev, ino, size, mtime_ns, type; SHA-256 for regular files ≤ 256 MiB; child-name set and count ≤ 10,000 for folders, P2-D2). Original place must be empty, inside current write roots and not blocked. Undo runs on the files engine under its lock, never unlinks owner data (copy/create undo → Trash), supports trash put-back from the engine's trash candidates. Cap 2,000 undo records per task. `restarted` is gone (P2-D4). |
| D-09 | One sealed primitive; fail-closed typed loads; explicit `schema_version`. |
| D-10 | `task.*` are request-scoped: envelope id = the prompt's request id, no global `seq`, `task_seq` from 1, strictly increasing, shared with every request-scoped family of that task (P2-D13). |
| D-11 | Each surface is enabled only by its feature key; old backends keep today's honest states. |
| D-16 | `task.finished.usage` and `task.receipt.usage` carry P1's usage when attached; absent otherwise, never zero-filled. |
| D-21 | `task.list`, `task.receipt`, `files.undo` are IPC handlers only. The model's tool surface is unchanged (its `files` action `undo` with a token already exists and is not widened). |
| D-22 | `files.undo` writes an audit record before acting and refuses with `store_unavailable` if it can't. Purges and store damage are audited. No record contains a path, command text or title. |
| D-23 | §7 examples go into `docs/redesign-protocol.md` in the same commit that registers the handler. |
| D-24 | Errors use only `invalid_params`, `not_found`, `busy`, `store_unavailable`. |

**Spec-level decisions (P2-Dk)**

| Id | Decision | Rationale |
|---|---|---|
| P2-D1 | Adapters record host facts **directly** into the journal through `TaskContext.recorder` (reached via the ContextVar). Tool outputs never carry receipt data or undo references. The key `_host` is reserved and stripped from every execution result before formatting, history or IPC (defence in depth). | A cancelled or timed-out prompt abandons its `await`, but the worker thread keeps applying ops. Recording at the source captures those late changes. Nothing host-only exists in model-bound data, so nothing can leak. |
| P2-D2 | Folder fingerprint compares dev, ino, type, and the immediate-child name set (`.DS_Store` excluded) and count. A folder's own `st_size` / `st_mtime_ns` are recorded but **not compared**. | Finder rewrites `.DS_Store`, changing the folder's size and mtime. Comparing them makes any folder the owner merely opened un-undoable and breaks `tests/unit/test_files_fingerprint.py::test_undo_created_folder_after_finder_writes_ds_store` (Lane B M5). The child set already detects every add, remove and rename. See Proposed amendment A1. |
| P2-D3 | Regular files over 256 MiB, symlinks (plus a hash of the link target) and special files are undoable on stat identity alone. A capture that fails because the item vanished, changed during hashing, or hit an I/O error is `changed`. A capture refused with `PermissionError` (macOS privacy protection, for example `~/.Trash` when the backend lacks Full Disk Access) is `blocked`. A capture that runs out of hash budget is `too_large`. At undo time a `PermissionError` is `failed/permission` (retryable), never a permanent reason. | D-05 asks for SHA-256 only up to 256 MiB. Failing safe is honest: an item that can't be fingerprinted can't be proven unchanged. `blocked` tells the owner the place is protected rather than claiming the item changed. |
| P2-D4 | The undo reason `restarted` does not exist. A new reason `interrupted` marks ops that crash recovery found in the `OperationJournal` but whose undo record never reached disk. | Records persist, so a restart alone never makes an op un-undoable. An op that happened just before a crash has no recorded fingerprint, and re-fingerprinting later could bless the owner's later edits. Additive; see Proposed amendment A2. |
| P2-D5 | Request-scoped `task.*` events carry ids, enums, counts and timestamps only: no title, no path, no command text. | `OutboundMessageQueue.prepare_payload` (`core/reliability.py:458-497`) journals every request-scoped payload in plaintext to `reliability/ipc_outbox.jsonl`. Owner text belongs only in sealed receipts and in RPC replies. |
| P2-D6 | The backend sends counts and the authoritative outcome; Swift's `ReceiptBuilder` builds the sentence **with the host outcome** and, when operations were truncated, from host counts. | One copy source (Receipt.copy.md lives in Swift). The badge and the sentence can never disagree. |
| P2-D7 | Outcome rules are fixed in §6.2.1 `compute_outcome`: an owner-denied card is not a failure; direct-action errors the model sees and retries are not recorded; `undone` latches once set. | Outcomes must be stable and predictable from host facts. |
| P2-D8 | The wire op status `cantUndo` is derived, never stored: a `done` op reads `cantUndo` when its spec was not undoable at record time (any reason), its window has passed, or an owner undo was refused for a permanent reason (`changed`, `expired`, `too_large`, `cap`, `interrupted`). Refusals at undo time for `occupied`, `outside_roots` or `blocked` leave the op `done`, with `undo.state = "unavailable"`, so the owner can fix the cause and retry. | Matches the Swift read model, where `.cantUndo` rows have no button. |
| P2-D9 | The model's `undo_token` stays in memory, one hour (monotonic), direct actions only, capped at 200, as today. It executes through `UndoEngine` with the full D-05 check, marks the origin op undone, and records the reversal as an op of the current task. | No widening of the model's capability (D-21), one undo implementation, receipts stay truthful. |
| P2-D10 | The undo act holds directory fds and renames with `renameatx_np(..., RENAME_EXCL)`. Across volumes it copies into an exclusive temp name in the held destination directory, verifies it, renames it exclusively into place, and only then removes the source (move semantics). | Closes the occupancy race and parent-path swaps after validation. Verified on this machine: `renameatx_np` with held dir fds lands in the original directory even after its path is swapped for a symlink, and `RENAME_EXCL` refuses existing files and folders (`EEXIST`). |
| P2-D11 | `check_undo` runs the **quick** check (stat identity, child set, roots, blocked, occupancy; no content hash) within 2 s. The **full** check (adds SHA-256) runs under the engine lock immediately before each act. | The full check can read gigabytes; the receipt must open fast. The act is still guarded by the full check. |
| P2-D12 | A "step" is a tool-call ordinal (1-based) allocated by `TaskJournal.next_step(task_id)` when the orchestrator dispatches a schema-valid tool call: after the `request_permission` branch and the Plan Mode discovery-budget check (`orchestrator.py:1592`), immediately before dispatch. `request_permission`, validation failures and refused calls are not steps (P5-D5). P5's `step.*` events use the same counter: P5's `StepTracker.begin` replaces the bare `next_step` call and calls it itself, so there is one allocation per step. | Problems, approvals and "stopped at step N" need a stable host index now, equal to the step the app shows. |
| P2-D13 | `task_seq` is allocated by `TaskJournal.emit()` under a per-task async send lock and passed to P0's `send_task_event(..., task_seq=n)` (P0-D17). Every request-scoped family of a task (P1 `approval.*`, P5 `step.*` and `plan.*`, P7 `doc.*`) must send through `emit()`, reached from deep code as `current_task().events` (the `TaskEvents` port). | One allocator gives strict ordering on the wire even when an amendment races the finish, and survives the task's end (amendments). |
| P2-D14 | A receipt that can't be written never blocks or fails a task. It stays in memory (bounded), is retried at each flush, is marked `saved: false` on the wire and gets problem `receipt_not_saved`. | The audit log is the security record; receipts are the owner's convenience record. |
| P2-D15 | Computer-use guard-card decisions inside a session are not receipt approvals in v1. The computer-use task approval (the chat card before a session starts) is. | CLAUDE.md fixes the live loop; P2 must not touch it. |
| P2-D16 | Hashing happens in the files worker thread, immediately after each op, under `FileChanges.lock`, bounded per files call to 4 GiB and 20 s of monotonic time. | Off the event loop; chains like "move A→B, rename B→C" in one plan stay undoable newest-first; within the 120 s tool timeout. |
| P2-D17 | `files.undo` needs no owner auth and no card (C9). It is audited before acting. | It only reverses recorded changes, sandboxed, no clobber, Trash-only. |
| P2-D18 | A disconnect ends the task as `failed` with problem `disconnected`, not `stoppedByYou`. Only `cancel` from the owning client is "stopped by you". | An app crash is not an owner decision. |
| P2-D19 | Caps (§6.1.2 `ReceiptLimits`): 10,000 recorded ops per task (beyond: counted only), 2,000 undo records (D-05), 500 commands, 500 approvals, 500 created, 200 problems, 4,096 characters per command, 20,000 receipts in total. | Bounded file sizes (16 MiB) and index (16 MiB). |
| P2-D20 | Only **new** notes are "created" items. Appending to an existing note is not recorded in P2. | R11 (P6) owns note metadata; appends have no undo. |
| P2-D21 | Crash recovery reconciles an interrupted task with the `OperationJournal` tail from the byte offset stored in its receipt at start. | Counts stay truthful after a crash, within at most one flush interval of loss. |

---

## 5. Current code (verified)

Lines are against `redesign/main` (backend unchanged since `c4dc0b3`).

| Path:line | What it does today |
|---|---|
| `agent_host/core/reliability.py:621-633` | `OperationJournal.record(event)`: appends plaintext JSONL with `event_id`, `timestamp`; no task id; no position API. |
| `agent_host/core/reliability.py:149-180` | `run_with_prompt_timeout`: runs the awaitable in the **current** task; on expiry it cancels that task, so `process_prompt`'s `except asyncio.CancelledError` runs on timeouts too. |
| `agent_host/core/reliability.py:458-497` | `OutboundMessageQueue.prepare_payload`: journals every request-scoped payload in plaintext (P2-D5). |
| `agent_host/adapters/tools/files/undo.py:12-18` | `UndoRecord(action, path, original, fingerprint, expires)`. |
| `agent_host/adapters/tools/files/undo.py:27-66` | `fingerprint(path)`: recursive tree digest, `.DS_Store` ignored, folder times excluded, ≤ 200,000 entries. Used by plan snapshots (`changes.py:73-81, 140-143`). |
| `agent_host/adapters/tools/files/undo.py:69-92` | `UndoStore`: in memory, 200 records, 1 h `time.monotonic()`, re-fingerprints on `get`. |
| `agent_host/adapters/tools/files/changes.py:33-44` | `FileChanges`: builder, engine, `UndoStore`, `threading.RLock` `lock`, plan snapshots, completed-apply cache. |
| `agent_host/adapters/tools/files/changes.py:133-157` | `apply`: idempotent replay from `completed`; digest check; snapshot re-check; `engine.execute`; no undo records. |
| `agent_host/adapters/tools/files/changes.py:185-236` | `direct`: `create_folder` (journal + mkdir + undo token), single-file `rename` / `copy` via engine helpers + undo token. |
| `agent_host/adapters/tools/files/changes.py:238-268` | `reverse(token)`: validates current path against roots (so a trashed item can't be put back); rename back via `_apply_move_rename`, else trash. |
| `agent_host/adapters/tools/files/operation_engine.py:135-145` | `_journal(event)`: cancellation check on `before*` phases, then `OperationJournal.record({"tool": "files", ...})`. |
| `agent_host/adapters/tools/files/operation_engine.py:151-162` | `_trash_directory_candidates(src_path)`: `[trash override or ~/.Trash, <root containing src>/.ai-agent-trash]`. |
| `agent_host/adapters/tools/files/operation_engine.py:182-216` | `_move_path_to_trash`: tries candidates in order; `shutil.move` (cross-device copy + delete). |
| `agent_host/adapters/tools/files/operation_engine.py:305-642` | `_execute_inner`: per-op loop over `results` (list at `:407`), re-validates paths, catches per-op errors into result entries (message only, no errno), builds `result_payload` (`:618`). |
| `agent_host/adapters/tools/files/operation_engine.py:648-768` | `_apply_move_rename`: overwrite cleanup to Trash, move, verify; entry has `overwritten_destination[_trashed_to]`. |
| `agent_host/adapters/tools/files/operation_engine.py:770-897` | `_apply_copy`: same shape for copies. |
| `agent_host/adapters/tools/files/operation_engine.py:899-996` | `_apply_delete`: trash only; entry has `trash_path`; trash failure is a result, never a hard delete. |
| `agent_host/adapters/tools/files/operation_engine.py:999-1015` | `_OpError(message, error_type, retryable)`. |
| `agent_host/adapters/tools/files/plugin.py:108-139` | `FilesPlugin.__init__`: roots, `FileChanges`, trash override, `_permit` / `_revoked` ContextVars (rely on `asyncio.to_thread` copying context). |
| `agent_host/adapters/tools/files/plugin.py:189-222` | `execute_scoped`: apply card via `ctx.request_approval`, then `ctx.execute` with a revocation event. |
| `agent_host/adapters/tools/files/plugin.py:224-241` | Mutating actions run under `self.changes.lock`. |
| `agent_host/core/services/runtime_services.py:179-235` | `run_blocking_with_timeout` uses `asyncio.to_thread` (context copied into workers). |
| `agent_host/core/handlers/infrastructure.py:557-614` | `_run_prompt_with_timeout` wraps `orchestrator.process_prompt` in `run_with_prompt_timeout`; on `TimeoutError` sends `REQUEST_TIMEOUT`. Task tracked at `:603-612`. |
| `agent_host/core/handlers/infrastructure.py:621-676` | `handle_cancel`: marks cancelled, denies pending confirmations, `task.cancel()`. |
| `agent_host/core/handlers/infrastructure.py:1586-1604` | `handle_client_disconnect`: CU brake, then `runtime.cancel_requests_for_client`. |
| `agent_host/core/orchestrator.py:525` | `process_prompt` entry. |
| `agent_host/core/orchestrator.py:646-664` | `plan_mode_auto_execute` (Plan approval turn) switches to Direct. |
| `agent_host/core/orchestrator.py:997-1010` | Tool-chain loop head (`chain_depth`), in-flight check. |
| `agent_host/core/orchestrator.py:1539` | `model_content = self._model_content_for_tool_call(...)`: the tool call is accepted. |
| `agent_host/core/orchestrator.py:295-436` | `_handle_permission_request`: `request_permission` card, granted / denied / timeout. |
| `agent_host/core/orchestrator.py:1605-1720` | Destructive / computer-use task approval via `_pending_tool_confirmations`. |
| `agent_host/core/orchestrator.py:2342-2367` | Files branch: `execute_scoped` with `FileToolContext`. |
| `agent_host/core/orchestrator.py:2368-2372` | Late tool response for an inactive request → `return` (the result is dropped). |
| `agent_host/core/orchestrator.py:2408-2445` | `_format_tool_execution_output`; Plan Mode `propose` → `_plan_mode_sessions_with_plan[session_id]` (`:2419`), `plan_ready` status. |
| `agent_host/core/orchestrator.py:2484-2509, 2552-2575, 748, 845, 1294, 1397` | Every final `ResultMessage.create` of a prompt. |
| `agent_host/core/orchestrator.py:2513-2533` | The raw `execution["output"]` becomes the model's function response. |
| `agent_host/core/orchestrator.py:2614-2672` | `CancelledError` and error branches (send error, no re-raise except cancel). |
| `agent_host/core/services/prompt_service.py:260-269` | `_format_tool_execution_output` → `response_formatter.format_tool_execution_output`. |
| `agent_host/response_formatter.py:377-409` | `_format_files`: "Undo token: `…` (1 hour)". |
| `agent_host/tools/executor.py:134-148, 263-300` | Idempotency replay; result envelope duplicates `output` in `envelope.output`. |
| `agent_host/adapters/ipc_approval.py:48-95` | `_ask` (card, wait, timeout → deny) and `_decide`. |
| `agent_host/adapters/tools/shell/plugin.py:323-408` | `_run`: classify → plan → `_approve` (`:363`) → `_audit_decision` (`:365`) → run → `_audit_done` (`:405`). |
| `agent_host/adapters/tools/shell/plugin.py:510-534` | `_approve`: card `title="Run command"`, `detail=plan.executed`. |
| `agent_host/adapters/tools/manage_notes/handler.py:96-122` | `_handle_create` with `target == "new_tab"` → `create_note` → `{title, note_id}`. |
| `agent_host/contracts/types/ipc_messages.py:325-347` | `ResultMessage.create(request_id, content, tool_calls)`. |
| `agent_host/contracts/types/ipc_messages.py:516-533` | `SystemMessage.lifecycle_event(request_id, domain, action, payload)`. |
| `agent_host/core/services/ipc_bridge.py:107-152` | `send_request_message(require_in_flight)` → outbox → `client.send`. |
| `agent_host/ipc/server.py:288-298` | `_auth_feature_list`: hard-coded event families plus handler names. |
| `agent_host/main.py:301-313` | Reliability objects incl. `OperationJournal(reliability_root / "operation_journal.jsonl")`. |
| `agent_host/main.py:410-416, 516-569, 589-620, 788-834, 925, 967-990` | IPC bridge, approval wiring, orchestrator, infra handlers, handler registration, server start, shutdown. `main.py` must stay < 1,500 lines (`test_main_py_line_count_under_threshold`; 1,395 today). |
| `agent_host/composition.py:17-84, 109-123, 126-213` | Executor builder, approval wiring, shell wiring. |
| `tests/unit/test_files_changes.py:45-60, 163-182, 248-257` | Token undo, refusal on later changes, "expired" after 3601 s via `undo.time.monotonic`. |
| `tests/unit/test_files_fingerprint.py:101-113` | Folder undo after `.DS_Store`; refused once it holds owner files ("changed after"). |

---

## 6. Design

### 6.1 Contracts (Ring 0)

All files below are stdlib-only and import nothing outside `agent_host.contracts`
(`test_architecture_rules.py::TestContractsImportRules`).

#### 6.1.1 `agent_host/contracts/types/task_context.py` (X-6)

```python
"""Task identity for one owner request (D-03, X-6). Stdlib only.

The prompt task binds a TaskContext; asyncio.to_thread and create_task copy it, so deep code
(files worker threads, the approval port, the shell and notes plugins) reads it without any
signature change. Nothing in the model's reach can set or read it.
"""

from __future__ import annotations

import re
import uuid
from contextvars import ContextVar, Token
from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Final, Literal

if TYPE_CHECKING:
    from agent_host.contracts.ports.task_recorder import TaskEvents, TaskRecorder

TASK_ID_PATTERN: Final = re.compile(r"^task-[0-9a-f]{32}$")
TaskOrigin = Literal["prompt", "shell_rerun"]


def new_task_id() -> str:
    """The only way a task id is made (D-03): never from model or app input."""
    return "task-" + uuid.uuid4().hex


def is_task_id(value: object) -> bool:
    return isinstance(value, str) and TASK_ID_PATTERN.fullmatch(value) is not None


@dataclass(frozen=True)
class TaskContext:
    task_id: str
    request_id: str
    session_id: str
    origin: TaskOrigin
    started_at_ms: int
    # None when receipts are not wired (tests, iOS proxy paths): recording is skipped.
    recorder: TaskRecorder | None = field(default=None, compare=False, repr=False)
    # The task's request-scoped event emitter (P2-D13; requested by P1, P5, P7). None when
    # unwired: callers then fall back to the bridge or skip the event.
    events: TaskEvents | None = field(default=None, compare=False, repr=False)


_CURRENT_TASK: ContextVar[TaskContext | None] = ContextVar(
    "agent_host_current_task", default=None
)


def current_task() -> TaskContext | None:
    return _CURRENT_TASK.get()


def bind_task(context: TaskContext) -> Token[TaskContext | None]:
    return _CURRENT_TASK.set(context)


def reset_task(token: Token[TaskContext | None]) -> None:
    _CURRENT_TASK.reset(token)
```

#### 6.1.2 `agent_host/contracts/types/receipts.py`

```python
"""Receipt, file-operation and undo value types (D-04, D-05). Stdlib only."""

from __future__ import annotations

import uuid
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Final, Literal

TaskOutcome = Literal["succeeded", "partlySucceeded", "failed", "stoppedByYou", "undone"]
TaskState = Literal["running", "finished"]
# How the prompt task ended; "running" until finish().
TaskEnding = Literal[
    "running", "completed", "cancelled", "timed_out", "disconnected", "interrupted",
]
# Set by the orchestrator's error branches; "step_timeout" is RequestTimeoutError (a model,
# tool or database call that ran past its own timeout).
TerminalError = Literal["step_timeout", "rate_limited", "model_error", "malformed_response",
                        "internal"]
FileOpKind = Literal["move", "rename", "copy", "trash", "create"]
FileOpStatus = Literal["done", "skipped", "locked", "kept", "undone"]          # persisted
WireOpStatus = Literal["done", "skipped", "locked", "kept", "undone", "cantUndo"]  # on the wire
OpCause = Literal["op", "overwrite", "model_undo"]
UndoAction = Literal["move_back", "to_trash", "put_back"]
UndoReason = Literal["changed", "occupied", "expired", "outside_roots", "blocked", "too_large",
                     "cap", "interrupted"]
PERMANENT_UNDO_REASONS: Final = frozenset({"changed", "expired", "too_large", "cap",
                                           "interrupted"})
UndoWireState = Literal["available", "unavailable", "undone", "unknown"]
UndoFailure = Literal["permission", "disk_full", "io"]
UndoActor = Literal["owner", "model"]
EntryKind = Literal["file", "dir", "link", "other"]
CommandStatus = Literal["running", "ok", "fail", "stopped", "denied", "notRun"]
CommandDecision = Literal["auto_read_only", "allow_store", "once", "always", "deny", "refused",
                          "plan_mode_blocked", "no_engine", "classifier_error"]
ApprovalWireDecision = Literal["once", "always", "deny", "timeout"]
# ApprovalVia is P1's (contracts/types/approval.py): "card" | "stop" | "host" | "plan_review".
# Receipts import it; there is no second definition.
CreatedKind = Literal["note", "folder", "file"]
ProblemKind = Literal["fail", "warn", "stopped", "denied"]
ProblemCode = Literal[
    "interrupted", "timed_out", "disconnected", "model_error", "rate_limited", "internal",
    "changed_since_plan", "not_found", "permission", "conflict", "trash_failed", "disk_full",
    "lost_access", "outside_roots", "op_failed", "receipt_not_saved", "ops_truncated",
]
ReceiptRetention = Literal["days7", "days30", "days90", "forever"]

RETENTION_DAYS: Final[Mapping[str, int | None]] = {
    "days7": 7, "days30": 30, "days90": 90, "forever": None,
}
DEFAULT_RECEIPT_RETENTION: Final[ReceiptRetention] = "days30"
UNDO_WINDOW_MS: Final = 24 * 60 * 60 * 1000
RECEIPT_SCHEMA_VERSION: Final = 1


class ReceiptLimits:
    """Hard caps (P2-D19). Class attributes so tests can read them; never mutated."""

    MAX_OPS_RECORDED: Final = 10_000
    MAX_UNDO_RECORDS: Final = 2_000          # D-05
    MAX_COMMANDS: Final = 500
    MAX_COMMAND_CHARS: Final = 4_096
    MAX_APPROVALS: Final = 500
    MAX_CREATED: Final = 500
    MAX_PROBLEMS: Final = 200
    MAX_TITLE_CHARS: Final = 80
    MAX_NAME_CHARS: Final = 120
    MAX_RECEIPTS: Final = 20_000
    TASK_FILE_MAX_BYTES: Final = 16 * 1024 * 1024
    INDEX_MAX_BYTES: Final = 16 * 1024 * 1024
    HASH_MAX_FILE_BYTES: Final = 256 * 1024 * 1024   # D-05
    HASH_BUDGET_BYTES: Final = 4 * 1024 * 1024 * 1024  # per files call (P2-D16)
    HASH_BUDGET_SECONDS: Final = 20.0
    FOLDER_CHILDREN_CAP: Final = 10_000      # D-05
    CHECK_UNDO_SECONDS: Final = 2.0          # P2-D11
    FILES_UNDO_MAX_OPS: Final = 2_000
    TASK_LIST_MAX: Final = 100
    TASK_LIST_DEFAULT: Final = 50


def new_op_id() -> str:
    return "op-" + uuid.uuid4().hex


def new_problem_id() -> str:
    return "problem-" + uuid.uuid4().hex


@dataclass(frozen=True)
class UndoFingerprint:
    """State of one item as the task left it (D-05). Content hashes, never content."""

    kind: EntryKind
    dev: int
    ino: int
    size: int
    mtime_ns: int
    sha256: str | None = None              # regular files <= HASH_MAX_FILE_BYTES
    child_count: int | None = None         # folders; .DS_Store excluded
    child_names_sha256: str | None = None  # folders; sha256("\0".join(sorted(names)))
    link_target_sha256: str | None = None  # symlinks


@dataclass(frozen=True)
class UndoRefusal:
    reason: UndoReason
    at_ms: int


@dataclass(frozen=True)
class UndoSpec:
    """How to reverse one op, captured at change time. Persisted in the sealed receipt."""

    action: UndoAction
    path: str                      # where the item is now (as the task left it)
    original: str | None           # where undo puts it back; None for to_trash
    fingerprint: UndoFingerprint | None
    until_ms: int                  # change time + UNDO_WINDOW_MS (wall clock)
    # Set at record time only: changed / blocked / too_large / cap / interrupted.
    not_undoable: UndoReason | None = None


@dataclass(frozen=True)
class FileOpEntry:
    op_id: str
    seq: int                       # per-task recording order, 1-based; undo runs newest first
    kind: FileOpKind
    source: str
    destination: str
    status: FileOpStatus
    at_ms: int
    step: int
    cause: OpCause = "op"
    plan_id: str | None = None
    plan_index: int | None = None
    direct_action: str | None = None         # create_folder | rename | copy | undo
    problem: ProblemCode | None = None       # for skipped / locked / kept
    undo: UndoSpec | None = None             # None for skipped / locked / kept
    refusal: UndoRefusal | None = None       # last owner-undo refusal (permanent reasons only)
    undone_at_ms: int | None = None
    undone_by: UndoActor | None = None
    trashed_to: str | None = None            # where an undo of copy/create put the item


@dataclass(frozen=True)
class CommandEntry:
    run_id: str
    # The normalised model command (the shell plugin's `_Plan.command`), never the display,
    # hardened or sudo form: P6's shell.rerun re-classifies exactly this text (requested by P6).
    # <= MAX_COMMAND_CHARS, sealed only.
    command: str
    command_truncated: bool
    cwd: str
    decision: CommandDecision
    status: CommandStatus
    step: int
    started_at_ms: int
    background: bool = False
    exit_code: int | None = None
    duration_ms: int | None = None
    note: str | None = None        # host template text only
    timeout_s: int | None = None   # the run's timeout (P6 re-runs with it; requested by P6)
    timed_out: bool = False        # set by finish_command (requested by P6)
    rerun_of: str | None = None    # run_id this command re-ran (P6 ShellToolContext.rerun_of)


@dataclass(frozen=True)
class CommandUpdate:
    status: CommandStatus
    exit_code: int | None
    duration_ms: int
    note: str | None
    timed_out: bool = False


@dataclass(frozen=True)
class CommandHistoryEntry:
    """One command as `shell.history` lists it (requested by P6). Built from a receipt's
    CommandEntry plus its task's ids; `command` is never shown to the model again."""

    run_id: str
    task_id: str
    session_id: str
    command: str
    cwd: str
    started_at_ms: int
    duration_ms: int
    exit_code: int | None
    timed_out: bool
    stopped: bool                  # status == "stopped"
    refused: bool                  # status == "notRun"
    denied: bool                   # status == "denied"
    background: bool
    timeout_s: int
    rerun_of: str | None


@dataclass(frozen=True)
class CommandPage:
    entries: tuple[CommandHistoryEntry, ...]
    next_before_ms: int | None    # pass back as before_ms; None = no older entries
    unreadable_tasks: int         # damaged receipt files skipped (count only)


@dataclass(frozen=True)
class ApprovalEntry:
    approval_id: str               # "approval-<uuid>"
    tool: str                      # tool name (host enum)
    risk: Literal["low", "medium", "high"]
    what: str                      # host-built card title, sanitised, <= MAX_NAME_CHARS
    decision: ApprovalWireDecision
    auto_denied: bool              # denied without an owner answer (undelivered, disconnect)
    via_owner_auth: bool
    via: ApprovalVia
    at_ms: int
    step: int


@dataclass(frozen=True)
class CreatedEntry:
    kind: CreatedKind
    name: str                      # sanitised display name, <= MAX_NAME_CHARS
    location: str                  # parent folder path, or "Notes"
    detail: str                    # host template ("New folder", "New note")
    at_ms: int
    step: int
    note_id: str | None = None
    session_id: str | None = None
    op_id: str | None = None
    path: str | None = None


@dataclass(frozen=True)
class ProblemEntry:
    problem_id: str
    code: ProblemCode
    step: int
    count: int                     # how many items this problem covers (>= 1)
    path: str | None = None        # first affected path (host data)


@dataclass(frozen=True)
class TaskCounts:
    planned: int = 0
    performed: int = 0
    moved: int = 0
    renamed: int = 0
    copied: int = 0
    trashed: int = 0
    created: int = 0
    skipped: int = 0
    locked: int = 0
    kept: int = 0
    folders: int = 0
    undone: int = 0
    undo_eligible: int = 0
    commands: int = 0
    commands_failed: int = 0
    approvals: int = 0
    approvals_denied: int = 0
    notes_created: int = 0
    problems: int = 0
    failed_calls: int = 0


@dataclass(frozen=True)
class TaskSummary:
    """One index row (task.list)."""

    task_id: str
    origin: Literal["prompt", "shell_rerun"]
    parent_task_id: str | None
    session_id: str
    title: str
    mode: Literal["direct", "plan", "teacher"]
    state: TaskState
    outcome: TaskOutcome | None
    started_at_ms: int
    ended_at_ms: int | None
    undone_at_ms: int | None
    stopped_at_step: int | None
    first_problem: ProblemCode | None
    counts: TaskCounts


@dataclass(frozen=True)
class ReceiptRecord:
    """The whole sealed receipt of one task (schema_version 1)."""

    schema_version: int
    task_id: str
    origin: Literal["prompt", "shell_rerun"]
    parent_task_id: str | None
    plan_ids: tuple[str, ...]
    request_id: str
    session_id: str
    title: str
    mode: Literal["direct", "plan", "teacher"]
    deep_think: bool
    state: TaskState
    ending: TaskEnding
    terminal_error: TerminalError | None
    started_at_ms: int
    ended_at_ms: int | None
    undone_at_ms: int | None
    stopped_at_step: int | None
    oplog_offset: int | None
    last_write_ms: int
    ops: tuple[FileOpEntry, ...]
    ops_dropped: int
    undo_records: int
    commands: tuple[CommandEntry, ...]
    commands_dropped: int
    approvals: tuple[ApprovalEntry, ...]
    approvals_dropped: int
    created: tuple[CreatedEntry, ...]
    created_dropped: int
    problems: tuple[ProblemEntry, ...]
    counts: TaskCounts
    usage: Mapping[str, int | float | str | bool | None] | None
```

#### 6.1.3 Ports

`agent_host/contracts/ports/task_recorder.py`:

```python
class TaskRecorder(Protocol):
    """Thread-safe, non-blocking sink for host facts about one task (D-04, P2-D1).

    Every method may be called from the event loop or from a worker thread. None of them
    raises: a failure is logged and the receipt is marked degraded. Entries for an unknown
    task_id are dropped with a warning.
    """

    def reserve_undo_slot(self, task_id: str) -> bool: ...        # False after 2,000
    def count_planned(self, task_id: str, count: int) -> None: ...
    def count_failed_call(self, task_id: str) -> None: ...
    def record_file_ops(self, task_id: str, entries: Sequence[FileOpEntry]) -> None: ...
    def record_command(self, task_id: str, entry: CommandEntry) -> None: ...
    def finish_command(self, task_id: str, run_id: str, update: CommandUpdate) -> None: ...
    def record_approval(self, task_id: str, entry: ApprovalEntry) -> None: ...
    def record_created(self, task_id: str, entry: CreatedEntry) -> None: ...
    def record_problem(self, task_id: str, code: ProblemCode, *, path: str | None = None,
                       count: int = 1) -> None: ...
    def mark_undone(self, task_id: str, op_id: str, *, by: UndoActor, at_ms: int,
                    trashed_to: str | None) -> None: ...
    def current_step(self, task_id: str) -> int: ...
    def writer(self, task_id: str) -> AbstractContextManager[None]: ...
```

```python
class TaskEvents(Protocol):
    """Request-scoped events of one task (P2-D13). Event loop only. TaskJournal implements it;
    TaskContext.events points at it. Adds task_id, allocates task_seq, never raises."""

    async def emit(self, task_id: str, domain: str, action: str,
                   payload: Mapping[str, object], *, require_in_flight: bool) -> bool: ...
```

`writer()` counts open writers for a task: `finish()` waits (bounded) for zero (§6.2.2 step F2).
`record_file_ops` assigns each entry's `seq` itself (callers pass `seq=0`; the journal stores
`dataclasses.replace(entry, seq=n)`), so the recording order is the journal's, across threads.

`agent_host/contracts/ports/receipt_store.py`:

```python
LoadState = Literal["ok", "missing", "damaged", "unsupported"]


@dataclass(frozen=True)
class ReceiptLoad:
    state: LoadState
    record: ReceiptRecord | None = None


@dataclass(frozen=True)
class ReceiptIndexLoad:
    state: LoadState
    entries: tuple[TaskSummary, ...] = ()


class ReceiptStore(Protocol):
    """Sealed persistence for receipts. Loads never raise; writes raise AdapterError."""

    def load_index(self) -> ReceiptIndexLoad: ...
    def save_index(self, entries: Sequence[TaskSummary]) -> None: ...
    def load(self, task_id: str) -> ReceiptLoad: ...
    def save(self, record: ReceiptRecord) -> None: ...
    def delete(self, task_id: str) -> None: ...
    def stored_task_ids(self) -> tuple[str, ...]: ...      # file names on disk, validated
    def file_mtime_ms(self, task_id: str) -> int | None: ...
    def delete_all(self) -> int: ...                       # P6 history.delete_all
```

`agent_host/contracts/ports/receipt_retention.py`:

```python
class ReceiptRetentionPolicy(Protocol):
    """The owner's receipt retention (D-04). P6 implements it over privacy.bin (R12)."""

    def current(self) -> ReceiptRetention: ...

    def suspended(self) -> bool:
        """True while the settings store is damaged: purge nothing until the owner chooses
        again (P6-D15; requested by P6)."""
        ...


class FixedReceiptRetention:
    """Default until P6: always the given value, never suspended."""

    def __init__(self, value: ReceiptRetention = DEFAULT_RECEIPT_RETENTION) -> None:
        self._value: ReceiptRetention = value

    def current(self) -> ReceiptRetention:
        return self._value

    def suspended(self) -> bool:
        return False
```

`agent_host/contracts/ports/file_undo.py`:

```python
@dataclass(frozen=True)
class UndoCheck:
    state: Literal["available", "unavailable", "unknown"]
    reason: UndoReason | None = None


@dataclass(frozen=True)
class UndoAttempt:
    outcome: Literal["undone", "cant_undo", "failed"]
    reason: UndoReason | None = None        # with cant_undo
    failure: UndoFailure | None = None      # with failed
    trashed_to: str | None = None           # to_trash actions


class FileUndoPort(Protocol):
    """Undo on the files engine (D-05). Synchronous; call from a worker thread."""

    def quick_check_many(self, specs: Sequence[tuple[str, UndoSpec]], *, now_ms: int,
                         budget_s: float) -> dict[str, UndoCheck]: ...
    def undo(self, spec: UndoSpec, *, now_ms: int, task_id: str, op_id: str) -> UndoAttempt: ...
```

### 6.2 Core (Ring 1)

#### 6.2.1 `agent_host/core/services/receipt_rules.py` (pure)

No I/O, no clock reads: `now_ms` is always a parameter. Functions:

| Signature | Behaviour |
|---|---|
| `sanitize_display(text: str, *, max_chars: int) -> str` | Replace C0/C1 controls with U+FFFD; escape `Cf` characters (bidi, zero-width, BOM) as `\uXXXX` like `changes._display`; truncate to `max_chars` grapheme-safe (`unicodedata` combining check) with "…". |
| `title_from_prompt(prompt: str) -> str` | First non-blank line, stripped, `sanitize_display(max_chars=80)`; empty → `"Untitled task"`. |
| `display_name(path: str) -> str` | `sanitize_display(PurePath(path).name or path, max_chars=120)`. |
| `apply_op_to_counts(counts, entry, *, new: bool) -> TaskCounts` | Incremental counts for one recorded op (table below). |
| `wire_op_status(entry, *, now_ms) -> WireOpStatus` | §7.4. |
| `undo_wire(entry, *, now_ms, check: UndoCheck \| None, checked_at_ms: int \| None, running: bool) -> dict \| None` | §7.4. |
| `undo_eligible_count(ops, *, now_ms) -> int` | Performed, `status == "done"`, `undo.not_undoable is None`, `now_ms <= until_ms`, no refusal. |
| `compute_outcome(record, *, now_ms) -> TaskOutcome \| None` | Below. |
| `problem_copy(code, *, name, folder, count) -> tuple[ProblemKind, str, str]` | §7.5 table: kind, title, text. |
| `op_note(entry) -> str \| None` | §7.5 op notes for skipped / locked / kept. |
| `project_receipt(record, *, now_ms, checks, checked_at_ms, saved, include_undo) -> dict[str, object]` | Wire `task.receipt` payload (§7.2.2); with `include_undo=False` every `undo` is null, statuses are the persisted ones and `undo_eligible` is 0. |
| `project_summary(summary, *, now_ms, include_undo) -> dict[str, object]` | Wire `task.list` row. |
| `event_counts(counts, *, ops, now_ms, include_undo) -> dict[str, int]` | `counts` with `undo_eligible` recomputed (0 when `include_undo` is false). |

**Counts** (`apply_op_to_counts`; the stored counts are exact even when entries are dropped):

| Field | Increments when |
|---|---|
| `planned` | `count_planned(n)`: ops of an applied plan (after approval and snapshot check); 1 per successful direct action; 1 per model-undo reversal. |
| `performed` | an op is recorded with status `done` (and stays counted after it becomes `undone`). |
| `moved` / `renamed` / `copied` / `trashed` / `created` | `performed` op of that kind (`cause` "overwrite" counts as `trashed`). |
| `skipped` / `locked` / `kept` | op recorded with that status. |
| `folders` | distinct `parent(destination)` among performed `move` ops (kept as a set in memory; recomputed from `ops` on load; exact unless `ops_dropped > 0`, then a lower bound). |
| `undone` | op transitions to `undone`. |
| `undo_eligible` | not stored; computed at projection time (`undo_eligible_count`). |
| `commands` / `commands_failed` | command recorded / finished with `fail`. |
| `approvals` / `approvals_denied` | approval recorded / with decision `deny` or `timeout`. |
| `notes_created` | `CreatedEntry(kind="note")`. |
| `problems` | problem recorded (merged problems count once). |
| `failed_calls` | `count_failed_call`: an approved `files apply` refused before any op (`changed_since_plan`). |

**Outcome** (P2-D7), first match wins:

```python
def compute_outcome(record: ReceiptRecord, *, now_ms: int) -> TaskOutcome | None:
    if record.undone_at_ms is not None:
        return "undone"                      # latched by an undo call (§6.2.3 U9)
    if record.state == "running":
        return None
    if record.ending == "cancelled":
        return "stoppedByYou"
    if record.ending in ("timed_out", "disconnected", "interrupted") or record.terminal_error:
        return "failed"
    c = record.counts
    if record.origin == "shell_rerun":       # P6 (requested by P6): the re-run's one command
        ok = c.commands > 0 and c.commands_failed == 0 and all(
            cmd.status == "ok" for cmd in record.commands)
        return "succeeded" if ok else "failed"   # denied / notRun / fail / stopped all fail
    attempted_failures = c.skipped + c.locked + c.kept + c.failed_calls
    if c.performed == 0 and attempted_failures > 0:
        return "failed"
    if c.performed > 0 and attempted_failures > 0:
        return "partlySucceeded"
    return "succeeded"
```

Notes: an owner-denied card adds an approval, not a failure; ops never run because the owner
stopped the task are not recorded (they show as `planned - performed`); direct actions that raise
(the model sees the error and retries) are not recorded.

#### 6.2.2 `agent_host/core/services/task_journal.py`

`TaskJournal` implements `TaskRecorder` and owns task lifecycle, events, persistence scheduling,
recovery and purge. Core-only imports (contracts + stdlib).

```python
class TaskJournal:
    def __init__(
        self,
        *,
        ipc_bridge: Any,                          # X-2 send_task_event
        clock: Clock,                             # X-5
        audit_logger: Any,                        # log_event(event, data)
        store: ReceiptStore | None,               # None = memory only (WP2.1)
        retention: ReceiptRetentionPolicy,
        oplog_position: Callable[[], int] | None = None,
        oplog_reader: Callable[[int, int], Iterable[Mapping[str, object]]] | None = None,
        undo_reporting: bool = False,             # True from WP2.5: report undo_eligible
    ) -> None: ...

    # lifecycle (event loop only)
    async def start(self) -> None
    def begin(self, *, request_id: str, session_id: str, client: Any, prompt: str,
              mode: str, deep_think: bool, origin: TaskOrigin = "prompt") -> TaskContext
    async def announce(self, task_id: str, *, parent_task_id: str | None = None,
                       plan_id: str | None = None, root_prompt: str | None = None,
                       mode: str | None = None) -> None
    def note_plan(self, task_id: str, plan_id: str) -> None
    def parent_for_approval_turn(self, session_id: str) -> tuple[str, str] | None
    def note_stop_requested(self, request_id: str, reason: Literal["owner", "disconnected"]) -> None
    def stop_reason(self, task_id: str) -> TaskEnding
    def note_terminal_error(self, task_id: str, error: TerminalError) -> None
    def next_step(self, task_id: str) -> int
    def attach_usage(self, task_id: str, usage: Mapping[str, int | float | str | bool | None]) -> None
    async def emit(self, task_id: str, domain: str, action: str, payload: Mapping[str, object],
                   *, require_in_flight: bool) -> bool
    async def publish_progress(self, task_id: str) -> None
    async def finish(self, task_id: str, *, ending: TaskEnding) -> None
    async def shutdown(self) -> None

    # queries (event loop only)
    @property
    def store_state(self) -> Literal["ok", "damaged", "unavailable"]
    async def list_summaries(self, *, session_id: str | None, before_ms: int | None,
                             limit: int) -> tuple[list[TaskSummary], int | None]
    async def receipt_record(self, task_id: str) -> ReceiptLoad
    async def apply_undo_results(self, task_id: str, results: Sequence[tuple[str, UndoAttempt]],
                                 *, actor: UndoActor, now_ms: int) -> ReceiptRecord
    def undo_lock(self, task_id: str) -> asyncio.Lock
    async def purge(self) -> int

    # Added for later phases (each a P2 deliverable in WP2.2, named by the phase that needs it)
    def record_approval_outcome(self, outcome: ApprovalOutcome,
                                request: ApprovalRequest) -> None     # P1's outcome_sink (§6.3.3)
    def task_title(self, task_id: str) -> str | None                  # requested by P4
    async def find_command(self, run_id: str) -> CommandHistoryEntry | None   # requested by P6
    async def list_commands(self, *, before_ms: int | None, limit: int,
                            session_id: str | None) -> CommandPage            # requested by P6
    def count_receipts(self, *, ended_before_ms: int | None = None) -> int     # requested by P6
    async def delete_all(self) -> int                                          # requested by P6

    # TaskRecorder (any thread): see §6.1.3; TaskEvents: emit (above)
```

**Added for later phases** (all on the event loop; none is reachable by the model):
- `task_title(task_id)` (P4 `origin_title`): the sanitised title from `_live` or the index row,
  `None` when unknown or purged. Synchronous, no disk read.
- `find_command(run_id)` (P6 `shell.rerun`): an `OrderedDict` LRU (4,096) `run_id → task_id`,
  filled by `record_command` and by `list_commands`; on a miss, scan index rows newest first
  whose `counts.commands > 0`, loading at most 2,000 task files through `asyncio.to_thread`.
  Returns the matching `CommandHistoryEntry` (task and session ids from the record) or `None`.
  Live tasks are searched first.
- `list_commands(before_ms, limit, session_id)` (P6 `shell.history`): newest first by
  `(started_at_ms, run_id)`, strictly older than `before_ms`, filtered by the task's
  `session_id` when given; live tasks first, then index rows newest first; a damaged file adds
  1 to `unreadable_tasks` and is skipped. `next_before_ms` = the last entry's `started_at_ms`
  when more may exist.
- `count_receipts(ended_before_ms)` (P6 `privacy.set` `would_purge`, `history.delete_all`):
  finished index rows, optionally with `ended_at_ms < ended_before_ms` (the purge rule).
  Index only, nothing decrypted.
- `delete_all()` (P6 `history.delete_all`): under `_write_lock`, run one final pump pass
  (flush), bump a **deletion epoch** so a write or amendment for any task begun before it is
  dropped and never re-creates a file, clear the index and every finished `_live` task, call
  `store.delete_all()` and save an empty index; returns the number deleted. The caller (P6's
  `HistoryGate`) guarantees no task is running.

`build_task_wiring(..., retention=None)` accepts the retention policy (P6 passes its privacy
store; default `FixedReceiptRetention()`), so no setter exists.

**Internal state.** `self._lock = threading.Lock()` guards every mutable structure.
`_live: dict[str, _LiveTask]` holds running tasks and finished tasks younger than 10 minutes
(never evicted earlier, so late writers can amend), plus an LRU of 16 older finished records
loaded for undo. `_LiveTask` (mutable, core-private) holds the working copy of every
`ReceiptRecord` field, `client`, `next_task_seq`, `next_step`, `open_writers`,
`send_lock: asyncio.Lock`, `dirty_entries`, `first_dirty_at`,
`announced: bool`, `stop_reason`, `last_published_counts`, `folder_set`, `saved: bool`,
`amended_after_finish: bool`. `open_writers` is an int changed under `_lock` by `writer()`
(a `contextlib.contextmanager` that increments on entry and decrements in `finally`).
`_by_request: dict[str, str]` maps in-flight request ids to task ids. `_plan_parent: dict[str, tuple[str, str, int]]` maps session id → (task id, plan id,
recorded_at_ms), capped at 100 entries, entries older than 600 s ignored (same TTL as
`plan_mode_sessions_with_plan`). `_write_lock = asyncio.Lock()` serialises every store write.
`_loop` is captured in `start()`.

**Thread hand-off.** A recorder call from a thread other than the loop thread mutates state
under `_lock` and then calls `self._loop.call_soon_threadsafe(self._kick)`; on the loop thread it
calls `self._kick()` directly. `_kick()` sets the pump's `asyncio.Event`.

**`start()`** (called once in `main.py` before `server.start()`):
1. `_loop = asyncio.get_running_loop()`.
2. If `store` is set: `index = await asyncio.to_thread(store.load_index)`.
   - `ok` → keep entries.
   - `missing` → entries = ().
   - `damaged` or `unsupported` → audit `receipt_store_damaged {file: "index", state}`, rebuild:
     for each id in `stored_task_ids()` load the record; `ok` → summary; others → counted in
     `_damaged_count`. Save the rebuilt index (an `unsupported` index is never overwritten: its
     file is left, and the rebuilt index is kept in memory only; `store_state = "damaged"`).
3. Reconcile: ids on disk not in the index → load and add; index rows without a file → drop.
4. Recover (§6.2.5) every row with `state == "running"`.
5. `await self.purge()`.
6. Start `_pump()` and `_purge_loop()` (every 6 h, `clock` monotonic sleep).

**`begin()`** (synchronous, event loop; never raises; on any internal error it logs and returns
a context with `recorder=None`):
1. `task_id = new_task_id()`; `now = clock.wall_ms()`.
2. Create `_LiveTask` with `title = title_from_prompt(prompt)`, `state = "running"`,
   `ending = "running"`, `oplog_offset = oplog_position()` (None when unwired; a cheap
   `os.stat` size read), counts zero.
3. `_by_request[request_id] = task_id`.
4. Mark the task dirty with `flush_now` and kick the pump, which writes the running header within
   one loop turn (a crash in that window leaves no file; the ops it may have made are still in
   the `OperationJournal`). A failed write marks `saved = False` (P2-D14).
5. Return `TaskContext(task_id, request_id, session_id, origin, now, recorder=self,
   events=self)`.

**`announce()`** (once per task; later calls are no-ops; signature adds `mode: str | None =
None`): sets `parent_task_id`, appends `plan_id` to `plan_ids`, updates `mode` when given (a
Plan approval turn runs as Direct), and when a parent exists copies the parent's title (loaded
from `_live` or the store) else uses `title_from_prompt(root_prompt)` when given. Then
`emit(task_id, "task", "started", {...}, require_in_flight=True)` with the §7.1 payload and
`announced = True`.

**`emit()`** (P2-D13): `async with live.send_lock:` allocate `task_seq = live.next_task_seq`
(then increment), build `{**payload, "task_id": task_id}`, and call
`ipc_bridge.send_task_event(client=live.client, request_id=live.request_id, domain=domain,
action=action, payload=..., require_in_flight=require_in_flight, task_seq=task_seq)` (P0-D17:
the bridge adds `task_seq` to the payload and keeps no counter of its own). Returns the bridge's
bool. `task_seq` is allocated even when delivery fails (the app tolerates gaps; never reuse).
`begin()` returns the context with `events=self`, so the approval port, the step tracker and
the doc events reach `emit` as `current_task().events`. When the journal drops a finished task
from `_live`, it calls `ipc_bridge.release_task_events(request_id)`.

**`publish_progress()`**: if not announced, return. Compute `event_counts`; if equal to
`last_published_counts`, return; else `emit("task", "updated", {"counts": ...})` with
`require_in_flight=True` and store them.

**`finish()`** (event loop; wrapped by the caller in `asyncio.shield`):
- F1. If `task_id` is unknown, return.
- F2. Wait for writers: poll `open_writers` (under `_lock`) every 50 ms for at most 5,000 ms
  (`clock.monotonic_ms()`); when it is still above zero, continue (later writes become
  amendments).
- F3. Under `_lock`: set `ending`; set `stopped_at_step = current_step` when ending is
  `cancelled`; convert every command still `running` to `stopped` with note "Stopped with the
  task"; add the ending problem (`timed_out` → `timed_out`, `disconnected` → `disconnected`,
  `interrupted` → `interrupted`; `terminal_error` per §6.2.4 item 10); `ended_at_ms =
  clock.wall_ms()`; `state = "finished"`; if `ops_dropped > 0` add `ops_truncated`; if
  `saved is False` add `receipt_not_saved`; compute `outcome`.
- F4. If not announced, `announce()` first (the app always sees `started` before `finished`).
- F5. `emit("task", "finished", {...§7.1}, require_in_flight=False)`.
- F6. `_by_request.pop(request_id)`; flush the record and update the index (`_save` +
  `_save_index`). Failures → `saved = False`, retried by the pump.

**Amendments.** A recorder call for a task whose `state == "finished"` updates the working copy,
recomputes counts (and the outcome, except that a latched `undone` stays), sets
`amended_after_finish = True`, and kicks the pump. The pump, under the task's `send_lock`, emits
`task.updated {counts, amended: true}` with `require_in_flight=False`, then saves.

**Pump** (`_pump()`, one coroutine): wakes on `_kick` or every 1.0 s. For each dirty task:
save when `dirty_entries >= 20`, or `first_dirty_at` is ≥ 1.0 s old, or the task is finished,
or an approval was just recorded (approvals set a `flush_now` flag). Saves run under
`_write_lock` via `asyncio.to_thread(store.save, snapshot)`; the snapshot is built under `_lock`
as a frozen `ReceiptRecord`. On `AdapterError`: `saved = False`, audit
`receipt_store_write_failed {task_id, errno_name}` once per task, retry on the next wake with
exponential backoff up to 60 s. Memory bound: at most 64 unsaved finished tasks are kept; beyond
that the oldest unsaved finished task is dropped from memory with a warning (its ops remain in
the `OperationJournal`).

**`shutdown()`** (after `main.py` gathers the cancelled prompt tasks): cancel `_purge_loop`, run
one final pump pass with a 5 s overall bound, cancel `_pump`.

**Queries.** `list_summaries` merges the index rows with live tasks (live wins), filters by
`session_id`, sorts by `(started_at_ms, task_id)` descending, applies `before_ms` (exclusive),
and cuts at `limit`, extending the page to include every row with the same `started_at_ms` as
the last one, so no row is skipped. `next_before_ms` = the last row's `started_at_ms` if more
rows exist, else None. `receipt_record` returns the live copy if present, else loads from the
store (`missing` → `not_found`, `damaged` / `unsupported` → `store_unavailable`).

**Stop reasons.** `note_stop_requested(request_id, reason)` stores the reason on the task mapped
from `request_id` (first reason wins). `stop_reason(task_id)` returns `"cancelled"` for
`"owner"`, `"disconnected"` for `"disconnected"`, else `"interrupted"` (shutdown, or any
cancellation without a recorded reason).

**Plan parents.** `note_plan(task_id, plan_id)` appends to `plan_ids` and sets
`_plan_parent[session_id] = (task_id, plan_id, now)`. `parent_for_approval_turn(session_id)`
returns `(task_id, plan_id)` when an entry younger than 600 s exists.

**`purge()`** (startup and every 6 h, and on demand from P6's `privacy.set`; returns the number
deleted; 0 when `store` is None):
0. `retention.suspended()` → return 0 and delete nothing (P6-D15, requested by P6).
1. `days = RETENTION_DAYS[retention.current()]`; `cutoff = now_ms - days * 86_400_000`, or no
   cutoff for `forever`.
2. Candidates: finished index rows with `ended_at_ms < cutoff`, skipping any task whose
   `undo_lock` is held. Running rows are never candidates.
3. Cap: while more than `MAX_RECEIPTS` rows would remain, add the oldest finished rows whose
   `ended_at_ms < now_ms - UNDO_WINDOW_MS` (an open undo window is never purged by the cap).
4. Damaged task files (on disk, `damaged` at load) whose `file_mtime_ms < cutoff` are also
   candidates; `unsupported` files never are.
5. `store.delete(task_id)` for each (failures logged, retried at the next purge); drop the rows;
   `save_index`.
6. When the count is above zero, audit `receipts_purged {"count": n, "retention": value}`.

#### 6.2.3 `agent_host/core/use_cases/manage_tasks.py`

```python
class TaskUseCases:
    def __init__(self, *, journal: TaskJournal, undo: FileUndoPort | None,
                 retention: ReceiptRetentionPolicy, clock: Clock, audit_logger: Any) -> None

    async def handle_list(self, request: IncomingRequest, client: ClientConnection) -> None
    async def handle_receipt(self, request: IncomingRequest, client: ClientConnection) -> None
    async def handle_files_undo(self, request: IncomingRequest, client: ClientConnection) -> None
```

Every reply is `ResultMessage.create(request.id, json.dumps(payload, ensure_ascii=False,
allow_nan=False))` sent with `client.send` (an RPC reply, never through the outbox). Every error
uses the X-3 helper with a D-24 reason.

**`task.list`**: validate (§7.2.1), `list_summaries`, reply
`{tasks, next_before_ms, retention: retention.current(), store: journal.store_state}`.

**`task.receipt`**:
1. Validate `task_id` (`is_task_id`), `check_undo` (`is True` only).
2. `load = await journal.receipt_record(task_id)`; `missing` → `not_found`; `damaged` /
   `unsupported` → `store_unavailable`.
3. If `check_undo` and the record is finished and `undo` is wired: collect
   `(op_id, spec)` for ops whose wire status is `done` and whose spec is undoable and unexpired,
   newest first; `checks = await asyncio.to_thread(undo.quick_check_many, specs,
   now_ms=now, budget_s=ReceiptLimits.CHECK_UNDO_SECONDS)`. Ops not reached → no entry
   (projected as `unknown`).
4. Reply `project_receipt(record, now_ms, checks, checked_at_ms=now if check_undo else None,
   saved=live.saved, include_undo=self._undo is not None)`. With `include_undo=False` (every
   backend before WP2.5, where composition passes `undo=None`) every op's `undo` is null, the
   wire status is the persisted status (never `cantUndo`), `undo_checked_at_ms` is null and
   `check_undo` is ignored, so the wire does not change until WP2.5 registers `files.undo`.

**`files.undo`** (algorithm U1–U10):
- U1. Validate (§7.2.3) → `invalid_params`.
- U2. `load = await journal.receipt_record(task_id)` → `not_found` / `store_unavailable`.
- U3. Record still running → `busy`.
- U4. `lock = journal.undo_lock(task_id)`; if `lock.locked()` → `busy`; `async with lock:`
- U5. Resolve targets: `"all"` → every op whose persisted status is `done`, newest first by
  `seq` (skipped, kept and already-undone ops are not reported); a list → exactly those ops,
  newest first by `seq`. Unknown ids → result `not_found`.
- U6. Audit before act: `audit_logger.log_event("files_undo", {"phase": "requested",
  "task_id": task_id, "scope": "all" | "ops", "op_count": n})`. Exception → reply
  `store_unavailable`; nothing changes.
- U7. For each target: status `undone` → `already_undone`; not performed → `not_applicable`;
  `undo.not_undoable` → `cant_undo` with that reason; `now_ms > until_ms` → `cant_undo expired`;
  refusal with a permanent reason → `cant_undo` with it; else
  `attempt = await asyncio.to_thread(undo.undo, spec, now_ms=now, task_id=task_id,
  op_id=op_id)` (each call takes `FileChanges.lock` itself, so an active task's apply can
  interleave between ops but never within one).
- U8. `record = await journal.apply_undo_results(task_id, attempts, actor="owner", now_ms=now)`:
  `undone` → status `undone`, `undone_at_ms`, `undone_by`, `trashed_to`; `cant_undo` with a
  permanent reason → `refusal` set; transient reasons and `failed` change nothing persistent.
- U9. Latch: if `counts.undone >= 1` and no op has wire status `done`, set
  `undone_at_ms = now` (outcome becomes `undone` permanently). Save.
- U10. Audit `files_undo {"phase": "done", task_id, "undone": n, "cant_undo": {reason: n},
  "failed": n}` (best effort; a failure is logged). Reply §7.2.3.

#### 6.2.4 Lifecycle hooks in the prompt path

Exact insertion points (all in core):

1. **`core/handlers/infrastructure.py` `InfrastructureHandlers.__init__`** (`:108`): new keyword
   `task_journal: TaskJournal | None = None`, stored as `self._task_journal`.
2. **`_run_prompt_with_timeout`** (`:557-601`) becomes:
   ```python
   async def _run_prompt_with_timeout() -> None:
       await task_start_gate.wait()
       journal = self._task_journal
       task_ctx = None
       token = None
       ending: TaskEnding = "completed"
       if journal is not None:
           # Synchronous: nothing between the gate and the try can be interrupted.
           task_ctx = journal.begin(
               request_id=request_id, session_id=session_id, client=client,
               prompt=prompt, mode=execution_mode.value, deep_think=deep_think,
           )
           token = bind_task(task_ctx)
       try:
           await run_with_prompt_timeout(orchestrator.process_prompt(...), timeout)
       except asyncio.TimeoutError:
           ending = "timed_out"
           ...  # unchanged error send
       except asyncio.CancelledError:
           if journal is not None and task_ctx is not None:
               ending = journal.stop_reason(task_ctx.task_id)
           raise
       finally:
           if token is not None:
               reset_task(token)
           if journal is not None and task_ctx is not None:
               await asyncio.shield(journal.finish(task_ctx.task_id, ending=ending))
   ```
3. **`handle_cancel`** (`:621`): in `_cancel_request`, before `task.cancel()`, call
   `self._task_journal.note_stop_requested(request_id, "owner")` when wired.
4. **`handle_client_disconnect`** (`:1586`): before `cancel_requests_for_client`, for each id in
   `self._client_prompt_index.get(address, set())` call `note_stop_requested(rid,
   "disconnected")`.
5. **`core/orchestrator.py` `PromptOrchestrator.__init__`**: new keyword
   `task_journal: Any = None` → `self._task_journal`. A helper
   `def _task_id(self) -> str | None: ctx = current_task(); return ctx.task_id if ctx else None`.
6. **Announce** right after the effective-root-prompt block (`:668-679`, i.e. immediately
   before `plan_mode_requires_file_plan = (` at `:681`), when the Plan approval decision
   (`:646-664`) and the clarification root are both known:
   ```python
   if self._task_journal is not None and (tid := self._task_id()):
       parent = (self._task_journal.parent_for_approval_turn(session_id)
                 if plan_mode_auto_execute else None)
       await self._task_journal.announce(
           tid, parent_task_id=parent[0] if parent else None,
           plan_id=parent[1] if parent else None,
           root_prompt=_effective_root_prompt, mode=execution_mode.value)
   ```
   If `process_prompt` fails before this point (for example the `db.prepare_prompt_context`
   call at `:604-615` times out), `finish()` announces first (F4).
7. **Steps** (P2-D12): after the `request_permission` branch and the Plan Mode discovery-budget
   check, immediately before dispatch (after `:1592`, before `:1594`, the point P5's
   `steps.begin` later takes over): `if tid: self._task_journal.next_step(tid)`.
8. **Progress**: at the loop head (`:997`, before the in-flight check) and right after
   `execute_scoped` returns or raises in the files branch (`:2367`, before the late-response check
   at `:2368`): `await self._task_journal.publish_progress(tid)`.
9. **Plan**: at `:2419` (`plan_mode_plan_produced = True`), after `planned_id` is known:
   `self._task_journal.note_plan(tid, planned_id)`.
10. **Terminal errors**: in the except branches at `:2623-2672` (`_RequestTimeoutError` →
    `"step_timeout"`, `GeminiRateLimitError` → `"rate_limited"`, `GeminiAPIError` →
    `"model_error"`, `MalformedResponseError` → `"malformed_response"`, `Exception` →
    `"internal"`): `self._task_journal.note_terminal_error(tid, code)` before sending the error.
    `finish()` turns them into problems: `step_timeout` → `timed_out`, `malformed_response` →
    `model_error`, the others to the problem of the same name.
11. **Final result**: P1's nested `_final_result(content, tool_calls=None)` helper (P1 §6.2,
    the only place `process_prompt` builds a final `ResultMessage`) gains the task id. There is
    no second helper:
    ```python
    ctx = current_task()
    extra = {"task_id": ctx.task_id} if ctx is not None else None
    return ResultMessage.create(request_id, content, tool_calls,
                                usage=usage_meter.snapshot().to_wire(), extra=extra).to_bytes()
    ```
    `ResultMessage.create` gains `*, extra: Mapping[str, Any] | None = None` beside P1's `usage=`
    (merged into `result`; keys `content`, `tool_calls`, `usage` and `doc` raise `ValueError`).
    P7 later adds `doc=` to the same helper.
12. **Approvals recorded by the orchestrator** (P2-D15):
    - `_handle_permission_request` (`:295`): when a card was shown (the branch that awaits the
      future), after the decision: `recorder.record_approval(tid, ApprovalEntry(approval_id=
      "approval-" + str(uuid4()), tool=target, risk="medium", what=f"Allow {target} in this
      chat", decision="once" | "deny" | "timeout", auto_denied=False, via_owner_auth=False,
      via="card", at_ms, step))`. `target` is the schema-validated tool name.
    - Destructive / computer-use task approval (`:1605-1720`): after `approved` is known:
      `tool=tool_call.name`, `risk="high"`, `what="Operate the computer"` for computer use else
      `f"Run {tool_call.name}"`, decision from `approved` (`True` → once, `None` → timeout,
      `False` → deny). The model's task text is never stored as `what`.
13. **Host-field strip** (P2-D1, defence in depth; P2 itself never produces `_host`):
    - `agent_host/tools/executor.py:261` (`output_payload = dict(output)`) drops the key `_host`
      before the envelope is built, which covers every sync plugin including `files`.
    - `core/services/prompt_service.py` gains `strip_host_fields(execution: dict[str, Any]) ->
      dict[str, Any]`, removing `_host` from `execution`, `execution["output"]` and
      `execution["envelope"]["output"]` when those are dicts. The orchestrator applies it to
      every execution dict it builds or receives, immediately after the tool returns and before
      formatting, history or any IPC send: screen `:1903`, shell `:1992-2000`, computer use
      `:2049-2103`, notes `:2191-2210`, device proxy `:2324-2327`, files `:2357`, other sync
      tools `:2367`.

14. **Usage** (P1 hand-off, requested by P1): the `UsageMeter` P1 creates in `process_prompt`
    is built with `key=tid` when a task is bound; in the outer `finally`, before
    `reset_usage_sink`, `self._task_journal.attach_usage(tid, usage_meter.freeze().to_wire())`.
    `finish()` (which runs after `process_prompt` returns) puts it on `task.finished` and in the
    receipt.

#### 6.2.5 Crash recovery

For each index row or file with `state == "running"` at `start()`:
1. Load the record (damaged → skip, counted).
2. If `oplog_reader` and `oplog_offset` are set: read events from that offset (at most
   64 MiB). Keep events where `event["task_id"] == task_id` and `phase` ∈
   {`after_mutation`, `after_overwrite_cleanup`}, and drop undo events (`op` ∈ {`undo`,
   `undo_move`} or an `undo_of_task_id` key). Key each event: plan ops (a `plan_id` key) →
   `(plan_id, index, "cleanup" if phase is after_overwrite_cleanup else "op")`; direct ops →
   `("direct", op, dest or path)`. Key each recorded op the same way (`plan_id`, `plan_index`,
   `"cleanup"` when `cause == "overwrite"` else `"op"`; or `("direct", direct_action,
   destination)`). Every unmatched event becomes a `FileOpEntry` with
   `status="done"`, kind from `op` (`delete` → trash; cleanup → trash with `cause="overwrite"`),
   source / destination from `src`, `dest`, `path`, `trashed_to`, and
   `undo=UndoSpec(..., fingerprint=None, not_undoable="interrupted", until_ms=at+UNDO_WINDOW_MS)`.
3. Commands still `running` → `stopped`, note "The agent stopped while it ran".
4. `ending = "interrupted"`, `ended_at_ms = last_write_ms`, problem `interrupted`, state
   finished, outcome per rules. Save; update the index; audit
   `task_recovered {task_id, recovered_ops: n}`.

#### 6.2.6 `OperationJournal` changes (`core/reliability.py:621-633`)

- `record(event)` adds `"task_id": ctx.task_id` when `current_task()` is set and the event has
  no `task_id` key.
- New `position(self) -> int`: file size in bytes under `_lock` (0 when missing).
- New `read_from(self, offset: int, max_bytes: int) -> Iterator[dict[str, Any]]`: reads lines
  from `offset` (seeks; skips a partial first line when `offset > 0` and the previous byte isn't
  `\n`), stops after `max_bytes`, ignores malformed lines.

The file stays plaintext (00 §2); P2 adds only the task id, which is not sensitive.

### 6.3 Adapters (Ring 2)

#### 6.3.1 `agent_host/adapters/storage/receipt_store.py`

```python
class SealedReceiptStore:
    """ReceiptStore on SealedDocument (X-1). One file per task plus an index."""

    def __init__(self, directory: Path, key: bytes) -> None: ...
```

- Directory: `config.memory_root.parent / "receipts"` (mode 0700; blocked to the agent by D-07
  `~/Library`, denied to the shell sandbox).
- Task file: `<task_id>.bin`, `SealedDocument(path, key, aad=f"receipt:v1:{task_id}".encode(),
  max_bytes=ReceiptLimits.TASK_FILE_MAX_BYTES)`. Only names matching
  `^task-[0-9a-f]{32}\.bin$` are ever opened, listed or deleted.
- Index: `index.bin`, AAD `b"receipt-index:v1"`, `max_bytes=ReceiptLimits.INDEX_MAX_BYTES`.
- Key: the `receipts` purpose key (`hmac(master, b"receipts-key:v1")`, D-09).
- Encoding: the record is converted with an explicit field-by-field encoder (no `asdict` of
  unknown objects), `json.dumps(..., ensure_ascii=True, allow_nan=False, sort_keys=True)`.
  Decoding validates every field's type and enum; any violation → `damaged`.
- `schema_version` (field `schema_version` at top level): `1`. A higher value → `unsupported`:
  never rewritten, never purged by this version, excluded from listings.
- `delete` and `delete_all` unlink only validated names inside the directory (dir-fd based).
- Write failures raise `AdapterError(source="receipt_store", cause=...)`.

**Task file document (`schema_version` 1)**

| Field | Type | Constraint |
|---|---|---|
| `schema_version` | int | `1` |
| `task_id`, `request_id`, `session_id` | string | task id pattern; ≤ 128 chars |
| `origin` | `"prompt"` \| `"shell_rerun"` | |
| `parent_task_id` | string \| null | task id pattern |
| `plan_ids` | string[] | ≤ 32 |
| `title` | string | ≤ 80 chars, sanitised owner text |
| `mode` | `"direct"` \| `"plan"` \| `"teacher"` | |
| `deep_think` | bool | |
| `state` | `"running"` \| `"finished"` | |
| `ending` | TaskEnding | |
| `terminal_error` | TerminalError \| null | |
| `started_at_ms`, `last_write_ms` | int ≥ 0 | |
| `ended_at_ms`, `undone_at_ms`, `stopped_at_step`, `oplog_offset` | int \| null | |
| `ops` | FileOpEntry[] | ≤ 10,000; field names as in §6.1.2; `undo.fingerprint` nested |
| `ops_dropped`, `undo_records`, `commands_dropped`, `approvals_dropped`, `created_dropped` | int ≥ 0 | |
| `commands` | CommandEntry[] | ≤ 500 |
| `approvals` | ApprovalEntry[] | ≤ 500 |
| `created` | CreatedEntry[] | ≤ 500 |
| `problems` | ProblemEntry[] | ≤ 200 |
| `counts` | TaskCounts | all ints ≥ 0 |
| `usage` | object \| null | keys and types from P1 (R6); unknown keys dropped |

**Index document**: `{schema_version: 1, entries: TaskSummary[]}` (≤ 20,000 entries).

There is no migration: the store is new. Downgrade to a pre-P2 backend ignores the directory.

#### 6.3.2 Files package

**`operation_engine.py`**
- `_OpError.__init__` gains `code: str | None = None`. Raise sites set: "Source does not exist"
  → `not_found`; `ValueError` from `_resolve_destination_with_policy` → `conflict`; "Overwrite
  destination cleanup failed" → `trash_failed`; "Missing destination path" → `op_failed`;
  verification failures → `op_failed`.
- Every failure result entry gains `"code"` (from `_OpError.code`, or `"outside_roots"` for the
  path re-validation failures at `:486-531`, or `None`) and `"errno"` (`exc.errno` for
  `OSError`, the `__cause__`'s errno for `_OpError`, else `None`). `_apply_delete`'s trash
  failure entry gets `"code": "trash_failed"`.
- Every `results.append(entry)` (15 sites) becomes `self._record(results, entry)`:
  ```python
  def _record(self, results: list[dict[str, Any]], entry: dict[str, Any]) -> None:
      results.append(entry)
      observer = self._op_observer
      if observer is not None:
          observer(entry)
  ```
  `self._op_observer: Callable[[Mapping[str, Any]], None] | None = None` in `__init__`.
- `_execute_inner` sets `self._active_plan_id = plan_id` before the loop and resets it to
  `None` in a `finally`; `_journal` adds `"plan_id": self._active_plan_id` when set.
- New module-level `class FileChangedError(Exception)` ("the item or its folder is not the one
  that was checked").
- New `_move_no_clobber(self, src: Path, dest: Path, *, expect_dev_ino: tuple[int, int],
  verify_copy: Callable[[int, str], bool]) -> None` (P2-D10). `expect_dev_ino` is the item's
  identity from the fingerprint; `verify_copy(dir_fd, name)` checks a cross-device copy's content
  (`undo.verify_copy`, below). It opens `src.parent` and `dest.parent` with
  `os.open(..., os.O_RDONLY | os.O_DIRECTORY)`, verifies each fd's `(st_dev, st_ino)` equals a
  fresh `os.stat` of the validated path taken immediately before, and that
  `os.lstat(src.name, dir_fd=src_fd)` still has `expect_dev_ino` (any mismatch →
  `FileChangedError`), then
  `renameatx_np(src_fd, src.name, dst_fd, dest.name, RENAME_EXCL=0x4)` via `ctypes`
  (`libc = ctypes.CDLL(None, use_errno=True)`, argtypes `[c_int, c_char_p, c_int, c_char_p,
  c_uint]`, names encoded with `os.fsencode`). `EEXIST` → `FileExistsError`; `EXDEV` →
  cross-device path: copy into `dst_fd` under `.{dest.name}.ai-agent-undo-{12 hex}` (regular
  files: `os.open(tmp, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0o600, dir_fd=dst_fd)` and a 1 MiB
  copy loop from `os.open(src.name, O_RDONLY|O_NOFOLLOW, dir_fd=src_fd)`, then `fchmod`,
  `os.utime(ns=...)`, `fsync`; symlinks: `os.symlink(os.readlink(...), tmp, dir_fd=dst_fd)`;
  folders: `shutil.copytree(str(src), str(dest.parent / tmp), symlinks=True)`), check
  `verify_copy(dst_fd, tmp)` (false → the temp goes to the Trash and `FileChangedError`),
  `renameatx_np(dst_fd, tmp, dst_fd, dest.name, RENAME_EXCL)` (`EEXIST` → temp to the Trash,
  `FileExistsError`), and only then remove the source by name through `src_fd` after
  re-checking its `(dev, ino)` (`os.unlink(name, dir_fd=src_fd)` for files and links,
  `shutil.rmtree` — which `avoids_symlink_attacks` on this platform — for folders). Both fds are
  closed in `finally`. Journal `before_mutation` / `after_mutation` with `op: "undo_move"`.

**`undo.py`** keeps `fingerprint()` (plan snapshots, `test_files_fingerprint.py` imports it) and
the module-level `import time` (`test_files_changes.py:248-257` patches `undo.time.monotonic`).
It replaces `UndoRecord` / `UndoStore` with:

```python
@dataclass
class HashBudget:
    bytes_left: int
    deadline: float                     # time.monotonic()

    @classmethod
    def per_call(cls) -> "HashBudget":
        return cls(ReceiptLimits.HASH_BUDGET_BYTES,
                   time.monotonic() + ReceiptLimits.HASH_BUDGET_SECONDS)


@dataclass(frozen=True)
class Capture:
    fingerprint: UndoFingerprint | None
    reason: UndoReason | None           # None when fingerprint is set


def capture_undo_fingerprint(path: Path, budget: HashBudget | None) -> Capture: ...
def verify_full(path: Path, expected: UndoFingerprint) -> bool: ...
def quick_matches(path: Path, expected: UndoFingerprint) -> bool: ...
def verify_copy(dir_fd: int, name: str, expected: UndoFingerprint) -> bool: ...


@dataclass(frozen=True)
class TokenEntry:
    spec: UndoSpec
    task_id: str | None            # the task that made the change (None outside a task)
    op_id: str
    action: str                    # create_folder | rename | copy (the model's word)
    expires: float                 # time.monotonic()


class ModelUndoTokens:
    """The model's one-hour tokens for its own direct changes (P2-D9). In memory only.

    Uses `time.monotonic()` through the module attribute (tests patch `undo.time.monotonic`).
    """

    TTL_SECONDS = 3600.0
    CAP = 200

    def issue(self, entry_without_expiry: TokenEntry) -> str: ...  # uuid4().hex; evicts expired, then oldest past CAP
    def take(self, token: str) -> TokenEntry: ...   # ValueError("Unknown or expired undo token")
    def forget(self, token: str) -> None: ...


class UndoEngine:
    """FileUndoPort on the files engine (D-05). Every act holds FileChanges.lock."""

    def __init__(self, changes: FileChanges, *,
                 write_roots: Callable[[], tuple[Path, ...]],
                 is_blocked: Callable[[Path], bool]) -> None: ...

    def quick_check_many(...) -> dict[str, UndoCheck]: ...
    def undo(self, spec: UndoSpec, *, now_ms: int, task_id: str, op_id: str) -> UndoAttempt: ...
```

**`capture_undo_fingerprint(path, budget)`** (P2-D3, P2-D16):
1. `st = os.lstat(path)`; `PermissionError` (here or at any later read in this function) →
   `Capture(None, "blocked")`; `FileNotFoundError` / other `OSError` → `Capture(None,
   "changed")`.
2. Kind from `S_IFMT`: regular → `file`; directory → `dir`; link → `link`; else `other`.
3. `file` with `st_size > HASH_MAX_FILE_BYTES`, or `other`: stat-only fingerprint.
4. `file` otherwise: if `budget` is set and (`budget.bytes_left < st_size` or
   `time.monotonic() > budget.deadline`) → `Capture(None, "too_large")`. Open
   `O_RDONLY | O_NOFOLLOW`; `fstat` must equal `(dev, ino, size, mtime_ns)` of `st` else
   `changed`; hash in 1 MiB chunks, checking the deadline per chunk (`too_large`); `fstat` again
   (any change → `changed`); `budget.bytes_left -= st_size`.
5. `dir`: `os.scandir(path)` names minus `.DS_Store`; more than 10,000 → `too_large`;
   `child_names_sha256 = sha256("\0".join(sorted(names)).encode("utf-8", "surrogateescape"))`;
   re-`lstat` must keep `(dev, ino)` else `changed`.
6. `link`: `link_target_sha256 = sha256(os.fsencode(os.readlink(path)))`.

**`verify_full(path, expected)`**: recapture with `budget=None` and compare `kind`, `dev`, `ino`
and, except for folders (P2-D2), `size` and `mtime_ns`; plus `sha256` when expected has it,
`child_count` and `child_names_sha256` for folders, `link_target_sha256` for links. Unlike
capture, it **re-raises** `PermissionError` (so the caller reports `failed/permission`, which the
owner can retry after granting access); a missing item or any mismatch returns False.
**`quick_matches`**: the same without `sha256` (P2-D11); `PermissionError` → check result
`unavailable` with reason `blocked`.
**`verify_copy(dir_fd, name, expected)`** (a cross-device copy has a new dev / ino): `lstat`
through `dir_fd`; same `kind`; files: same `size`, and the same `sha256` when expected has one
(read through `os.open(name, O_RDONLY | O_NOFOLLOW, dir_fd=dir_fd)`), else the same
`mtime_ns` (restored by `os.utime`); folders: same `child_count` and `child_names_sha256`;
links: same `link_target_sha256`.

**`UndoEngine.undo(spec, now_ms, task_id, op_id)`** — under `self._changes.lock`, check order
fixed so the reported reason is the most useful one:
1. `spec.not_undoable` → `cant_undo` with it. `now_ms > spec.until_ms` → `expired`.
2. Current location. `move_back` / `to_trash`: resolve `spec.path` with
   `normalize_user_path(raw, allowed_roots=write_roots(), must_exist=True,
   operate_on_symlink_path=True, check_target_root=False)`; `is_blocked(path)` → `blocked`;
   failure → `outside_roots`. `put_back`: `Path(spec.path).parent` resolved must equal one of
   `engine._trash_directory_candidates(src_path=Path(spec.original))` resolved, else `changed`.
3. `verify_full(current, spec.fingerprint)` false → `changed`.
4. Original (`move_back`, `put_back`): `is_blocked` → `blocked`; normalise against write roots
   with `must_exist=False` (failure → `outside_roots`); the original equal to a root itself →
   `outside_roots`; parent missing or not a folder → `changed`; `os.lstat(original)` succeeds →
   `occupied`.
5. Act: `move_back` / `put_back` → `engine._move_no_clobber(current, original,
   expect_dev_ino=(fp.dev, fp.ino), verify_copy=lambda fd, name: verify_copy(fd, name, fp))`
   with `fp = spec.fingerprint` (`FileExistsError` → `occupied`; `FileChangedError` →
   `changed`); `to_trash` →
   `engine._move_path_to_trash(current)` → `trashed_to`. Journal events carry
   `"undo_of_task_id": task_id, "op_id": op_id`.
6. `PermissionError` → `failed/permission`; `OSError` with `ENOSPC` / `EDQUOT` →
   `failed/disk_full`; other `OSError` → `failed/io`.

**`quick_check_many`** runs steps 1, 2, 4 (without acting) and `quick_matches` instead of
`verify_full`, in the order given (newest first), stopping when `time.monotonic()` passes its
start + `budget_s`. It does **not** take the lock (read-only, advisory).

**`recording.py`** (new) — `FileOpRecorder`, used by `FileChanges`:

```python
class FileOpRecorder:
    def __init__(self, *, clock_ms: Callable[[], int]) -> None: ...
    def begin_call(self) -> None: ...                  # new HashBudget for this files call
    def observe_plan_result(self, entry: Mapping[str, Any], *, plan_id: str,
                            plan_ops: Sequence[Mapping[str, Any]]) -> None: ...
    def record_direct(self, *, action: str, source: Path,
                      destination: Path) -> tuple[UndoSpec, str]: ...   # (spec, op_id)
    # action ∈ create_folder | rename | copy | edit_copy. edit_copy (P7, requested by P7):
    # FileOpKind "create", UndoAction "to_trash" (path = the new copy), plus
    # CreatedEntry(kind="file", name=<copy name>, location=<parent>, detail="Edited copy",
    # op_id, path); counts 1 planned like the other direct actions.
    def record_model_undo(self, *, origin: UndoSpec, reversal_kind: FileOpKind,
                          source: str, destination: str, trashed_to: str | None) -> None: ...
```

`FileOpRecorder` is only called while `FileChanges.lock` is held, so its per-call budget is never
shared between two files calls. `record_direct` always captures the fingerprint (the model's
token needs it) and records the op only when a task recorder exists.

`observe_plan_result(entry)` (the engine observer, called in the worker thread right after each
op, P2-D16):
1. `ctx = current_task()`; recorder = `ctx.recorder` (None → only capture for tokens: plan ops
   issue no tokens, so return).
2. Dry-run entries → ignore. `entry["skipped"]` → status `skipped`, no problem, note
   "Skipped after an earlier problem" (source / destination from `plan_ops[entry["index"]]`).
3. `entry["ok"] is False`: `code = entry.get("code") or classify(entry.get("errno"))`
   (`EPERM`/`EACCES` → `permission`; `ENOENT` → `not_found`; `ENOSPC`/`EDQUOT` → `disk_full`;
   `ENXIO`/`ENODEV`/`EIO` with the containing root missing → `lost_access`; else `op_failed`).
   An error text equal to "File operation was cancelled" → not recorded (owner stop).
   Status: `permission` → `locked`; `conflict` → `kept`; everything else → `skipped`.
   `recorder.record_problem(code, path=src)` and record the op.
4. `entry["ok"]` true: kind `{"move": "move", "rename": "rename", "copy": "copy",
   "delete": "trash"}[entry["op"]]`. If `overwritten_destination_trashed_to` is present, first
   record a `trash` op (`cause="overwrite"`, source = `overwritten_destination`, destination =
   the trashed path, undo `put_back`). Then the main op: move/rename → `move_back`
   (path = dest, original = src); copy → `to_trash` (path = dest); delete → `put_back`
   (path = `trash_path`, original = src).
5. For each op: `recorder.reserve_undo_slot(task_id)` false → spec with
   `not_undoable="cap"`, no capture; else `capture_undo_fingerprint(path, budget)`; a capture
   reason → `not_undoable` = that reason. `until_ms = at_ms + UNDO_WINDOW_MS`. Increment
   `undo_records` only when a slot was reserved.
6. `recorder.record_file_ops(task_id, entries)`.

**`changes.py`**
- `__init__`: `self.recorder = FileOpRecorder(clock_ms=...)`, `self.tokens = ModelUndoTokens()`;
  `self.undo` (UndoStore) is removed.
- `apply`: after the snapshot check passes,
  `recorder.count_planned(task_id, len(plan["ops"]))`; when the snapshot check fails,
  `record_problem("changed_since_plan")` and `count_failed_call` before raising. Around
  `engine.execute`: `self.recorder.begin_call()`, set `engine._op_observer =
  partial(self.recorder.observe_plan_result, plan_id=plan_id, plan_ops=plan["ops"])`, reset to
  `None` in `finally`.
- `direct`: after a successful `create_folder` / `rename` / `copy`, `self.recorder.begin_call()`
  then `spec, op_id = self.recorder.record_direct(...)` (records the op and, for
  `create_folder`, a `CreatedEntry(kind="folder", ref op_id + path)`; counts 1 planned), then
  `token = self.tokens.issue(TokenEntry(spec, task_id, op_id, action, expires=0.0))`. Output
  stays `{"ok": True, "path": ..., "undo_token": token}`.
- `reverse(token)`: `entry = self.tokens.take(token)` (unknown or expired →
  `ValueError("Unknown or expired undo token")`); `attempt = self.undo_engine.undo(entry.spec,
  now_ms=..., task_id=entry.task_id or "", op_id=entry.op_id)`; `cant_undo` →
  `ValueError("Cannot undo: the item changed after the original operation")` for `changed`,
  `ValueError("Cannot undo: original path now contains another item")` for `occupied`,
  `ValueError(f"Cannot undo: {reason}")` otherwise; `failed` → `PermissionError` (permission)
  or `OSError` (disk_full, io). On success: `tokens.forget(token)`;
  `recorder.mark_undone(entry.task_id, entry.op_id, by="model", ...)` when `entry.task_id` is
  set; `record_model_undo(...)` records the reversal in the current task (`cause="model_undo"`,
  a fresh capture, a normal undo spec). Return `{"ok": True, "undone": entry.action}`, so
  `_format_files` output is unchanged.
- `self.undo_engine: UndoEngine | None = None`, set by `FilesPlugin.__init__` (the engine needs
  the plugin's trash override and roots); `reverse` raises `ValueError("Undo is not available")`
  while it is None.

**`plugin.py`**
- `__init__`: `self.undo_engine = UndoEngine(self.changes, write_roots=lambda:
  self.allowed_roots, is_blocked=lambda p: self._blocked.match(str(p)) is not None)` (P0's
  `BlockedSet`, X-7; P3 WP3.3 rewires both to one fresh `RootsProvider` snapshot per check:
  `normalize_user_path(..., roots=snapshot, access="write")` and `snapshot.blocked_match`);
  `self.changes.undo_engine = self.undo_engine`.
- `execute()`: mutating actions run inside `with _writer():` where `_writer()` returns
  `ctx.recorder.writer(ctx.task_id)` when a task context with a recorder exists, else
  `contextlib.nullcontext()`.

#### 6.3.3 Approvals (`adapters/ipc_approval.py:48-95`)

P2 does **not** restructure `_ask` again: P1 already resolves every card into exactly one
`ApprovalOutcome` and calls the `outcome_sink(outcome, request)` seam (P1 §6.3, step 9). P2
adds `TaskJournal.record_approval_outcome(outcome, request) -> None` (core, never raises) and
composition passes it as `build_approval_wiring(..., outcome_sink=tasks.journal
.record_approval_outcome)` (the task wiring is built before the approval wiring in `main.py`).
When `current_task()` is bound to this journal it records one `ApprovalEntry`:

| `ApprovalEntry` field | From |
|---|---|
| `approval_id`, `tool`, `at_ms` | the outcome |
| `risk`, `what` | the request: `risk`, `sanitize_display(request.title, max_chars=120)` (host-built title) |
| `decision` | `once`/`always`/`deny` as is; `timedOut` → `timeout`; `disconnected`, `undelivered` → `deny` |
| `auto_denied` | `decision in ("disconnected", "undelivered")` |
| `via` | the outcome's `via` (P1's `ApprovalVia`: `card`, `stop`, `host`, `plan_review`) |
| `via_owner_auth` | `outcome.owner_authenticated` |
| `step` | `recorder.current_step(task_id)` |

A cancelled wait still produces P1's `deny`/`stop` or `deny`/`host` outcome, so it is recorded.
The approval port gets no other P2 argument: `approval.resolved` reaches `TaskJournal.emit`
through `current_task().events` (P1 step 10, P2-D13). The code below is superseded and kept
only as the mapping's reference:

```python
wire: ApprovalWireDecision
auto_denied = False
try:
    delivered = await self._bridge.send_request_message(...)        # unchanged
    if not delivered:
        wire, auto_denied, result = "deny", True, "deny"
    else:
        approved = await asyncio.wait_for(future, timeout=self._timeout_s)
        answer = self._responses.pop(approval_id, None)
        result = _decide(approval, approved, answer)
        wire = result                                               # "once" | "always" | "deny"
except asyncio.TimeoutError:
    wire, result = "timeout", "deny"
except ConnectionError:
    wire, auto_denied, result = "deny", True, "deny"
finally:
    self._pending.pop(approval_id, None)
    self._responses.pop(approval_id, None)
_record_approval(approval_id, approval, wire, auto_denied,
                 via_owner_auth=(result != "deny" and answer is not None and answer[1] is True))
return result
```

`answer` is initialised to `None` before the `try`. A wait cancelled by the task's own
cancellation propagates `CancelledError` and records nothing (the card was never answered). The
port gets no new constructor argument (the ContextVar carries the task, D-03).

#### 6.3.4 Shell (`adapters/tools/shell/plugin.py:323-408`)

- After `_audit_decision` with a `run_id` (`:365`), or at each early-return audit (`:335, :347,
  :355, :360`, which get `run_id = new_run_id()` locally for the receipt only): record
  `CommandEntry(run_id, command=plan.command (the normalised model command; the normalised
  input when there is no plan; never `plan.executed`, the hardened or sudo form — P6 re-runs
  this text) truncated to 4,096 chars, command_truncated, cwd=session.cwd (`""` at `:335`, where
  no session exists yet), decision, status, step=recorder.current_step(task_id),
  started_at_ms, background, timeout_s=<the run's timeout>, rerun_of=ctx.rerun_of (P6;
  `None` before P6))`. Status: `deny` → `denied`; `refused`, `plan_mode_blocked`,
  `no_engine`, `classifier_error` → `notRun`; otherwise `running`.
- After `_audit_done` (`:405`): `finish_command(run_id, CommandUpdate(...))`: background →
  `ok` with note "Started in the background"; `refused` → `notRun` with note "The app refused to
  run it"; `error` → `fail` with note "The app didn't return a result"; `timed_out` → `fail` with
  note "Timed out" and `timed_out=True`; `stopped` → `stopped`; exit 0 → `ok`; other exit →
  `fail`.
- Notes are host templates; refused / error texts from the app are never stored.

#### 6.3.5 Notes (`adapters/tools/manage_notes/handler.py:96-122`)

After `created = await ctx.run_blocking(...)` for `new_tab`, when `current_task()` has a
recorder: `record_created(CreatedEntry(kind="note", name=sanitize(created["title"], 120),
location="Notes", detail="New note", note_id=created["note_id"], session_id=ctx.session_id,
at_ms, step))`.

#### 6.3.6 IPC server (`agent_host/ipc/server.py:288-298`)

No change: P0 WP0.4 provides `IPCServer.advertise_feature(name)` (P0-D18).
`build_task_wiring` calls `server.advertise_feature("system.task_events")`, and `main.py` adds
the same string to the `handle_version` list.

### 6.4 Composition

New in `agent_host/composition.py`:

```python
@dataclass(frozen=True)
class TaskWiring:
    journal: Any            # TaskJournal
    use_cases: Any          # TaskUseCases


UNDO_ON_THE_WIRE = True   # False in WP2.1–WP2.4; WP2.5 flips it with the files.undo registration


def build_task_wiring(*, config: Config, memory_manager: Any, ipc_bridge: Any, server: Any,
                      audit_logger: Any, operation_journal: Any, tool_executor: Any,
                      clock: Any, retention: Any = None) -> TaskWiring:
    from agent_host.adapters.storage.receipt_store import SealedReceiptStore
    from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
    from agent_host.core.services.task_journal import TaskJournal
    from agent_host.core.use_cases.manage_tasks import TaskUseCases

    store = None
    key_source = getattr(getattr(memory_manager, "store", None), "purpose_key", None)
    if callable(key_source):
        store = SealedReceiptStore(config.memory_root.parent / "receipts", key_source("receipts"))
    retention = retention or FixedReceiptRetention()   # P6 passes its privacy store
    journal = TaskJournal(ipc_bridge=ipc_bridge, clock=clock, audit_logger=audit_logger,
                          store=store, retention=retention,
                          oplog_position=operation_journal.position,
                          oplog_reader=operation_journal.read_from,
                          undo_reporting=UNDO_ON_THE_WIRE)
    files = tool_executor.get("files")
    undo = getattr(files, "undo_engine", None) if UNDO_ON_THE_WIRE else None
    use_cases = TaskUseCases(journal=journal, undo=undo, retention=retention, clock=clock,
                             audit_logger=audit_logger)
    server.advertise_feature("system.task_events")
    return TaskWiring(journal=journal, use_cases=use_cases)
```

`purpose_key` is P0's `MemoryStore.purpose_key`. WP2.1 builds the journal with `store=None`;
WP2.2 adds the store. WP2.2 also passes `outcome_sink=tasks.journal.record_approval_outcome` to
`build_approval_wiring` (§6.3.3).

`agent_host/main.py` (≤ 20 added lines):
- After the IPC bridge (`:416`): `tasks = build_task_wiring(config=config,
  memory_manager=memory_manager, ipc_bridge=ipc_bridge, server=server,
  audit_logger=audit_logger, operation_journal=operation_journal, tool_executor=tool_executor,
  clock=clock)` (import beside `build_approval_wiring` at `:514`; `clock` is the X-5 instance
  P0 builds in `main.py`). `tool_executor` exists from `:317`, `operation_journal` from `:307`.
- Orchestrator (`:520`): `task_journal=tasks.journal`.
- Infrastructure handlers (`:589-620`): `task_journal=tasks.journal`.
- Before `await server.start()` (`:925`): `await tasks.journal.start()`.
- Handler registration (`:788-834`), WP2.3: `server.register_handler("task.list",
  tasks.use_cases.handle_list)`, `("task.receipt", tasks.use_cases.handle_receipt)`; WP2.5:
  `("files.undo", tasks.use_cases.handle_files_undo)`.
- Shutdown (`:973`, after gathering `active_prompt_tasks`): `await tasks.journal.shutdown()`.

### 6.5 Concurrency and failure modes

| Situation | Behaviour | Test |
|---|---|---|
| Crash mid-write of a receipt | `SealedDocument` writes a temp file and `os.replace`s it; the old file stays intact. | `test_receipt_store.py::test_crash_before_replace_keeps_previous_version` |
| Crash mid-task | Next start: task file `running` → recovered `failed` + `interrupted`; ops from the oplog tail added as `not_undoable: interrupted`. | `test_receipt_recovery.py::test_running_task_becomes_interrupted`, `::test_oplog_ops_missing_from_receipt_are_added` |
| Crash between task file and index write | `start()` reconciles: files not in the index are added, rows without files dropped. | `test_receipt_store.py::test_index_reconciled_with_files` |
| Disk full during a flush | `AdapterError`; old file intact; receipt kept in memory, `saved: false`, problem `receipt_not_saved`, retried with backoff; the task continues. | `test_task_journal.py::test_disk_full_flush_keeps_task_running` |
| Disk full during undo | The act fails before or after: `failed/disk_full` (nothing moved) or `undone` then the receipt save fails (status kept in memory, retried). A stale `done` on disk is safe: the fingerprint refuses a second undo. | `test_files_undo_ipc.py::test_disk_full_reports_failed`, `test_undo_sandbox.py::test_stale_receipt_cannot_double_undo` |
| Damaged index | Rebuilt from task files; `store: "damaged"`; audit `receipt_store_damaged`. | `test_receipt_store.py::test_damaged_index_rebuilds` |
| Damaged task file | `task.receipt` → `store_unavailable`; excluded from lists; never rewritten; purged by mtime after retention. | `test_receipt_store.py::test_tampered_task_file_is_unreadable_not_crash` |
| Key changed (Keychain reset) | Every file `damaged`; new tasks write with the new key; old files purged by mtime. | `test_receipt_store.py::test_wrong_key_is_damaged` |
| Newer `schema_version` (downgrade) | `unsupported`: not listed, not rewritten, not purged. | `test_receipt_store.py::test_newer_schema_is_left_untouched` |
| Cancel during `files apply` | Worker keeps the current op; revocation stops before the next; ops recorded from the thread; `finish` waits ≤ 5 s for writers; later ops arrive as amendments (`task.updated {amended: true}`). | `test_task_journal.py::test_cancel_mid_apply_records_late_ops` |
| Tool timeout mid-apply | `run_blocking_with_timeout` raises `RequestTimeoutError` → terminal error `step_timeout` → `failed` + `timed_out`; the worker thread keeps applying until revoked and its ops arrive as amendments of the finished receipt. | `test_task_journal.py::test_tool_timeout_amends_finished_receipt` |
| Prompt timeout | `ending="timed_out"` → `failed` + `timed_out`. | `test_task_events.py::test_prompt_timeout_finishes_failed` |
| Disconnect | `ending="disconnected"` → `failed` + `disconnected`; `task.finished` not delivered (client gone); receipt saved. | `test_task_events.py::test_disconnect_finishes_failed_and_saves` |
| Shutdown with running tasks | Tasks cancelled → `interrupted`; final pump pass ≤ 5 s. | `test_task_journal.py::test_shutdown_flushes_and_interrupts` |
| Two windows undo the same task | Per-task undo lock: second call → `busy`. | `test_files_undo_ipc.py::test_concurrent_undo_same_task_is_busy` |
| Owner undo while another task applies | Each op's undo takes `FileChanges.lock`; full check runs under it. | `test_undo_engine.py::test_undo_serialises_with_apply` |
| Model token undo and owner undo of the same op | Whichever acts first wins; the other finds `already_undone` (journal) or `changed` (disk). | `test_undo_engine.py::test_token_then_receipt_undo_is_idempotent` |
| `files.undo` on a running task | `busy`. | `test_files_undo_ipc.py::test_running_task_is_busy` |
| Restart inside the 24 h window | Records load from the receipt; undo works. | `test_files_undo_ipc.py::test_undo_after_restart_within_window` |
| Window passed | `cant_undo expired`; wire status `cantUndo`. | `test_files_undo_ipc.py::test_expired_after_24h_wall_clock` |
| Wall clock moved backwards | `until_ms` is absolute; an earlier clock only keeps the window open longer, never acts on a changed item (fingerprint). | `test_undo_engine.py::test_clock_skew_never_skips_fingerprint` |
| Purge vs open undo window | Minimum retention is 7 days > 24 h; the receipt cap purges only receipts that ended over 24 h ago; purge skips tasks whose undo lock is held. | `test_receipt_purge.py::test_purge_never_removes_open_undo_window` |
| Late event after the request ended | Sent with `require_in_flight=False` to the same client; dropped if it disconnected. | `test_task_events.py::test_amendment_after_finish_is_sent_out_of_flight` |
| Event ordering | Per-task send lock; `task_seq` strictly increasing; `started` before `finished` always. | `test_task_events.py::test_task_seq_strictly_increasing_under_race` |
| Old app, new backend | Unknown `task` domain → `default: break`; extra `task_id` in `result` ignored. | `test_task_events.py::test_old_app_shapes_unchanged` |
| New app, old backend | Features missing → today's honest states. | Swift `TaskFeatureGatingTests` |
| Receipts not wired (`store=None`) | Memory-only: events and `task.*` from memory; `store: "unavailable"`. | `test_manage_tasks_ipc.py::test_memory_only_store_state` |
| Hash budget exhausted | Later ops `not_undoable: too_large`; apply result unchanged. | `test_undo_capture.py::test_budget_exhaustion_marks_too_large` |
| Item changes during hashing | Re-`fstat` differs → `not_undoable: changed`. | `test_undo_capture.py::test_change_during_hash_is_changed` |

---

## 7. Wire contract

Every method is a JSON-RPC request; replies are `ResultMessage` with the payload JSON-encoded in
`result.content` (BACKEND.md §0.1). Errors are `ErrorMessage` with `data.reason` (D-24). All
times are Unix epoch milliseconds. These examples go into `docs/redesign-protocol.md` §Tasks.

The examples show the wire after WP2.5. WP2.3 publishes the same examples with every op's
`undo` set to `null`, `undo_checked_at_ms` set to `null`, and `undo_eligible` set to `0` in
every `counts`; WP2.5 replaces them with the versions below (D-23). Until composition enables
undo (WP2.5), `TaskJournal(undo_reporting=False)` reports `undo_eligible` as 0 and
`project_receipt(include_undo=False)` hides the undo objects, so WP2.4's capture changes nothing
on the wire.

### 7.1 Request-scoped events (domain `task`)

Envelope (the outbox adds `meta`):

```json
{"jsonrpc": "2.0", "id": "5B1F0C2E-8D4A-4C1B-9E2F-7A6B5C4D3E21", "type": "system",
 "system": {"event": "lifecycle", "domain": "task", "action": "started", "payload": {}}}
```

The envelope `id` is the prompt's request id. There is no global `seq`. Payloads never contain
owner text, paths or command text (P2-D5).

**`task.started`** — once per task, before any other `task.*` event of that task.

| Field | Type | Meaning |
|---|---|---|
| `task_id` | string | `task-<32 hex>` |
| `task_seq` | int ≥ 1 | per-task, shared with every request-scoped family |
| `parent_task_id` | string \| null | the planning task, on a Plan approval turn |
| `plan_id` | string \| null | the approved plan, on a Plan approval turn |
| `request_id` | string | the prompt's JSON-RPC id |
| `session_id` | string | the chat |
| `origin` | `"prompt"` \| `"shell_rerun"` | |
| `mode` | `"direct"` \| `"plan"` \| `"teacher"` | |
| `deep_think` | bool | |
| `started_at_ms` | int | |

<!-- example: event.task.started -->
```json
{
  "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
  "task_seq": 1,
  "parent_task_id": "task-0a1b2c3d4e5f60718293a4b5c6d7e8f9",
  "plan_id": "plan-4f2a9c1b7e3d",
  "request_id": "5B1F0C2E-8D4A-4C1B-9E2F-7A6B5C4D3E21",
  "session_id": "a1c4e2f0-5b6d-4e7f-8a9b-0c1d2e3f4a5b",
  "origin": "prompt",
  "mode": "direct",
  "deep_think": false,
  "started_at_ms": 1792746000000
}
```

**`task.updated`** — whenever counts change (after tool calls), and after the finish when late
work amends the receipt (`amended: true`).

| Field | Type | Meaning |
|---|---|---|
| `task_id`, `task_seq` | | |
| `counts` | object | §7.3 |
| `amended` | bool | `true` only after `task.finished`: re-fetch `task.receipt` |

<!-- example: event.task.updated -->
```json
{
  "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
  "task_seq": 2,
  "counts": {"planned": 3, "performed": 2, "moved": 2, "renamed": 0, "copied": 0,
             "trashed": 0, "created": 0, "skipped": 0, "locked": 0, "kept": 0, "folders": 1,
             "undone": 0, "undo_eligible": 2, "commands": 1, "commands_failed": 0,
             "approvals": 1, "approvals_denied": 0, "notes_created": 0, "problems": 0,
             "failed_calls": 0},
  "amended": false
}
```

**`task.finished`** — once, when the prompt's coroutine has ended: it follows the prompt's final
`result` or `error` (and `status: complete`) on every path, because the task ends only when
`_run_prompt_with_timeout` leaves its `try`. It is sent with `require_in_flight=False`, so it
also reaches the app after a cancel. The app must accept it in any order relative to `result`.

| Field | Type | Meaning |
|---|---|---|
| `task_id`, `task_seq` | | |
| `outcome` | TaskOutcome | §6.2.1 |
| `ending` | TaskEnding | `completed`, `cancelled`, `timed_out`, `disconnected`, `interrupted` |
| `counts` | object | §7.3 |
| `ended_at_ms` | int | |
| `stopped_at_step` | int \| null | with `stoppedByYou` |
| `problem_codes` | string[] | ProblemCode values, ≤ 20, for an immediate badge |
| `saved` | bool | false when the receipt couldn't be written yet |
| `usage` | object | P1 (R6) shape; **absent** when not recorded |

<!-- example: event.task.finished -->
```json
{
  "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
  "task_seq": 4,
  "outcome": "succeeded",
  "ending": "completed",
  "counts": {"planned": 3, "performed": 3, "moved": 2, "renamed": 0, "copied": 0,
             "trashed": 1, "created": 0, "skipped": 0, "locked": 0, "kept": 0, "folders": 1,
             "undone": 0, "undo_eligible": 3, "commands": 1, "commands_failed": 0,
             "approvals": 1, "approvals_denied": 0, "notes_created": 0, "problems": 0,
             "failed_calls": 0},
  "ended_at_ms": 1792746134000,
  "stopped_at_step": null,
  "problem_codes": [],
  "saved": true
}
```

**Ordering guarantees.** For one task: `task_seq` strictly increases; `started` precedes every
other `task.*`; `finished` is sent once; only `task.updated {amended: true}` may follow it. The
app drops any `task.*` whose `task_seq` is not greater than the last one it accepted for that
`task_id`.

**Final `result`.** The prompt's final result gains `task_id`:

<!-- example: result.task_id -->
```json
{"content": "Moved 2 invoices into Invoices and moved the installer to the Trash.",
 "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b"}
```

### 7.2 Methods

#### 7.2.1 `task.list`

| Param | Type | Constraint |
|---|---|---|
| `session_id` | string | optional; 1–128 chars; filters to one chat |
| `before_ms` | int | optional; ≥ 0; exclusive cursor |
| `limit` | int | optional; 1–100; default 50 |

| Result field | Type | Meaning |
|---|---|---|
| `tasks` | Summary[] | newest first (running tasks included) |
| `next_before_ms` | int \| null | pass as `before_ms` for the next page |
| `retention` | `"days7"` \| `"days30"` \| `"days90"` \| `"forever"` | current policy |
| `store` | `"ok"` \| `"damaged"` \| `"unavailable"` | |

Summary: `task_id`, `origin`, `parent_task_id`, `session_id`, `title`, `mode`, `state`
(`running` \| `finished`), `outcome` (null while running), `started_at_ms`, `ended_at_ms`,
`undone_at_ms`, `stopped_at_step`, `first_problem` (ProblemCode \| null), `first_problem_title`
(host template title \| null), `counts`.

<!-- example: task.list.params -->
```json
{"limit": 50}
```

<!-- example: task.list.result -->
```json
{
  "tasks": [
    {
      "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
      "origin": "prompt",
      "parent_task_id": "task-0a1b2c3d4e5f60718293a4b5c6d7e8f9",
      "session_id": "a1c4e2f0-5b6d-4e7f-8a9b-0c1d2e3f4a5b",
      "title": "Tidy Downloads",
      "mode": "direct",
      "state": "finished",
      "outcome": "succeeded",
      "started_at_ms": 1792746000000,
      "ended_at_ms": 1792746134000,
      "undone_at_ms": null,
      "stopped_at_step": null,
      "first_problem": null,
      "first_problem_title": null,
      "counts": {"planned": 3, "performed": 3, "moved": 2, "renamed": 0, "copied": 0,
                 "trashed": 1, "created": 0, "skipped": 0, "locked": 0, "kept": 0,
                 "folders": 1, "undone": 0, "undo_eligible": 3, "commands": 1,
                 "commands_failed": 0, "approvals": 1, "approvals_denied": 0,
                 "notes_created": 0, "problems": 0, "failed_calls": 0}
    }
  ],
  "next_before_ms": null,
  "retention": "days30",
  "store": "ok"
}
```

Errors: `invalid_params` (types or ranges). Idempotent, read-only, not audited.

#### 7.2.2 `task.receipt`

| Param | Type | Constraint |
|---|---|---|
| `task_id` | string | `task-<32 hex>` |
| `check_undo` | bool | optional; only JSON `true` counts |

| Result field | Type | Meaning |
|---|---|---|
| `schema` | int | `1` |
| `task_id`, `parent_task_id`, `plan_ids`, `session_id`, `request_id`, `origin` | | |
| `title`, `mode`, `deep_think` | | |
| `state`, `outcome`, `ending` | | `outcome` null while running |
| `started_at_ms`, `ended_at_ms`, `undone_at_ms`, `stopped_at_step` | | |
| `counts` | object | §7.3 |
| `problems` | Problem[] | §7.5 |
| `operations` | Operation[] | recorded order (oldest first) |
| `operations_dropped`, `commands_dropped`, `approvals_dropped`, `created_dropped` | int | entries counted but not listed |
| `commands` | Command[] | |
| `approvals` | Approval[] | |
| `created` | Created[] | |
| `usage` | object | P1; absent when not recorded |
| `saved` | bool | |
| `undo_checked_at_ms` | int \| null | when `check_undo` ran |

Operation: `op_id`, `kind`, `source`, `destination`, `status` (WireOpStatus), `note`
(string \| null), `step`, `plan_id`, `cause`, `at_ms`, `undo` (§7.4 or null).
Command: `run_id`, `command`, `command_truncated`, `cwd`, `exit_code`, `duration_ms`, `status`
(`ok` \| `fail` \| `stopped` \| `denied` \| `notRun` \| `running`), `note`, `decision`, `step`,
`background`, `started_at_ms`.
Approval: `approval_id`, `tool`, `risk`, `what`, `decision`, `auto_denied`, `via_owner_auth`,
`via`, `at_ms`, `step`.
Created: `kind`, `name`, `location`, `detail`, `at_ms`, `step`, `ref` (`{"note_id",
"session_id"}` for notes, `{"op_id", "path"}` for folders and files).

<!-- example: task.receipt.params -->
```json
{"task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b", "check_undo": true}
```

<!-- example: task.receipt.result -->
```json
{
  "schema": 1,
  "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
  "parent_task_id": "task-0a1b2c3d4e5f60718293a4b5c6d7e8f9",
  "plan_ids": ["plan-4f2a9c1b7e3d"],
  "session_id": "a1c4e2f0-5b6d-4e7f-8a9b-0c1d2e3f4a5b",
  "request_id": "5B1F0C2E-8D4A-4C1B-9E2F-7A6B5C4D3E21",
  "origin": "prompt",
  "title": "Tidy Downloads",
  "mode": "direct",
  "deep_think": false,
  "state": "finished",
  "outcome": "succeeded",
  "ending": "completed",
  "started_at_ms": 1792746000000,
  "ended_at_ms": 1792746134000,
  "undone_at_ms": null,
  "stopped_at_step": null,
  "counts": {"planned": 3, "performed": 3, "moved": 2, "renamed": 0, "copied": 0,
             "trashed": 1, "created": 0, "skipped": 0, "locked": 0, "kept": 0, "folders": 1,
             "undone": 0, "undo_eligible": 3, "commands": 1, "commands_failed": 0,
             "approvals": 1, "approvals_denied": 0, "notes_created": 0, "problems": 0,
             "failed_calls": 0},
  "problems": [],
  "operations": [
    {"op_id": "op-1f2e3d4c5b6a79880716253443526170", "kind": "move",
     "source": "/Users/owner/Downloads/Invoice-0412.pdf",
     "destination": "/Users/owner/Documents/Invoices/Invoice-0412.pdf",
     "status": "done", "note": null, "step": 2, "plan_id": "plan-4f2a9c1b7e3d", "cause": "op",
     "at_ms": 1792746052000,
     "undo": {"state": "available", "until_ms": 1792832452000, "reason": null,
              "checked_at_ms": 1792746200000}},
    {"op_id": "op-9a8b7c6d5e4f30211203f4e5d6c7b8a9", "kind": "move",
     "source": "/Users/owner/Downloads/Invoice-0413.pdf",
     "destination": "/Users/owner/Documents/Invoices/Invoice-0413.pdf",
     "status": "done", "note": null, "step": 2, "plan_id": "plan-4f2a9c1b7e3d", "cause": "op",
     "at_ms": 1792746052000,
     "undo": {"state": "unavailable", "until_ms": 1792832452000, "reason": "occupied",
              "checked_at_ms": 1792746200000}},
    {"op_id": "op-0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e", "kind": "trash",
     "source": "/Users/owner/Downloads/Setup.dmg",
     "destination": "/Users/owner/.Trash/Setup.dmg",
     "status": "done", "note": null, "step": 2, "plan_id": "plan-4f2a9c1b7e3d", "cause": "op",
     "at_ms": 1792746053000,
     "undo": {"state": "available", "until_ms": 1792832453000, "reason": null,
              "checked_at_ms": 1792746200000}}
  ],
  "operations_dropped": 0,
  "commands": [
    {"run_id": "shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10", "command": "ls -la ~/Downloads",
     "command_truncated": false, "cwd": "/Users/owner", "exit_code": 0, "duration_ms": 412,
     "status": "ok", "note": null, "decision": "auto_read_only", "step": 1,
     "background": false, "started_at_ms": 1792746010000}
  ],
  "commands_dropped": 0,
  "approvals": [
    {"approval_id": "approval-7c0e4b1a-2f3d-4e5c-8b9a-1d2e3f4a5b6c", "tool": "files",
     "risk": "high", "what": "Apply file changes", "decision": "once", "auto_denied": false,
     "via_owner_auth": false, "via": "card", "at_ms": 1792746050000, "step": 2}
  ],
  "approvals_dropped": 0,
  "created": [],
  "created_dropped": 0,
  "saved": true,
  "undo_checked_at_ms": 1792746200000
}
```

Errors: `invalid_params`, `not_found` (unknown, purged or deleted), `store_unavailable` (the
task file is damaged or newer). Read-only, not audited. `check_undo` is ignored while running
(every `undo.state` is `unknown`) and ignored by backends before WP2.5 (no `undo` objects).

#### 7.2.3 `files.undo`

| Param | Type | Constraint |
|---|---|---|
| `task_id` | string | `task-<32 hex>` |
| `op_ids` | string[] \| `"all"` | 1–2,000 unique `op-<32 hex>` ids, or the string `"all"` |

| Result field | Type | Meaning |
|---|---|---|
| `task_id` | string | |
| `results` | Result[] | one per target, newest first (the order they were processed) |
| `outcome` | TaskOutcome | after this call |
| `undone_at_ms` | int \| null | set when this or an earlier call latched `undone` |
| `counts` | object | after this call |

Result: `op_id`, `status` (`undone` \| `already_undone` \| `cant_undo` \| `failed` \|
`not_applicable` \| `not_found`), `reason` (UndoReason, with `cant_undo`), `error`
(`permission` \| `disk_full` \| `io`, with `failed`).

<!-- example: files.undo.params -->
```json
{"task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
 "op_ids": ["op-1f2e3d4c5b6a79880716253443526170", "op-9a8b7c6d5e4f30211203f4e5d6c7b8a9"]}
```

<!-- example: files.undo.result -->
```json
{
  "task_id": "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b",
  "results": [
    {"op_id": "op-9a8b7c6d5e4f30211203f4e5d6c7b8a9", "status": "cant_undo", "reason": "occupied"},
    {"op_id": "op-1f2e3d4c5b6a79880716253443526170", "status": "undone"}
  ],
  "outcome": "succeeded",
  "undone_at_ms": null,
  "counts": {"planned": 3, "performed": 3, "moved": 2, "renamed": 0, "copied": 0,
             "trashed": 1, "created": 0, "skipped": 0, "locked": 0, "kept": 0, "folders": 1,
             "undone": 1, "undo_eligible": 2, "commands": 1, "commands_failed": 0,
             "approvals": 1, "approvals_denied": 0, "notes_created": 0, "problems": 0,
             "failed_calls": 0}
}
```

<!-- example: error.busy.files_undo -->
```json
{"code": -32600, "message": "This task is still running.", "data": {"reason": "busy"}}
```

| Reason | When |
|---|---|
| `invalid_params` | bad `task_id`; `op_ids` empty, > 2,000, duplicated, malformed, or neither a list nor `"all"` |
| `not_found` | unknown, purged or deleted task |
| `busy` | the task is running, or another `files.undo` for it is in progress |
| `store_unavailable` | the audit record couldn't be written before acting (nothing changed), or the task file is damaged |

Idempotency: repeating a call is safe; ops already undone answer `already_undone`, nothing moves
twice. Audited (D-22) before and after.

### 7.3 Counts

All fields are integers ≥ 0, always present: `planned`, `performed`, `moved`, `renamed`,
`copied`, `trashed`, `created`, `skipped`, `locked`, `kept`, `folders`, `undone`,
`undo_eligible`, `commands`, `commands_failed`, `approvals`, `approvals_denied`,
`notes_created`, `problems`, `failed_calls` (definitions in §6.2.1). They are the only numbers
the receipt sentence may use.

### 7.4 Op status and undo state

`status` (wire) from the persisted status, the undo spec and `now_ms`:

| Persisted | Condition | Wire `status` |
|---|---|---|
| `skipped` / `locked` / `kept` | | same |
| `undone` | | `undone` |
| `done` | the op has no spec, or undo is not on the wire yet (`include_undo` false, before WP2.5) | `done` |
| `done` | `not_undoable` set, or `now_ms > until_ms`, or `refusal` set | `cantUndo` |
| `done` | otherwise | `done` |

`undo` (null for skipped / locked / kept, and on backends before WP2.5):

| Case | `state` | `reason` |
|---|---|---|
| status `undone` | `undone` | null |
| task running | `unknown` | null |
| `not_undoable` set | `unavailable` | that reason |
| `now_ms > until_ms` | `unavailable` | `expired` |
| permanent `refusal` | `unavailable` | its reason |
| `check_undo` ran and reached the op | `available` or `unavailable` | from the quick check |
| `check_undo` ran but the 2 s budget ended first | `unknown` | null |
| no check | `available` | null (`checked_at_ms` null) |

`until_ms` is present whenever a spec exists. `UndoReason`: `changed`, `occupied`, `expired`,
`outside_roots`, `blocked`, `too_large`, `cap`, `interrupted`. There is no `restarted`.

### 7.5 Problems and templates

Problem: `id` (`problem-<32 hex>`), `code`, `kind` (`fail` \| `warn` \| `stopped` \| `denied`),
`step`, `count`, `title`, `text`, `path` (string \| null). `{name}` is the sanitised last path
component, `{folder}` the sanitised parent; plural forms when `count > 1`.

| Code | Kind | Title | Text (count = 1) | Text (count > 1) |
|---|---|---|---|---|
| `interrupted` | fail | Task interrupted | The agent stopped while this task was running. | — |
| `timed_out` | fail | Ran out of time | The task didn't finish within its time limit. | — |
| `disconnected` | fail | App disconnected | The app disconnected, so the task stopped. | — |
| `model_error` | fail | Model error | The model service returned an error, so the task stopped. | — |
| `rate_limited` | fail | Model busy | The model service asked the agent to slow down, so the task stopped. | — |
| `internal` | fail | Agent error | Something went wrong in the agent, so the task stopped. | — |
| `changed_since_plan` | fail | Files changed | Files changed after the plan was made, so none of it was applied. | — |
| `not_found` | warn | Not found | {name} wasn't there any more, so it was skipped. | {count} items weren't there any more, so they were skipped. |
| `permission` | warn | Not allowed | macOS didn't allow changing {name}, so it was skipped. | macOS didn't allow changing {count} items, so they were skipped. |
| `conflict` | warn | Already there | Something named {name} was already in {folder}, so both were kept. | {count} items already had a match at the destination, so both were kept. |
| `trash_failed` | warn | Couldn't move to Trash | {name} couldn't be moved to the Trash, so nothing was deleted. | {count} items couldn't be moved to the Trash, so nothing was deleted. |
| `disk_full` | fail | Disk full | The disk is full, so {name} wasn't changed. | The disk is full, so {count} items weren't changed. |
| `lost_access` | fail | Lost access | Lost access to {folder}. | Lost access to {folder}. |
| `outside_roots` | warn | Not allowed | {name} is outside the folders the agent may change, so it was skipped. | {count} items are outside the folders the agent may change, so they were skipped. |
| `op_failed` | warn | Not changed | {name} couldn't be changed. | {count} items couldn't be changed. |
| `receipt_not_saved` | warn | Receipt not saved | This receipt couldn't be saved. Undo works until the agent restarts. | — |
| `ops_truncated` | warn | Long task | This task changed more items than a receipt lists. The counts include all of them. | — |

Op `note` (wire, host text) for non-done statuses: skipped/`not_found` "Skipped: it wasn't
there"; locked "Skipped: macOS didn't allow it"; kept "Kept: the destination already had one";
skipped/`trash_failed` "Skipped: couldn't move it to the Trash"; skipped/`disk_full` "Skipped:
the disk is full"; skipped/`outside_roots` "Skipped: outside the allowed folders"; skipped after
`stop_on_error` "Skipped after an earlier problem"; other skipped "Skipped: it couldn't be
changed". Overwrite trash ops: "Replaced: moved to the Trash". `cantUndo` ops get `note: null`;
Swift writes the reason copy (§10.4).

### 7.6 Backward compatibility

- Old app + new backend: `system` lifecycle events with unknown domain `task` hit `default:
  break` (`AppState.swift:3158-3181`); `result.task_id` is an unknown key, ignored by
  `Decodable`; old apps never call the new methods.
- New app + old backend: none of the four feature keys is advertised; every surface keeps the
  honest state it has today (§10.7).
- The `files` tool schema and the model's function declarations are unchanged.

---

## 8. Security analysis

| Threat | Mitigation | Test file::test |
|---|---|---|
| A stale undo clobbers newer data | Full fingerprint (stat identity + SHA-256 ≤ 256 MiB, child set for folders) checked under the engine lock right before acting; original must be empty; `RENAME_EXCL` refuses an occupied target atomically. | `tests/regression/test_undo_fingerprint.py::test_edited_file_is_changed`, `::test_replaced_inode_is_changed`, `::test_folder_with_new_child_is_changed`, `tests/regression/test_undo_sandbox.py::test_occupied_original_is_never_overwritten` |
| Path swap between check and act (TOCTOU) | Act holds parent dir fds whose `(dev, ino)` are re-verified against the validated paths, then `renameatx_np` relative to those fds; cross-device copies go to an `O_EXCL` temp inside the held destination fd and are verified before an exclusive rename; source removed only through its held fd after an identity re-check. | `test_undo_sandbox.py::test_parent_swapped_for_symlink_after_check_is_refused`, `::test_occupied_between_check_and_act_is_refused`, `test_undo_engine.py::test_cross_device_move_verifies_before_removing_source` |
| Undo writes outside the sandbox | Original and current re-validated against **current write roots** and the always-blocked set at act time; the root itself is refused. | `test_undo_sandbox.py::test_original_outside_roots_is_refused`, `::test_original_in_blocked_path_is_refused`, `::test_original_equal_to_root_is_refused` |
| Put-back of an arbitrary file | Source must be a direct child of one of the engine's trash candidates for that original and match the fingerprint. | `test_undo_sandbox.py::test_put_back_from_outside_trash_candidates_is_refused` |
| Undo deletes owner data | Copy/create undo goes to the Trash; moves never overwrite; cross-device removes the source only after a verified copy exists at the destination. | `test_undo_sandbox.py::test_never_unlinks_on_same_volume`, `::test_copy_undo_goes_to_trash` |
| Receipt tampering | AES-256-GCM, AAD bound to the task id (swapping files fails); damaged → unreadable, not crash; rollback of a file can't cause harm because every undo re-verifies the disk. | `test_receipt_store.py::test_tampered_task_file_is_unreadable_not_crash`, `::test_swapped_task_files_fail_aad`, `test_undo_sandbox.py::test_stale_receipt_cannot_double_undo` |
| Model text influences counts or the sentence | Counts come only from engine results and host events; the sentence is built from counts; problem texts are host templates; model-chosen names are sanitised data. | `tests/regression/test_receipt_no_model_text.py::test_model_reply_never_changes_counts`, `::test_note_title_never_reaches_sentence_fields`, `::test_bidi_name_is_escaped` |
| A model-chosen folder name shapes the sentence's noun | T01's builder may say "12 invoices" when every move lands in one letters-only, plural-looking folder the owner approved on the plan card; the number is still the host count; with truncated operations the noun is always "files". No other model-derived word can enter the sentence. | Swift `ReceiptWireMapperTests.truncatedReceiptUsesCounts`, `ReceiptBuilderTests` (existing noun tests) |
| Model reaches receipts or undo | `task.*` and `files.undo` are IPC handlers only (D-21); the model's `files undo` token path is unchanged in reach (direct actions, 1 h, in memory). | `tests/regression/test_ui_only_methods_unreachable.py::test_task_methods_unreachable`, `test_undo_engine.py::test_model_token_cannot_undo_plan_ops` |
| Host data leaks to the model | No receipt data in tool outputs; reserved `_host` key stripped from every execution before formatting, history and IPC. | `tests/regression/test_host_fields_never_reach_model.py::test_host_key_stripped_everywhere` |
| Owner text in plaintext logs | `task.*` events carry no title, paths or commands (outbox is plaintext); audit records carry ids and counts only. | `tests/regression/test_task_events_no_text.py::test_events_have_no_owner_text`, `tests/unit/test_audit_redesign_records.py::test_files_undo_records_have_no_paths` |
| A forged task id | Task ids are minted by the backend; methods validate the pattern; unknown ids → `not_found`. | `test_manage_tasks_ipc.py::test_malformed_task_id_is_invalid_params` |
| Disk full mid-append | Atomic replace keeps the last good file; memory copy retried; task unaffected; undo stays safe. | `test_task_journal.py::test_disk_full_flush_keeps_task_running` |
| Undo of a symlink follows its target | Fingerprint and act use `lstat` / `O_NOFOLLOW`; links move as links. | `test_undo_engine.py::test_symlink_moves_as_link` |
| Concurrent double undo | Per-task undo lock and engine lock; idempotent results. | `test_files_undo_ipc.py::test_concurrent_undo_same_task_is_busy` |

**What the UI must NOT do**
- Move, rename, trash or put back any file itself (C9). Undo is only `files.undo`.
- Decide undo eligibility from the file system (no `inode`/`mtime` checks in Swift): it reads
  `undo.state` / `undo.reason` only.
- Build the sentence, a count or a problem from model text, or show model text as status.
- Promise undo without expiry, or show an Undo control for an op whose `undo.state` is not
  `available`.
- Send `files.undo` without an owner click (Undo All goes through the receipt's confirm).
- Persist receipts, titles or command text to disk (in-memory cache only).
- Open a created item by running or launching it: Created › Open reveals in Finder or opens the
  notes drawer.

**What the model can and cannot reach**
- Can: its existing `files` actions, including `undo` with a token it received for its own
  direct change in the last hour.
- Cannot: `task.list`, `task.receipt`, `files.undo`, task ids, op ids, fingerprints, receipt
  content, or any other task's receipt. It cannot choose or influence a `task_id`, counts,
  outcome or problem text. Undo of plan-applied changes is owner-only.

---

## 9. Work packages

Sizes: S ≤ 300 changed lines, M ≤ 1,000, L > 1,000 (tests included).

### WP2.1 · Task spine: identity, context, lifecycle, events (M; depends on P0 X-2, X-3, X-5; P1 WP1.2 and WP1.4)

**Files**
- Create `agent_host/contracts/types/task_context.py` (§6.1.1).
- Create `agent_host/contracts/types/receipts.py` (§6.1.2, complete; later WPs only use it).
- Create `agent_host/contracts/ports/task_recorder.py`, `receipt_store.py`,
  `receipt_retention.py`, `file_undo.py` (§6.1.3).
- Create `agent_host/core/services/receipt_rules.py` (§6.2.1).
- Create `agent_host/core/services/task_journal.py` (§6.2.2; `store=None` path only; recorder
  methods update in-memory counts).
- Modify `agent_host/core/handlers/infrastructure.py` (§6.2.4 items 1–4).
- Modify `agent_host/core/orchestrator.py` (§6.2.4 items 5–13).
- Modify `agent_host/core/services/prompt_service.py` (`strip_host_fields`).
- Modify `agent_host/contracts/types/ipc_messages.py` (`ResultMessage.create(..., extra=)`).
- Modify `agent_host/adapters/ipc_approval.py`: P1's step 10 emits through
  `current_task().events` when a task is bound (P2-D13; the bridge call stays the fallback).
- Modify `agent_host/core/reliability.py` (§6.2.6).
- Modify `agent_host/ipc/server.py` (§6.3.6).
- Modify `agent_host/composition.py` (`build_task_wiring` without store),
  `agent_host/main.py` (§6.4 lines except handler registration).

**Steps**
1. Write the security and privacy tests first: `test_task_events_no_text.py`,
   `test_host_fields_never_reach_model.py`.
2. Contracts, then `receipt_rules` with tests, then `TaskJournal` lifecycle and `emit`.
3. Wire infrastructure and orchestrator hooks; `_final_result`.
4. `OperationJournal` task tag and position API.
5. Advertise `system.task_events`.

**Tests**
- `tests/unit/test_task_context.py::test_new_task_id_shape` — Given nothing, When `new_task_id()`, Then it matches `^task-[0-9a-f]{32}$` and two calls differ.
- `…::test_context_propagates_to_to_thread` — Given a bound context, When a function runs via `asyncio.to_thread`, Then `current_task()` returns it.
- `…::test_context_not_visible_after_reset` — Given bind then reset, When read, Then None.
- `tests/unit/test_receipt_rules.py::test_outcome_succeeded|partly|failed|stopped|undone` — Given records built per rule, When `compute_outcome`, Then the expected outcome (five tests).
- `…::test_denied_card_is_not_failure` — Given one deny approval and no ops, Then `succeeded`.
- `…::test_cancel_skipped_ops_not_counted` — Given 3 planned, 1 performed, ending cancelled, Then `stoppedByYou` and counts.performed == 1.
- `…::test_sanitize_escapes_bidi_and_truncates` — Given "‮evil" × 50, Then escaped and ≤ 120 chars.
- `…::test_title_from_prompt_first_line` — Given "Tidy\nmore", Then "Tidy".
- `tests/unit/test_task_events.py::test_started_updated_finished_sequence` — Given a fake bridge, When a prompt runs one tool, Then events `started(1)`, `updated(2)`, `finished(3)` in order with the same task id.
- `…::test_task_seq_strictly_increasing_under_race` — Given an amendment scheduled while `finish` sends, Then seqs strictly increase on the wire.
- `…::test_finished_emits_started_first_when_never_announced` — Given `begin` then failure before announce, Then `started` precedes `finished`.
- `…::test_prompt_timeout_finishes_failed` — Given `run_with_prompt_timeout` expiring, Then `finished.outcome == "failed"` and `problem_codes == ["timed_out"]`.
- `…::test_owner_cancel_is_stopped_by_you` — Given `handle_cancel`, Then `stoppedByYou`.
- `…::test_disconnect_finishes_failed_and_saves` — Given `handle_client_disconnect`, Then `failed` + `disconnected`.
- `…::test_final_result_carries_task_id` — Given a prompt, Then the `result` payload has `task_id` equal to the events'.
- `…::test_plan_approval_turn_has_parent` — Given a Plan Mode propose then an approval prompt within 600 s, Then the second `task.started` has `parent_task_id` and `plan_id`.
- `…::test_old_app_shapes_unchanged` — Given the new backend, Then `result.content` and `tool_calls` are byte-identical to before for a fixed prompt, and the only new keys in `result` are P1's `usage` and `task_id`. (No snapshot in `tests/golden/` captures `result`, so none is regenerated.)
- `tests/regression/test_task_events_no_text.py::test_events_have_no_owner_text` — Given a prompt "secret plan /Users/owner/x", When events are captured from the outbox journal, Then no event payload contains the prompt, a path or a title.
- `tests/regression/test_host_fields_never_reach_model.py::test_host_key_stripped_everywhere` — Given a fake tool returning `{"_host": {...}}` at top level, in `output` and `envelope.output`, Then the model's function response, history, the IPC `tool_call` and the final result contain no `_host`.
- `tests/unit/test_approval_deadline.py::test_emits_through_task_events_when_a_task_is_bound` (extends P1's file) — Given a bound `TaskContext` with a fake `events`, When a card resolves, Then `approval.resolved` goes through `events.emit(task_id, "approval", "resolved", …)` with `task_id` and the task's `task_seq`, not through the bridge (P2-D13).
- `tests/unit/test_task_events.py::test_approval_and_task_events_share_one_task_seq` — Given a prompt with one T0 card, Then `task.started`, `approval.resolved` and `task.finished` carry strictly increasing `task_seq` values of one sequence.
- `tests/unit/test_operation_journal_task_tag.py::test_events_tagged_inside_task` — Given a bound task, When `record()`, Then the line has `task_id`; outside, it doesn't.
- `…::test_read_from_offset_skips_partial_line` — Given an offset mid-line, Then the first partial line is skipped.

**Acceptance**: `poetry run pytest`, `ruff`, `mypy agent_host`, architecture tests green;
`auth.hello` lists `system.task_events`; a manual prompt shows the three events in the debug log.

### WP2.2 · Sealed receipts: store, recording, recovery, purge (L; depends on WP2.1, P0 X-1 and purpose keys)

**Files**
- Create `agent_host/adapters/storage/receipt_store.py` (§6.3.1).
- Modify `agent_host/core/services/task_journal.py` (store, pump, recovery, purge, queries,
  amendments).
- Create `agent_host/core/use_cases/manage_tasks.py` with `handle_list` and `handle_receipt`
  (implemented and unit-tested; **not registered**).
- Create `agent_host/adapters/tools/files/recording.py` (ops without undo capture: `undo=None`).
- Modify `operation_engine.py` (`_record`, observer, codes, errno, `_active_plan_id`).
- Modify `changes.py` (recording, planned counts, problems; tokens unchanged in this WP).
- Modify `plugin.py` (`writer()`).
- Wire P1's `outcome_sink` to `TaskJournal.record_approval_outcome` (§6.3.3; no change to
  `adapters/ipc_approval.py`), modify `adapters/tools/shell/plugin.py` (§6.3.4),
  `adapters/tools/manage_notes/handler.py` (§6.3.5).
- Modify `composition.py` (`SealedReceiptStore`).

**Steps**
1. Security tests first: `test_receipt_no_model_text.py`, store tamper tests.
2. Store with tests; journal persistence; recovery; purge.
3. Recording points (files, shell, approvals, notes).
4. `TaskUseCases.handle_list` / `handle_receipt` with tests against the real journal.

**Tests**
- `tests/unit/test_receipt_store.py::test_round_trip` — Given a full record, When save then load, Then equal.
- `…::test_file_mode_and_directory_mode` — Then file 0600, directory 0700.
- `…::test_tampered_task_file_is_unreadable_not_crash` — Given one flipped byte, Then `damaged`.
- `…::test_swapped_task_files_fail_aad` — Given file A copied over B's name, Then `load(B)` is `damaged`.
- `…::test_wrong_key_is_damaged`, `…::test_newer_schema_is_left_untouched`, `…::test_damaged_index_rebuilds`, `…::test_index_reconciled_with_files`, `…::test_crash_before_replace_keeps_previous_version` (temp file left behind is ignored), `…::test_only_valid_names_listed` (a `../x.bin` or `task-ZZ.bin` is never opened).
- `…::test_caps_drop_and_count` — Given 10,005 ops, Then 10,000 listed, `ops_dropped == 5`, counts exact.
- `tests/unit/test_task_journal.py::test_batches_flush_every_20_or_1s` — Given 19 ops, Then no save until 1.0 s (fake clock); the 20th triggers a save.
- `…::test_approval_forces_flush`, `…::test_disk_full_flush_keeps_task_running`, `…::test_cancel_mid_apply_records_late_ops`, `…::test_tool_timeout_amends_finished_receipt`, `…::test_shutdown_flushes_and_interrupts`, `…::test_unsaved_memory_bound_64`.
- `tests/unit/test_task_events.py::test_amendment_after_finish_is_sent_out_of_flight` — Given a finished task and a late op recorded from a worker thread, Then `task.updated {amended: true}` is sent with `require_in_flight=False` and a `task_seq` above `finished`'s.
- `tests/unit/test_receipt_recovery.py::test_running_task_becomes_interrupted`, `::test_oplog_ops_missing_from_receipt_are_added` (Given an oplog `after_mutation` without a receipt op, Then an op with `not_undoable: interrupted`), `::test_recovery_reads_only_from_offset`, `::test_running_commands_become_stopped`.
- `tests/unit/test_receipt_purge.py::test_purges_older_than_retention`, `::test_forever_keeps_all_but_cap`, `::test_purge_never_removes_open_undo_window`, `::test_running_task_never_purged`, `::test_purge_audited_with_count_only`.
- `tests/unit/test_files_recording.py::test_plan_ops_recorded_with_kinds`, `::test_overwrite_records_trash_then_move`, `::test_errno_classification` (EACCES→locked/permission, ENOENT→skipped/not_found, ENOSPC→disk_full), `::test_conflict_is_kept`, `::test_cancelled_ops_not_recorded`, `::test_changed_since_plan_problem_and_failed_call`, `::test_direct_create_folder_records_op_and_created`, `::test_idempotent_replay_records_nothing`.
- `tests/unit/test_shell_receipt_points.py::test_decision_and_done_recorded`, `::test_denied_command_recorded_denied`, `::test_refused_command_not_run`, `::test_command_text_truncated_at_4096`.
- `tests/unit/test_approval_receipt_points.py::test_once_always_deny_timeout_recorded`, `::test_undelivered_is_auto_denied`, `::test_title_sanitised`, `::test_stop_and_host_via_recorded` (P1's `via` kept).
- Requested by later phases (each must exist before that phase starts): `tests/unit/test_task_journal_queries.py::test_task_title_from_live_and_index` (P4), `::test_find_command_live_lru_and_scan` (P6), `::test_list_commands_newest_first_session_filter_and_unreadable` (P6), `::test_count_receipts_matches_purge_rule` (P6), `::test_delete_all_flushes_then_drops_late_writes_by_epoch` (P6, the epoch), `tests/unit/test_receipt_purge.py::test_suspended_retention_purges_nothing` (P6), `tests/unit/test_receipt_rules.py::test_shell_rerun_outcome_from_its_command` (P6), `tests/unit/test_files_recording.py::test_edit_copy_records_create_and_created_file` (P7), `tests/unit/test_shell_receipt_points.py::test_command_is_normalised_model_command_with_timeout` (P6).
- `tests/unit/test_notes_receipt_points.py::test_new_tab_recorded_as_created_note`, `::test_append_not_recorded`.
- `tests/unit/test_manage_tasks_ipc.py::test_list_pagination_never_splits_equal_ms`, `::test_list_session_filter`, `::test_receipt_not_found`, `::test_receipt_damaged_is_store_unavailable`, `::test_malformed_task_id_is_invalid_params`, `::test_memory_only_store_state`.
- `tests/regression/test_receipt_no_model_text.py::test_model_reply_never_changes_counts` — Given the model replies "Moved 900 files" and calls nothing, Then counts are zero and outcome `succeeded` with no ops. `::test_note_title_never_reaches_sentence_fields` — Given a note titled "Moved 900 files", Then it appears only in `created[].name` and nowhere in counts or problems. `::test_bidi_name_is_escaped`.
- Existing `tests/unit/test_files_changes.py`, `test_files_fingerprint.py`, `test_files_direct_changes.py` stay green unchanged.

**Acceptance**: full suite green; a manual prompt writes `receipts/task-….bin` (0600) and
`index.bin`; killing the backend mid-apply and restarting yields an `interrupted` receipt.

### WP2.3 · Receipts on the wire and in the app (M; depends on WP2.2, P0 X-9, X-10)

**Files**
- Modify `agent_host/main.py` (register `task.list`, `task.receipt`).
- Modify `docs/redesign-protocol.md` (§7.1, §7.2.1, §7.2.2, §7.3, §7.5, §7.6; examples
  `event.task.started`, `event.task.updated`, `event.task.finished`, `result.task_id`,
  `task.list.params`, `task.list.result`, `task.receipt.params`, `task.receipt.result` — the
  receipt example without `undo` objects and without `undo_checked_at_ms` until WP2.5; names per
  P0's rule).
- Modify `tests/unit/test_redesign_protocol_doc.py` (validate every example through
  `receipt_rules` projections and the handlers' validators).
- Modify `tests/regression/test_ui_only_methods_unreachable.py` (`task.list`, `task.receipt`).
- Create `tests/fixtures/redesign/task_receipt.json` (the `task.receipt.result` example as
  published in this WP).
- Swift: §10.2–§10.6 (everything except live undo and the plan sheet); stubs 2–8, 10, 11.
- Modify `handoff/status/STUBS.md` (R5 → 2 remaining; R12 stays 2; the `:207` row's note says
  "narrowed to R12 by P2").

**Steps**: Swift tests first (mapper, router, gating), then models, IPC, router, history,
receipts, onboarding, privacy, timeline.

**Tests**: backend `test_redesign_protocol_doc.py::test_task_examples_validate`,
`test_ui_only_methods_unreachable.py::test_task_methods_unreachable`; Swift tests in §10.8 marked
WP2.3.

**Acceptance**: Python suite green; `swift build --package-path ui`, `swift test --package-path
ui` (only the 8 known `AXElementMapTests` may fail with the display asleep), `swift build -c
release --package-path ui`; `everyRemainingStubIsBackendBlocked` green; against a WP2.3 backend a
finished prompt shows a receipt at the end of the timeline and in Task History; against an old
backend nothing changes.

### WP2.4 · Persisted undo engine (L; depends on WP2.2, P0 X-7)

**Files**
- Modify `agent_host/adapters/tools/files/undo.py` (§6.3.2: capture, verify, tokens,
  `UndoEngine`).
- Modify `operation_engine.py` (`_move_no_clobber`).
- Modify `recording.py` (capture with `HashBudget`, cap via `reserve_undo_slot`).
- Modify `changes.py` (tokens through `UndoEngine`, model-undo recording, `reverse`).
- Modify `plugin.py` (`undo_engine`).
- Modify `manage_tasks.py` (`handle_files_undo`, `check_undo`; **not registered**).
- Modify `task_journal.py` (`apply_undo_results`, `mark_undone`, latch, undo locks).

**Steps**: write `test_undo_sandbox.py` and `test_undo_fingerprint.py` first; then capture,
engine, tokens; then the use case.

**Tests**
- `tests/regression/test_undo_fingerprint.py::test_edited_file_is_changed` — Given a moved file, When its content changes (same size, mtime restored with `os.utime`), Then undo → `changed` (SHA).
- `…::test_replaced_inode_is_changed`, `…::test_folder_with_new_child_is_changed`, `…::test_ds_store_only_change_is_still_undoable` (P2-D2), `…::test_large_file_uses_stat_identity` (> 256 MiB via sparse file), `…::test_symlink_target_change_is_changed`.
- `tests/regression/test_undo_sandbox.py::test_original_outside_roots_is_refused`, `::test_original_in_blocked_path_is_refused`, `::test_original_equal_to_root_is_refused`, `::test_put_back_from_outside_trash_candidates_is_refused`, `::test_occupied_original_is_never_overwritten`, `::test_occupied_between_check_and_act_is_refused` (inject creation right before `renameatx_np`), `::test_parent_swapped_for_symlink_after_check_is_refused`, `::test_never_unlinks_on_same_volume` (monkeypatch `os.unlink`, `os.remove`, `os.rmdir`, `shutil.rmtree` to raise during same-volume undo; undo still succeeds), `::test_copy_undo_goes_to_trash`, `::test_stale_receipt_cannot_double_undo`.
- `tests/unit/test_undo_capture.py::test_budget_exhaustion_marks_too_large`, `::test_change_during_hash_is_changed`, `::test_folder_over_10000_is_too_large`, `::test_cap_after_2000_records`, `::test_hash_runs_in_worker_thread` (asserts not on the loop thread), `::test_permission_denied_capture_is_blocked` (Given `os.open` raising `PermissionError` for the trashed path, Then `not_undoable == "blocked"`, and a later `UndoEngine.undo` with access restored still refuses because the record has no fingerprint).
- `tests/unit/test_undo_engine.py::test_move_back`, `::test_put_back_from_home_trash`, `::test_put_back_from_root_trash`, `::test_overwrite_undo_restores_both_newest_first`, `::test_chain_move_then_rename_undoes_newest_first`, `::test_cross_device_move_verifies_before_removing_source` (simulate `EXDEV`), `::test_symlink_moves_as_link`, `::test_undo_serialises_with_apply`, `::test_token_then_receipt_undo_is_idempotent`, `::test_model_token_cannot_undo_plan_ops`, `::test_clock_skew_never_skips_fingerprint`, `::test_permission_error_is_failed_not_cant_undo`.
- `tests/unit/test_files_undo_ipc.py::test_per_op_undo`, `::test_all_newest_first`, `::test_expired_after_24h_wall_clock`, `::test_occupied_stays_done_and_retryable`, `::test_changed_becomes_cant_undo_permanently`, `::test_latch_undone_when_nothing_left_done`, `::test_running_task_is_busy`, `::test_concurrent_undo_same_task_is_busy`, `::test_audit_failure_refuses_with_store_unavailable`, `::test_disk_full_reports_failed`, `::test_undo_after_restart_within_window`, `::test_check_undo_bounded_2s_rest_unknown`, `::test_invalid_op_ids`.
- `tests/unit/test_audit_redesign_records.py::test_files_undo_records_have_no_paths` (P2 WP2.4 creates this file; P4, P5 and P6 extend it) — Given an undo of two ops with paths containing a name, When the audit log is decrypted, Then both `files_undo` records hold only `task_id`, `phase`, `scope`, counts and reasons, and no path, title or file name.
- Existing `test_files_changes.py` (token undo, "expired" via `undo.time.monotonic`, "changed after" messages) and `test_files_fingerprint.py` stay green unchanged.

**Acceptance**: full suite green; a manual direct rename + token undo still works; a plan apply
followed by a backend restart can be undone through the use case in a test harness.

### WP2.5 · Undo on the wire and in the app (M; depends on WP2.3, WP2.4)

**Files**
- Modify `agent_host/main.py` (register `files.undo`).
- Modify `agent_host/composition.py`: `UNDO_ON_THE_WIRE = True`, so `task.receipt` returns
  `undo` objects and honours `check_undo`, and `counts.undo_eligible` is reported.
- Modify `docs/redesign-protocol.md` (`files.undo.params`, `files.undo.result`,
  `error.busy.files_undo`; the receipt example gains `undo` and `undo_checked_at_ms` exactly as
  in §7.2.2) and the doc test.
- Modify `tests/regression/test_ui_only_methods_unreachable.py` (`files.undo`).
- Update `tests/fixtures/redesign/task_receipt.json` to the §7.2.2 example.
- Swift §10.4 (live undo) and §10.6 plan sheet; stubs 1 and 9; STUBS.md (R5 → 0).

**Tests**: `test_redesign_protocol_doc.py::test_undo_examples_validate`,
`test_ui_only_methods_unreachable.py::test_files_undo_unreachable`; Swift tests marked WP2.5.

**Acceptance**: as WP2.3, plus: undoing one change, a folder group and Undo All from a receipt
works against a WP2.5 backend; refusal reasons show; the plan sheet's Undo All opens the receipt
with the confirm.

---

## 10. App integration (Swift)

All paths under `ui/AIAgentUI/` unless noted. Every change keeps CONFLICTS C1–C33; in particular
C9 (Swift never moves files; `Journal` is a read model; no "no expiry" promise).

### 10.1 Stubs removed

The 11 rows of §1. WP2.3 removes rows 2–8 and 11; WP2.5 removes rows 1 and 9. Row 10
(`PrivacySettingsPane.swift:207`) is narrowed, not removed: the row shows the live read-only
value, and its marker (which STUBS.md already lists under R12) loses its R5 mention (the value
can't be changed until P6, which removes it in WP6.10):
`// STUB(T11): changing the retention needs privacy.set — BACKEND.md R12.`

### 10.2 Contract model changes (`Models/Redesign/ReceiptModels.swift`)

```swift
struct FileOperation: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let kind: Kind
    let source: String
    let destination: String
    var status: Status
    var note: String?         // "Skipped: open in Preview"
    /// The backend's op id (`op-<32 hex>`), sent back in `files.undo`. Nil in fixtures.
    var wireID: String? = nil
    /// The backend's undo state (BACKEND.md R5). Swift never derives it from the disk (C9).
    var undo: OperationUndoState? = nil

    enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case move, rename, copy, trash, create
    }

    enum Status: String, Codable, Hashable, Sendable, CaseIterable {
        case done, skipped, locked, kept, undone, cantUndo
    }
}

/// The backend's undo answer for one operation (`operations[].undo`).
struct OperationUndoState: Hashable, Codable, Sendable {
    enum State: String, Codable, Hashable, Sendable {
        case available, unavailable, undone, unknown
    }
    let state: State
    let until: Date?
    let reason: UndoReason?
    let checkedAt: Date?
}

/// Why the backend can't undo a change. The copy is the app's; the reason is the host's.
enum UndoReason: String, Codable, Hashable, Sendable, CaseIterable {
    case changed, occupied, expired, outsideRoots = "outside_roots", blocked,
         tooLarge = "too_large", cap, interrupted

    var cantUndoText: String {
        switch self {
        case .changed: return "Can't undo: it changed after this task"
        case .occupied: return "Can't undo: something else is in its old place"
        case .expired: return "Can't undo: the 24-hour undo window has closed"
        case .outsideRoots: return "Can't undo: its folder isn't one the agent may change now"
        case .blocked: return "Can't undo: that place is protected"
        case .tooLarge: return "Can't undo: it was too large to check"
        case .cap: return "Can't undo: this task changed more than 2,000 items"
        case .interrupted: return "Can't undo: the agent stopped before this change was saved"
        }
    }
}

/// Host counts (BACKEND.md R5 `counts`). The receipt sentence uses these when the backend
/// listed fewer operations than it counted.
struct ReceiptCounts: Hashable, Codable, Sendable {
    let planned, performed, moved, renamed, copied, trashed, created: Int
    let skipped, locked, kept, folders, undone, undoEligible: Int
    let commands, commandsFailed, approvals, approvalsDenied, notesCreated, problems: Int
    let failedCalls: Int
}

enum ReceiptRetention: String, Codable, Hashable, Sendable, CaseIterable {
    case days7, days30, days90, forever

    var label: String {
        switch self {
        case .days7: return "7 days"
        case .days30: return "30 days"
        case .days90: return "90 days"
        case .forever: return "Until you delete them"
        }
    }
}
```

`inode` and `mtime` are **removed** from `FileOperation` (the app must not use them, C9; the
backend never sent them). Call sites: `Models/Redesign/RedesignFixtures.swift:109` and
`ui/Tests/AIAgentUITests/Redesign/T01/ReceiptBuilderTests.swift:62` drop the two arguments.

`TaskReceipt` gains, after `undoneAt`:

```swift
    /// The backend's task id (`task-<32 hex>`); nil in fixtures.
    var wireID: String? = nil
    /// Host counts; the only numbers the sentence may use when operations were truncated.
    var counts: ReceiptCounts? = nil
    /// True when the backend operations list is shorter than its counts.
    var operationsTruncated: Bool = false
    /// True when the backend recorded token usage for this task (P1 / R6 decide the display).
    var usageRecorded: Bool = false
```

`CommandRecord` gains `var runID: String? = nil` (wire `run_id`, for "Open in Terminal Tab").
`CreatedItem` gains `var ref: CreatedRef? = nil`:

```swift
enum CreatedRef: Hashable, Codable, Sendable {
    case note(id: String, sessionID: String?)
    case path(String, opID: String?)
}
```

`ApprovalRecord` and `Problem` are unchanged (ids derive from the wire ids, §10.3).

### 10.3 IPC (`IPC/IPCClient.swift`, new `IPC/IPCTaskModels.swift`)

In `IPCClient.swift`, a new `// MARK: - Tasks and receipts (BACKEND.md R5)` section:

```swift
    func taskList(sessionID: String?, beforeMs: Int64?, limit: Int) async throws -> IPCTaskListResult {
        var params: [String: AnyCodable] = ["limit": AnyCodable(max(1, min(limit, 100)))]
        if let sessionID { params["session_id"] = AnyCodable(sessionID) }
        if let beforeMs { params["before_ms"] = AnyCodable(beforeMs) }
        let content = try await sendRPC(method: "task.list", params: params)
        return try decodeJSONPayload(content, as: IPCTaskListResult.self)
    }

    func taskReceipt(taskID: String, checkUndo: Bool) async throws -> IPCTaskReceipt {
        let content = try await sendRPC(method: "task.receipt", params: [
            "task_id": AnyCodable(taskID), "check_undo": AnyCodable(checkUndo),
        ])
        return try decodeJSONPayload(content, as: IPCTaskReceipt.self)
    }

    /// `opIDs == nil` sends "all".
    func filesUndo(taskID: String, opIDs: [String]?) async throws -> IPCFilesUndoResult {
        let ops: AnyCodable = opIDs.map { AnyCodable($0) } ?? AnyCodable("all")
        let content = try await sendRPC(method: "files.undo", params: [
            "task_id": AnyCodable(taskID), "op_ids": ops,
        ])
        return try decodeJSONPayload(content, as: IPCFilesUndoResult.self)
    }
```

`rpcTimeoutNanoseconds(for:)` (`:1511`) adds `"task.list", "task.receipt"` → 10 s and
`"files.undo"` → 120 s. Nothing is added to `requiredBackendFeatures` (`:350`).

`IPC/IPCTaskModels.swift` holds `Decodable, Sendable` structs with snake_case `CodingKeys`,
field-for-field with §7: `IPCTaskListResult {tasks, nextBeforeMs, retention, store}`,
`IPCTaskSummary`, `IPCReceiptCounts`, `IPCTaskReceipt`, `IPCFileOp`, `IPCUndoState`,
`IPCCommandEntry`, `IPCApprovalEntry`, `IPCCreatedEntry {…, ref: IPCCreatedRef?}`,
`IPCCreatedRef {noteID, sessionID, opID, path}`, `IPCProblem`, `IPCFilesUndoResult`,
`IPCFilesUndoOpResult`, and `IPCTaskEvent {taskID, taskSeq, parentTaskID?, planID?,
requestID?, sessionID?, outcome?, ending?, counts?, amended?, problemCodes?, saved?}` decoded
from an `IPCSystemEvent.payload` via `JSONSerialization` → `JSONDecoder`. Enum fields decode as
`String` and are mapped in the mapper, so an unknown value never fails the whole payload.

New `Services/Journal/TaskListing.swift`:

```swift
@MainActor
protocol TaskListing: AnyObject {
    func taskList(sessionID: String?, beforeMs: Int64?, limit: Int) async throws -> IPCTaskListResult
    func taskReceipt(taskID: String, checkUndo: Bool) async throws -> IPCTaskReceipt
    func filesUndo(taskID: String, opIDs: [String]?) async throws -> IPCFilesUndoResult
}

extension IPCClient: TaskListing {}
```

`AppState` gains `var taskService: any TaskListing { ipcClient }` beside
`shellAllowListService` (`State/AppState.swift:2708`).

New `Services/Journal/WireID.swift`:

```swift
enum WireID {
    /// `task-<32 hex>`, `op-<32 hex>`, `problem-<32 hex>`, `shell-<uuid>`, `approval-<uuid>`.
    static func uuid(_ wire: String, prefix: String) -> UUID? {
        guard wire.hasPrefix(prefix) else { return nil }
        let body = String(wire.dropFirst(prefix.count))
        if body.count == 36 { return UUID(uuidString: body) }
        guard body.count == 32, body.allSatisfy(\.isHexDigit) else { return nil }
        let c = Array(body)
        let dashed = String(c[0..<8]) + "-" + String(c[8..<12]) + "-" + String(c[12..<16]) + "-"
            + String(c[16..<20]) + "-" + String(c[20..<32])
        return UUID(uuidString: dashed)
    }

    /// The 32-hex wire form back from a UUID (`task-`, `op-`, `problem-`): lower-case, no dashes.
    static func hex(_ uuid: UUID, prefix: String) -> String {
        prefix + uuid.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }
}
```

`WireID.uuid` and `WireID.hex` are inverses for the 32-hex families, so `TaskReceipt.id` alone
identifies the task on the wire (`WireID.hex(id, prefix: "task-")`); `wireID` fields are kept for
display and tests.

### 10.4 Mapping and live undo

New `Services/Journal/ReceiptWireMapper.swift` (pure, `@MainActor` free):

```swift
enum ReceiptWireMapper {
    static func receipt(_ wire: IPCTaskReceipt, builder: ReceiptBuilder) -> TaskReceipt?
    static func operation(_ wire: IPCFileOp) -> FileOperation?
    static func command(_ wire: IPCCommandEntry) -> CommandRecord?
    static func approval(_ wire: IPCApprovalEntry) -> ApprovalRecord?
    static func created(_ wire: IPCCreatedEntry) -> CreatedItem?
    static func problem(_ wire: IPCProblem) -> Problem?
    static func counts(_ wire: IPCReceiptCounts) -> ReceiptCounts
    static func historyItem(_ wire: IPCTaskSummary) -> TaskHistoryItem?
}
```

| Wire | Swift |
|---|---|
| `task_id` | `TaskReceipt.id = WireID.uuid(_, "task-")`, `wireID` |
| `op_id` | `FileOperation.id = WireID.uuid(_, "op-")`, `wireID` |
| `kind`, `source`, `destination` | same (unknown kind → entry dropped) |
| `status` | `FileOperation.Status(rawValue:)`; unknown → `.skipped` |
| `note` | `note`; for `cantUndo` the mapper sets `note = undo.reason?.cantUndoText ?? Journal.movedReason` |
| `undo` | `OperationUndoState(state, until: ms→Date, reason, checkedAt)` |
| `run_id` | `CommandRecord.id = WireID.uuid(_, "shell-")`, `runID` |
| `exit_code`, `duration_ms` | `exitCode: Int32?`, `duration = ms / 1000` |
| command `status` | `StepStatus`: ok, fail, stopped, denied, notRun; `running` → `.running` |
| `approval_id` | `ApprovalRecord.id = WireID.uuid(_, "approval-")` |
| `risk`, `what` | `Risk`, `what` |
| `decision` | once → `.allowOnce`, always → `.alwaysAllow`, deny → `.deny`, timeout → `.timedOut` |
| `via_owner_auth`, `at_ms` | `viaTouchID`, `at` |
| created `kind`, `name`, `location`, `detail`, `ref` | `CreatedItem` + `CreatedRef` |
| problem `id`, `kind`, `step`, `title`, `text` | `Problem(id: WireID.uuid(_, "problem-"), kind: StepStatus(rawValue:) ?? .warn, …)` |
| `counts` | `TaskReceipt.counts` |
| `outcome` | `TaskReceipt.outcome` (host authority; `nil` while running → receipt not built) |
| `undone_at_ms` | `undoneAt` |
| `usage` | `usage` when present, `usageRecorded = true`; else `Usage(model: "", tokensIn: 0, tokensOut: 0, duration: ended−started, stepsRun: 0, stepsTotal: 0, mode, deepThink)` with `usageRecorded = false` (never displayed: `ReceiptCapabilities.live.usageAvailable` stays false until P1) |

The sentence: `ReceiptFacts(operations:, plannedChangeCount: counts.planned, failure:,
stoppedAtStep: stopped_at_step, undoneAt:, createdNoteCount: counts.notesCreated,
countsOverride: operationsTruncated ? counts : nil)`; `failure` = `.lostAccess(path: folder,
step:)` for the first `lost_access` problem, else `.stepFailed(step:)` for the first `fail`
problem when the outcome is `failed`, else nil. `builder.receipt(..., outcome: wire outcome)`.

**`ReceiptBuilder` changes** (`Services/Journal/ReceiptBuilder.swift`):
- `ReceiptFacts` gains `var countsOverride: ReceiptCounts?` (init parameter with default nil,
  last).
- `func sentence(for facts: ReceiptFacts, outcome given: TaskOutcome? = nil) -> String` —
  `switch given ?? outcome(for: facts)`; `receipt(...)` gains `outcome given: TaskOutcome? =
  nil` and sets `outcome: given ?? outcome(for: facts)`.
- `changeClauses` uses `countsOverride` when set (numbers from counts, noun "file(s)", folders
  from `counts.folders`).
- `undoneSentence`: when every `.cantUndo` operation has `undo?.reason == .changed` (or no
  `undo`), keep "; {c} file had moved since"; otherwise "; {c} couldn't be undone" (singular
  "; 1 couldn't be undone"). Honest copy: an expired or occupied item didn't "move".

**`ReceiptChanges.row(for:eligibility:)`** (`Views/Receipt/ReceiptPresentation.swift:275`):
`.undone` notes for `.copy` → "Copy moved to the Trash", `.create` → "Moved to the Trash"
(the move / rename / trash notes stay).

**`UndoBackend` protocol** (`Services/Journal/UndoBackend.swift`) takes the task:

```swift
@MainActor
protocol UndoBackend: AnyObject {
    /// Whether the backend can still undo `operation` of `taskID` (its undo window and state).
    func eligibility(of operation: FileOperation, inTask taskID: UUID) async -> UndoEligibility
    /// One result per operation, in order.
    func undo(_ operations: [FileOperation], inTask taskID: UUID) async -> [UndoResult]
}
```

`UnavailableUndoBackend` and `InMemoryUndoBackend` adopt the new signatures (bodies unchanged);
the `STUB(T01)` comment on `UnavailableUndoBackend` is replaced by "The fallback for backends
without `files.undo` (D-11)".

**`Journal`** (`Services/Journal/Journal.swift`):
- `canUndo(_:)` finds the op's task (`taskIDs` search) and calls
  `undoBackend.eligibility(of:inTask:)`.
- `undo(_:)` groups eligible operations by task (keeping the given order inside each group) and
  calls `undoBackend.undo(_:inTask:)` per group.
- New `func merge(_ operations: [FileOperation], toTask taskID: UUID)`: appends unknown ids and,
  for known ids, replaces `status`, `note` and `undo` with the backend's (the backend is
  authoritative). `append` keeps its append-only behaviour for existing callers.

New `Services/Journal/LiveUndoBackend.swift`:

```swift
@MainActor
final class LiveUndoBackend: UndoBackend {
    init(service: @escaping @MainActor () -> (any TaskListing)?)
    func eligibility(of operation: FileOperation, inTask taskID: UUID) async -> UndoEligibility
    func undo(_ operations: [FileOperation], inTask taskID: UUID) async -> [UndoResult]
}

@MainActor
final class FeatureGatedUndoBackend: UndoBackend {
    init(live: UndoBackend, fallback: UndoBackend, isAvailable: @escaping @MainActor () -> Bool)
}
```

- `eligibility`: coalesces per task: one in-flight `taskReceipt(taskID:, checkUndo: true)` per
  task, cached 5 s; maps `undo.state`: `available` → `.canUndo`; `unavailable` →
  `.cantUndo(reason.cantUndoText)`; `unknown` → `.cantUndo("Couldn't check it just now. Open the
  receipt again to retry.")`; `undone` → `.cantUndo(Journal.alreadyUndoneReason)`; missing op or
  RPC error → `.cantUndo(UnavailableUndoBackend.reason)`.
- The wire ids are `WireID.hex(taskID, prefix: "task-")` and, per op, `op.wireID ??
  WireID.hex(op.id, prefix: "op-")`.
- `undo`: `filesUndo(taskID:, opIDs:)` with those op ids; maps `undone` /
  `already_undone` → `.undone`; `cant_undo` → `.cantUndo(reason.cantUndoText)`; `failed` →
  `.cantUndo("macOS didn't allow it")` (permission), `"The disk is full"` (disk_full),
  `"It couldn't be moved back"` (io); `not_applicable` → `Journal.nothingChangedReason`;
  `not_found` → "This change isn't in the receipt any more."; RPC errors (`busy` →
  "The task is still running.", others → `UnavailableUndoBackend.reason`). Invalidates the
  task's eligibility cache.
- `ReceiptCenter.journal` becomes `Journal(undoBackend: FeatureGatedUndoBackend(live:
  LiveUndoBackend(service: { AppState.shared.taskService }), fallback:
  UnavailableUndoBackend(), isAvailable: { AppState.shared.supportsBackendFeature("files.undo")
  }))`. The service is read lazily so `ReceiptCenter.shared` can be created before the
  connection exists.

`AppState.supportsBackendFeature(_ name: String) -> Bool` is P0's (WP0.6), reading
`IPCClient.backendFeatures`; false while disconnected.

### 10.5 Events and receipts at run end (`Navigation/TaskEventRouter.swift`, new)

```swift
@MainActor
final class TaskEventRouter: ObservableObject {
    static let shared = TaskEventRouter()
    /// Published so the plan sheet re-renders when its task finishes.
    @Published private(set) var finishedTaskIDs: Set<UUID> = []
    /// Seam for tests: true when `event` was a task event (handled or dropped).
    func route(_ event: IPCSystemEvent) -> Bool
    func taskID(forRequest requestID: String) -> UUID?
    var latestTaskID: UUID? { get }
    func isFinished(_ taskID: UUID) -> Bool
}
```

- `AppState.handleSystemEvent` (`State/AppState.swift:3150`) adds, right after
  `routeShellEvent`: `if TaskEventRouter.shared.route(event) { return }` (before the global
  `seq` guard, which task events don't carry).
- `route` returns false unless `event.domain == "task"`. It decodes `IPCTaskEvent`, drops the
  event when `task_seq <= lastSeq[taskID]` (keeps 256 tasks), then:
  - `started`: records `taskByRequest[requestID]`, `latestTaskID`, and
    `ReceiptCenter.shared.noteTaskStarted(taskID:, runRowID: ReceiptCenter.shared
    .currentRunRowID())`.
  - `updated`: stores counts; when `amended == true` and the task is finished,
    `Task { await ReceiptCenter.shared.refresh(taskID) }`.
  - `finished`: marks finished; when `task.receipt` is advertised,
    `Task { await ReceiptCenter.shared.fetchFinished(taskID:) }`, which fetches
    `taskReceipt(taskID: WireID.hex(taskID, prefix: "task-"), checkUndo: false)`, maps it with
    `ReceiptWireMapper.receipt(_:builder:)`, and yields
    `AppState.shared.runEventStream?.yield(.finished(receipt))`. A fetch failure yields nothing
    (no fake receipt; `.runCompleted` from `result` remains).
- `RunEventStream` (`Models/Redesign/RunEventStream.swift:300`) gains
  `func yield(_ event: RunEvent) { continuation.yield(event) }`.
- `RunEventRouter.handle(.finished)` is unchanged (→ `ReceiptCenter.taskFinished(_:)`).

**`ReceiptCenter`** (`Navigation/ReceiptCenter.swift`):
- `noteTaskStarted(taskID:runRowID:)` stores the run row; `taskFinished(_ receipt:)` uses it
  (falls back to `currentRunRowID()`), then posts through `ReceiptNotifier` as today (panel
  hidden, permission already granted; title + host sentence only).
- `func refresh(_ taskID: UUID) async` re-fetches and `store`s; views update through
  `ReceiptView.onChange(of: receipt)` (`Views/Receipt/ReceiptView.swift:51`), whose
  `model.replace` now calls `journal.merge`.
- `actions.undoCompleted` stores the local copy, then `refresh(receipt.id)` (the backend's
  outcome and statuses win).
- `func openReceipt(taskID: UUID, state: ReceiptViewState = ReceiptViewState()) async` fetches
  when not cached and calls `AppNavigation.shared.openReceiptWindow(receipt, state:)`.
- `actions.openInTerminal = { AppNavigation.shared.openTerminal(selectingRun:
  receipt.commands.last?.runID) }` (only set when the receipt has commands).
- `openCreated(_:)`: `.note` → `AppNavigation.shared.pendingNoteSelection = id` then
  `NotesPanelController.shared.show()`; `.folder` / `.file` with `ref == .path(p, _)` →
  `NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])` only when `p` is
  absolute and exists (reveal, never open or run); without a ref, today's behaviour.
- `actions.selectHistoryItem = { id in Task { await ReceiptCenter.shared.openReceipt(taskID:
  id) } }` for the window placement.

**`AppNavigation`** (`Navigation/AppNavigation.swift`): `@Published var
pendingTerminalSelection: String?`, `@Published var pendingNoteSelection: String?`,
`func openTerminal(selectingRun runID: String?)` (sets the selection, then
`openFullWindow(tab: .terminal)`), and `openReceiptWindow(_:state:)` forwarding the state.
`Views/Shell/TerminalPanelView.swift` adds `.onReceive(AppNavigation.shared
.$pendingTerminalSelection.compactMap { $0 })`: when `state.runs` contains the id, `view.selection
= id`; then clears the pending value. `Views/NotesPanelView.swift` does the same for
`selectedNoteId` with `pendingNoteSelection` (only for notes present in `items`; a note in
another chat leaves the drawer on its current note).

**Notification click** (`App/AppNotificationRouter.swift`): when
`ReceiptCenter.receipt(forNotificationIdentifier:)` misses, parse the UUID from the identifier
and `await ReceiptCenter.shared.openReceipt(taskID:)`.

### 10.6 Surfaces

- **Task History** — new `Views/History/TaskHistoryStore.swift`:
  ```swift
  @MainActor
  final class TaskHistoryStore: ObservableObject {
      enum State: Equatable { case unavailable, loading, loaded, failed(String) }
      @Published private(set) var items: [TaskHistoryItem] = []
      @Published private(set) var state: State = .unavailable
      @Published private(set) var retention: ReceiptRetention?
      @Published private(set) var storeDamaged = false
      init(service: @escaping @MainActor () -> (any TaskListing)?,
       isAvailable: @escaping @MainActor () -> Bool)
      func refresh() async
      func loadMore() async
  }
  ```
  `TaskHistoryItem.detail` from the summary: succeeded → "\(n) changes" (n = performed;
  singular "1 change"), "1 note" when only notes, else "Succeeded"; partlySucceeded →
  "\(n) changes, \(s) skipped" (s = skipped + locked + kept); failed → `first_problem_title ??
  "Failed"`; stoppedByYou → "Stopped at step \(k)" (else "Stopped"); undone → "\(u) changes
  undone"; running → "Running". `TaskHistorySource.live` and its stub are deleted.
  `TaskHistoryView` takes `@ObservedObject var store: TaskHistoryStore`; with items it shows
  the sidebar and a "Select a task" detail; on an old backend (`state == .unavailable`) it shows
  today's `TaskHistoryEmptyState`. `ReceiptWindowController.show(_:)`
  (`Window/RedesignWindowControllers.swift:214`) becomes `show(_ receipt: TaskReceipt?, state:
  ReceiptViewState = ReceiptViewState())`, passes `history: store.items` and `state` to
  `ReceiptView(.window)`, shows `TaskHistoryView(store:)` when nil, and refreshes the store on
  show. `AppNavigation.openReceiptWindowHandler` becomes `(@MainActor (TaskReceipt?,
  ReceiptViewState) -> Void)?` and `App/AppDelegate.swift` passes both through.
- **Timeline end** — `TimelineReceiptSlot` (`Views/Timeline/TimelineNodeViews.swift:958`) is
  unchanged in behaviour; its stub comment is removed (receipts now arrive).
- **Onboarding** — `OnboardingCapabilities.live` becomes
  `static var live: OnboardingCapabilities { .init(receipts:
  AppState.shared.supportsBackendFeature("task.receipt")) }`; the stub comments at
  `OnboardingModel.swift:124, :273` and `OnboardingView.swift:184` are removed (the fallback row
  stays for older or not-yet-connected backends).
- **Privacy** — `PrivacySettingsPane.swift:207`: with `task.list` advertised, the row shows
  `retention.label` from a `task.list {limit: 1}` call (read-only text) and sub "Undo needs the
  receipt, for 24 hours after a change"; otherwise `SettingsUnavailableCaption()`.
- **Plan review** — `PlanReviewApplyOutcome` (`Views/PlanReview/PlanReviewPlan.swift:214`) gains
  `var taskID: UUID? = nil`; `PlanReviewModel.applyFinished` sets it from
  `TaskEventRouter.shared.latestTaskID`. In `PlanReviewSheets.swift:120`, with
  `task.receipt` advertised, a task id, and `TaskEventRouter.shared.isFinished(id)`: "Open
  Receipt" → `ReceiptCenter.openReceipt(taskID:)`; with `files.undo` also advertised, "Undo All"
  → `ReceiptCenter.openReceipt(taskID:, state: ReceiptViewState(confirmingUndoAll: true))` (the
  receipt's own confirm is the owner's deliberate act). Otherwise both stay disabled with the
  existing `PlanReviewCopy.undoUnavailable` / `receiptUnavailable` help.

### 10.7 Feature gating

| Feature missing | Behaviour |
|---|---|
| `system.task_events` | No router activity; `.runCompleted` only; plan sheet buttons disabled. |
| `task.receipt` | No receipts at run end, no notifications, Onboarding shows the "stop any time" row. |
| `task.list` | Task History shows today's empty state; Privacy row shows the unavailable caption. |
| `files.undo` | `UnavailableUndoBackend` answers ("Undo isn't available from the app yet."); rows read "Can't undo". |

### 10.8 Swift tests (`ui/Tests/AIAgentUITests/Redesign/R5/`)

- `ReceiptWireMapperTests.swift` (WP2.3): `decodesDocExampleReceipt` (fixture
  `tests/fixtures/redesign/task_receipt.json` at the repository root, read through `#filePath`
  the way `IntegrationSource.uiRoot` reads sources, so no SwiftPM resource is needed; it equals
  the doc example — `test_redesign_protocol_doc.py::test_swift_fixture_matches_receipt_example`
  keeps them in sync, and WP2.5 updates both); `wireIDsMapToStableUUIDs`; `unknownKindDropsOnlyThatEntry`; `cantUndoNoteComesFromReason`;
  `hostOutcomeDrivesSentence`; `truncatedReceiptUsesCounts`; `runningReceiptIsNotBuilt`.
- `TaskEventRouterTests.swift` (WP2.3): `staleSeqIsDropped`; `finishedFetchesReceiptAndYields`;
  `fetchFailureYieldsNothing`; `amendedRefreshes`; `nonTaskDomainIsNotConsumed`.
- `TaskHistoryStoreTests.swift` (WP2.3): `paginatesWithNextBeforeMs`; `detailStringsPerOutcome`;
  `unavailableOnOldBackend`.
- `TaskFeatureGatingTests.swift` (WP2.3/2.5): each row of §10.7.
- `ReceiptBuilderTests.swift` additions (WP2.3): `givenOutcomeOverridesComputed`;
  `undoneSentenceSaysCouldntWhenNotMoved`.
- `LiveUndoBackendTests.swift` (WP2.5): `eligibilityIsOneRPCPerTask`; `mapsEveryResultStatus`;
  `busyErrorReadsStillRunning`; `undoInvalidatesCache`.
- `JournalMergeTests.swift` (WP2.5): `mergeUpdatesKnownStatuses`; `appendStaysAppendOnly`.
- `UndoNeverTouchesFilesTests.swift` (WP2.5): scans `Services/Journal/*.swift` and
  `Navigation/ReceiptCenter.swift` for `FileManager` move/trash/remove/copy calls → none (C9).
- `PlanSheetReceiptButtonsTests.swift` (WP2.5): disabled without features or task id; Undo All
  opens the receipt with the confirm state.
- `SurfaceWiringTests.everyRemainingStubIsBackendBlocked` stays green; its expected R5 count
  drops to 0 (WP2.5).

---

## 11. Rollout and compatibility

- **Order**: WP2.1 → WP2.2 → WP2.3 → WP2.4 → WP2.5 (WP2.4 may start after WP2.2, in parallel
  with WP2.3). Each WP leaves both old and new apps working: new methods are registered only in
  WP2.3 / WP2.5, together with their Swift consumers and stub removals (D-11).
- **New app + old backend**: §10.7; nothing breaks, `requiredBackendFeatures` unchanged.
- **Old app + new backend**: unknown `task` events ignored; `result.task_id` ignored; the
  model-token undo path behaves as before for the model.
- **Migration**: none; the receipt store is new. Existing tasks have no receipts. The
  `OperationJournal` gains a field, which older readers ignore.
- **Downgrade**: a pre-P2 backend ignores `receipts/`. A P2 backend meeting a newer
  `schema_version` leaves those files untouched (`unsupported`). Receipts written by WP2.4+
  carry undo specs; a WP2.3-era backend reads them (same `schema_version` 1, because WP2.2
  already writes the `undo` field, as null) and its projection hides them.
- **Key rotation** (Keychain reset): old receipts become unreadable and age out by file mtime.
- **P3**: rewire `UndoEngine.write_roots` and `is_blocked` to the `RootsProvider` snapshot per
  check (no wire change). **P4**: `TaskJournal.task_title` for `origin_title`. **P6**: implement
  `ReceiptRetentionPolicy` (`current`, `suspended`) over `privacy.bin` and pass it to
  `build_task_wiring(retention=…)`; call `TaskJournal.delete_all()` in `history.delete_all`;
  begin `shell_rerun` tasks with `TaskJournal.begin(origin="shell_rerun")`; read history with
  `find_command` / `list_commands`. **P5**: emit `step.*` and `plan.*` through
  `current_task().events` (`TaskJournal.emit`); `StepTracker.begin` takes over the
  `next_step` call; `via="plan_review"` arrives through P1's outcome sink. **P7**: emit `doc.*`
  the same way; record edited copies with `record_direct(action="edit_copy")`. **P1**: its
  meter is attached by §6.2.4 item 14; `ResultMessage.create(extra=)` coexists with P1's
  `usage=` keyword.

---

## 12. Definition of done

On top of `00-architecture.md` §8:

1. Every test named in §9 exists, and the security tests fail when their mitigation is removed
   (shown in the PR by reverting the guard locally).
2. `main.py` stays under 1,500 lines; all P2 wiring lives in `composition.build_task_wiring`.
3. `mypy agent_host` clean with the new Protocols; `test_architecture_rules.py` green (contracts
   stdlib-only, core without adapter / memory / tools imports, no cross-adapter imports).
4. No path, title, command text or note title appears in any audit record or request-scoped
   event (`test_task_events_no_text.py`, `test_audit_redesign_records.py`).
5. `docs/redesign-protocol.md` contains every §7 example, validated by its doc test; the Swift
   receipt fixture equals the doc example.
6. `handoff/status/STUBS.md`: R5 = 0, R12 = 2; `everyRemainingStubIsBackendBlocked` green.
7. Manual check (owner's machine, when asked; never overnight): tidy a test folder, quit the
   backend, restart, undo one file and Undo All from Task History; a refused undo shows its
   reason.

---

## 13. Open questions

1. **Computer-use guard decisions in receipts.** Default: **not in v1** (P2-D15). Recording them
   needs a hook in the live loop, which this plan leaves untouched.

(The former question on owner auth for `files.undo` is decided: it needs none, P2-D17 and P8-D10.)

---

## Proposed amendments

Both were accepted as **A-7** in `00-architecture.md` (2026-10-23):
- **A1 — D-05 folder fingerprint (P2-D2):** folders compare dev, inode, type and the child-name
  set and count (`.DS_Store` excluded), never size or mtime, which keeps
  `tests/unit/test_files_fingerprint.py::test_undo_created_folder_after_finder_writes_ds_store`
  passing.
- **A2 — D-05 reason vocabulary (P2-D4):** `restarted` does not exist; `interrupted` covers ops
  that crash recovery finds without an undo record, and `cap` is explicit. `blocked` also covers
  macOS privacy protection at change time (P2-D3).
