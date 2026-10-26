# 90 · Cross-phase interface registry

The one place Codex looks up a name that crosses a phase boundary. Every row gives the exact
signature or wire shape, the phase and work package (WP) that builds it, and the phases that use
it. Ownership follows A-13: **P0** owns X-1…X-10 and the Swift foundations, **P1** owns
`approval.resolved`, `Usage` and the reserved card keys, **P2** owns tasks, receipts and the
journal, **P3** owns `RootsProvider` / `RootsSnapshot`, **P4** owns `PolicyGate`. If a phase spec
and this file disagree, the owning phase's spec wins and this file is the bug.

Abbreviations: `C` = `agent_host/contracts`, `Co` = `agent_host/core`, `A` = `agent_host/adapters`.

---

## 1. Rules every phase follows

| Rule | Where defined |
|---|---|
| Time is `Clock.wall_ms()` (epoch ms) or `Clock.monotonic_ms()` (ms). No `now_ms()`, `monotonic()`, seconds, or a second clock. Internal `time.monotonic()` stays only where tests patch it (`files/undo.py`). | P0-D14 |
| Errors: use cases raise a reason-carrying exception; handlers reply `reason_error(request_id, reason, message, *, extra=None)`. Only the 17 D-24 reasons exist. | P0 X-3 |
| Owner auth: `owner_auth.verify("<method literal>", params, OwnerAuthClaim.from_params(str(client.address), params))`; refuse with `owner_auth_error_reason(result)`. No handler reads `owner_authenticated` directly. | P0 X-4, A-12 |
| Request-scoped events go through `current_task().events.emit(task_id, domain, action, payload, *, require_in_flight)` (P2's `TaskJournal.emit`), which adds `task_id` and allocates `task_seq`. Only code with no bound task calls the bridge. | P2-D13, P0-D17 |
| Broadcast events: `await ipc_bridge.broadcast_lifecycle(domain, action, payload)`, after the reply. | P0 X-2 |
| Mutating handlers: validate → (owner auth) → audit → commit → reply → broadcast. A **narrowing** applies even if its audit or write fails and its result carries `"audit": "store_unavailable"`; a failed write leaves the store marked damaged. Loosening refuses on either failure. | D-22, A-6 |
| A non-handler feature flag is added with `IPCServer.advertise_feature(name)` and appended to `handle_version`'s list in the same WP. | P0-D18 |
| Doc examples: `<method>.params`, `<method>.result`, `event.<domain>.<action>[.<variant>]`, `error.<reason>[.<case>]`; names match `[\w.]+`. | P0 §7 item 6 |
| A new UI-only method is appended to `UI_ONLY_METHODS` and to `docs/redesign-protocol.md` §6 in the same commit. | P0 X-9 |

---

## 2. Contracts (Ring 0) types and ports

| Name | Signature / shape | File | Built in | Used by |
|---|---|---|---|---|
| `fold_path` | `(path: str) -> str`: NFC, `/System/Volumes/Data` stripped, trailing `/` removed, casefolded | `C/ports/roots.py` | P0 WP0.1 | P3 (every deny-side comparison) |
| `BlockedEntry` | `(key: str, label: str, name_prefix: str = "", path: str = "", liftable: bool = False)`; `.covers(folded)` | `C/ports/roots.py` | P0 WP0.1 | P3 (listing, lift), P6, P7 |
| `BlockedSet` | `(entries: tuple[BlockedEntry, ...], lifted: tuple[str, ...] = (), existing_cloud_folders: bool = False)`; `.match(path) -> BlockedEntry \| None`, `.match_any(paths)`, `.with_lifted(keys) -> BlockedSet`, `.labels`. P0's builder enables only the existing A-21 cloud shapes; `with_lifted` clears that compatibility flag and uses P3's explicit keys. Non-liftable store/install denies always win. | `C/ports/roots.py` | P0 WP0.1 (A-3, A-21) | P2 undo, P3 snapshot, P4 WP4.3, P6 re-run cwd, P7 |
| `BLOCKED_REASON` | `"blocked_path"` | `C/ports/roots.py` | P0 WP0.1 | all path refusals |
| `StoreState` | `Literal["ok", "missing", "damaged"]` | `C/types/store_state.py` | P0 WP0.2 | every sealed store |
| `audit_digest` | `(value: bytes) -> str` = `sha256:` + first 32 lowercase hex characters; internal HMAC tags remain full length | `C/types/audit.py` | P0 WP0.8 / H5 | shell, CLI, computer use, P2–P8 audit producers |
| `ErrorReason`, `ERROR_REASONS`, `REASON_CODES` | the 17 D-24 reasons; `invalid_params` −32602, `store_unavailable` −32603, rest −32600 | `C/types/ipc_errors.py` | P0 WP0.4 | all handlers |
| `RequestRefused` | `(reason: ErrorReason, message: str, *, extra: Mapping[str, Any] \| None = None)` | `C/types/ipc_errors.py` | P0 WP0.4 | use cases (P3 `FolderRefused`, P4 `SettingsStoreError`, P5 `SteerRefused` / `PlanReviewError`, P6 `PrivacyStoreError`, P8 `OwnerAuthRefused` are phase-local equivalents converted the same way) |
| `reason_error` | `(request_id, reason, message, *, extra=None) -> ErrorMessage`; `refusal_error(request_id, refusal)` | `C/types/ipc_errors.py` | P0 WP0.4 | all handlers |
| `BROADCAST_DOMAINS` | `{"permissions", "rules", "folders", "privacy", "notes", "owner_auth"}` | `C/types/ipc_messages.py` | P0 WP0.4 (`owner_auth` requested by P8) | P3, P4, P6, P8 |
| `REQUEST_DOMAINS` | `{"task", "step", "plan", "approval", "doc"}` | `C/types/ipc_messages.py` | P0 WP0.4 | P1, P2, P5, P7 |
| `SystemMessage.task_event` | `(request_id, *, domain, action, task_seq: int, payload=None) -> SystemMessage` | `C/types/ipc_messages.py` | P0 WP0.4 | the bridge only |
| `OutboxEntry`, `OutboxJournal` | Frozen ACK metadata; `load() -> tuple[OutboxEntry, ...]`, `save(entries) -> None`; no payload replay, private atomic snapshots, AdapterError on failure | `C/ports/outbox_journal.py`; concrete `memory/outbox_journal.py` | P0 WP0.4 / A-18 | `OutboundMessageQueue` (port injected at composition root), P6 history deletion |
| `ResultMessage.create` | `(request_id, content, tool_calls=None, *, usage=None, extra=None, doc=None)`; `extra` keys merge into `result` (`content`, `tool_calls`, `usage`, `doc` refused) | `C/types/ipc_messages.py` | `usage` P1 WP1.4, `extra` P2 WP2.1, `doc` P7 WP7.2 | only P1's `_final_result` helper in `process_prompt` |
| `OwnerAuthMode`, `OwnerAuthState` | `Literal["asserted", "signed"]`, `Literal["verified", "absent", "invalid"]` | `C/ports/owner_auth.py` | P0 WP0.5 | P3–P8 |
| `OwnerAuthClaim` | `(connection_id: str, asserted: object \| None, envelope: Mapping[str, object] \| None = None)`; `.from_params(connection_id, params)` | `C/ports/owner_auth.py` | P0 WP0.5 (A-12) | P0 `tool.confirm`, P3, P4, P5, P8 |
| `OwnerAuthResult` | `(state, mode, detail="", reason: ErrorReason \| None = None, key_fp: str \| None = None, message="")`; `.verified`, `.audit_fields()` | `C/ports/owner_auth.py` | P0 WP0.5 (`reason`/`key_fp`/`message` requested by P8) | P3, P4, P5, P8 |
| `OwnerAuthVerifier` | Protocol: `mode -> OwnerAuthMode`; `verify(method, params, claim: OwnerAuthClaim) -> OwnerAuthResult` (never raises) | `C/ports/owner_auth.py` | P0 WP0.5 | P3, P4, P5, P8 |
| `verify_asserted_claim`, `owner_auth_error_reason` | `(claim) -> OwnerAuthResult`; `(result) -> ErrorReason \| None` (`result.reason` first) | `C/ports/owner_auth.py` | P0 WP0.5 | adapters, handlers |
| `Clock` | Protocol: `wall_ms() -> int`, `monotonic_ms() -> int` | `C/ports/clock.py` | P0 WP0.5 | P1, P2, P3, P4, P5, P6, P8 |
| `HOST_CARD_KEYS` | `{approval_id, expires_at_ms, timeout_ms, task_id, action_id, digest, preapproved, via, ref}` | `C/types/approval.py` | P1 WP1.2 (`digest`/`preapproved`/`via` requested by P5, `ref` by P7) | P4, P5, P7 |
| `ApprovalResolution`, `ApprovalVia` | `once \| always \| deny \| timedOut \| disconnected \| undelivered`; `card \| stop \| host \| plan_review` | `C/types/approval.py` | P1 WP1.2 (A-9) | P2 receipts, P5 |
| `ApprovalOutcome` | `(approval_id, request_id, tool, decision, via, owner_authenticated, at_ms, waited_ms, timeout_ms, rule_id: str \| None = None)`; `.effective`, `.to_wire()` (`approval_id, decision, via, at_ms`, plus `rule_id` when set), `.to_audit(risk=)` | `C/types/approval.py` | P1 WP1.2 (`rule_id` requested by P4) | P2, P4, P5 |
| `ApprovalOutcomeSink` | `Callable[[ApprovalOutcome, ApprovalRequest], None]` | `C/types/approval.py` | P1 WP1.2 (request arg requested by P2) | P2 (`TaskJournal.record_approval_outcome`) |
| `ApprovalRequest` additions | `action_id: str \| None = None`, `rule: RuleKey \| None = None` (P4 WP4.2); `subject: ApprovalSubject \| None = None` (P5 WP5.4); `ref: str = ""` (P7 WP7.3) | `C/types/approval.py` | as listed | `IPCApprovalPort` |
| `ApprovalSubject` | `(kind: Literal["file_plan"], plan_id: str, digest: str)` | `C/types/approval.py` | P5 WP5.4 | P5 pre-approval |
| `ModelCallUsage`, `Usage`, `UsageSink`, `bind_usage_sink`, `reset_usage_sink`, `report_model_usage` | `Usage(model_calls, calls_reported, models, tokens_in, tokens_out, tokens_thinking, duration_ms, mode, deep_think, steps_run=None, steps_total=None).to_wire()`; tokens absent when unreported | `C/types/usage.py` | P1 WP1.4 | P2 (receipts), P5 (`steps_*`), P6 (re-run meter) |
| `TaskContext` | `(task_id, request_id, session_id, origin: TaskOrigin, started_at_ms, recorder: TaskRecorder \| None = None, events: TaskEvents \| None = None)` | `C/types/task_context.py` | P2 WP2.1 (`events` requested by P1, P5, P7) | P1, P4, P5, P6, P7 |
| `current_task`, `bind_task`, `reset_task`, `new_task_id`, `is_task_id` | `() -> TaskContext \| None`; ids `task-<32 hex>` | `C/types/task_context.py` | P2 WP2.1 | P1, P4, P5, P6, P7 |
| `TaskOrigin` | `Literal["prompt", "shell_rerun"]` | `C/types/task_context.py` | P2 WP2.1 | P6 |
| `TaskRecorder` | Protocol (thread-safe, never raises): `reserve_undo_slot`, `count_planned`, `count_failed_call`, `record_file_ops`, `record_command`, `finish_command`, `record_approval`, `record_created`, `record_problem`, `mark_undone`, `current_step`, `writer` | `C/ports/task_recorder.py` | P2 WP2.1 | files, shell, notes adapters; P6, P7 |
| `TaskEvents` | Protocol (event loop): `async emit(task_id, domain, action, payload, *, require_in_flight) -> bool` | `C/ports/task_recorder.py` | P2 WP2.1 | P1, P5, P7 |
| Receipt value types | `FileOpEntry`, `UndoSpec`, `UndoFingerprint`, `CommandEntry`, `CommandUpdate`, `ApprovalEntry`, `CreatedEntry`, `ProblemEntry`, `TaskCounts`, `TaskSummary`, `ReceiptRecord`, `ReceiptLimits`, `ReceiptRetention`, `RETENTION_DAYS`, `DEFAULT_RECEIPT_RETENTION`, `UNDO_WINDOW_MS` | `C/types/receipts.py` | P2 WP2.1 | P4, P6, P7 |
| `CommandEntry` | `(run_id, command, command_truncated, cwd, decision, status, step, started_at_ms, background=False, exit_code=None, duration_ms=None, note=None, timeout_s=None, timed_out=False, rerun_of=None)`; `command` = the normalised model command | `C/types/receipts.py` | P2 WP2.1 (`timeout_s`, `timed_out`, `rerun_of` and the command rule requested by P6) | P6 |
| `CommandHistoryEntry`, `CommandPage` | `(run_id, task_id, session_id, command, cwd, started_at_ms, duration_ms, exit_code, timed_out, stopped, refused, denied, background, timeout_s, rerun_of)`; `(entries, next_before_ms, unreadable_tasks)` | `C/types/receipts.py` | P2 WP2.2 (requested by P6) | P6 |
| `ReceiptStore` | Protocol: `load_index`, `save_index`, `load`, `save`, `delete`, `stored_task_ids`, `file_mtime_ms`, `delete_all` | `C/ports/receipt_store.py` | P2 WP2.1 | P2 journal |
| `ReceiptRetentionPolicy` | Protocol: `current() -> ReceiptRetention`, `suspended() -> bool`; `FixedReceiptRetention` | `C/ports/receipt_retention.py` | P2 WP2.1 (`suspended` requested by P6) | P6 `SealedPrivacyStore` |
| `FileUndoPort`, `UndoCheck`, `UndoAttempt` | `quick_check_many(specs, *, now_ms, budget_s)`, `undo(spec, *, now_ms, task_id, op_id)` | `C/ports/file_undo.py` | P2 WP2.1 | P2 use cases |
| `FolderMode`, `Access`, `DecisionReason`, `PathDecision` | `readOnly \| readWrite`; `read \| write`; `ok \| no_folders \| outside \| read_only \| blocked \| withheld`; `(allowed, reason, root=None, matched=None)` (`matched` = blocked label) | `C/ports/roots.py` | P3 WP3.1 | P2, P4, P6, P7 |
| `RootsSnapshot` | `(version, read_roots, write_roots, blocked: BlockedSet, withheld=())` — exactly five fields (A-5); `.blocked_match`, `.governing`, `.decide(canonical, existing_prefix, access)`, `.protected_inside`, `.outermost_read_roots`, `.carve_outs` | `C/ports/roots.py` | P3 WP3.1 | P2, P4, P6, P7 |
| `RootsProvider` | Protocol: `snapshot() -> RootsSnapshot` (cheap, never raises) | `C/ports/roots.py` | P3 WP3.1 | files, shell, CU, infra, P7 |
| `write_narrowed`, `is_under`, `is_under_folded` | `(old, new) -> bool`; component-wise containment | `C/ports/roots.py` | P3 WP3.1 | P3 |
| `FolderStore`, `FolderListing`, `FolderEntry`, `BlockedLocation`, `CeilingEntry`, `FolderPlan`, `FolderCommit(…, saved=True)`, `FolderRefused` | §6.1 of `04-…` | `C/ports/folder_store.py` | P3 WP3.2 | P3 |
| `ShellSandbox`, `CAP_SHELL_READ_ONLY_PATHS` | `(generation, write_roots, read_only_paths, home, base_path)`; `"shell.read_only_paths"` | `C/types/shell_sandbox.py` | P3 WP3.1 | shell, CU |
| `ComputerShellContext` | `(home, sandbox_for, redact, assess=None, read_only_paths_supported=False)` | `C/types/computer_shell.py` | P3 WP3.4 | CU |
| Permission catalogue | `PermissionLevel`, `ActionPolicy`, `CATALOGUE`, `CATALOGUE_BY_ID`, `LevelsSnapshot`, `ActionMatch`, `GateOutcome`, `PolicyLookup = Callable[[tuple[str, ...]], PermissionLevel]`, refusal texts, `card_quote`, `SettingsStoreError` | `C/types/permissions.py` | P4 WP4.1 | shell plugin, CU, P7 mapping row |
| `PermissionLevelStore`, `ActionClassifier` | `load()`, `save(levels, *, expected_version)`, `mark_damaged()` (A-6); `classify(tool, args)`, `reachable_actions(tool)` | `C/ports/permissions.py` | P4 WP4.1 | P4 |
| Rules v2 | `RuleKey`, `AlwaysAllowRule`, `RulesSnapshot(…, unsaved=False)`, `RuleRecorder = Callable[[RuleKey], Awaitable[str \| None]]`, `TaskTitleLookup` | `C/types/rules.py`, `C/ports/rules.py` | P4 WP4.1 / WP4.6 | `IPCApprovalPort`, shell plugin |
| `ShellToolContext` additions | `policy_level: PolicyLookup \| None = None` (P4 WP4.3); `origin: Literal["model", "owner_rerun"] = "model"`, `rerun_of`, `rerun_of_task_id`, `rerun_recorded_cwd` (P6 WP6.5) | `C/types/tool_context.py` | as listed | shell plugin |
| `FileToolContext` additions | `on_plan_progress` (P5 WP5.5); `send_doc_event` (P7 WP7.2) | `C/types/tool_context.py` | as listed | files plugin |
| Steps, steering, plans | `StepRecord`, `StepStatus`, `SteerEntry`, `SteerRefused`, `PlanSnapshot`, `PlanOpView`, `PlanRef`, `PreapprovalGrant`, `PlanOpProgress`, `PlanReviewError` | `C/types/steps.py`, `steering.py`, `plan_review.py` | P5 WP5.1 / 5.2 / 5.4 | P5 |
| `FilePlanPort`, `PlanPreapprovalPort` | `describe(plan_id)`, `exclude(...)`; `consume(*, session_id, client_address, plan_id, digest, requires_owner_auth) -> PreapprovalGrant \| None` | `C/ports/file_plans.py`, `plan_preapproval.py` | P5 WP5.4 / 5.7 | `IPCApprovalPort`, orchestrator |
| Notes metadata | `NoteMeta`, `normalize_tags`, `normalize_group`, `kind_from_text`, `NoteMetaError` | `C/types/notes_meta.py` | P6 WP6.1 | P6 |
| Privacy | `PrivacySettings`, `SentToGeminiFacts`, `AuditStatus`, `PrivacyStoreError`; `PrivacySettingsPort`, `AuditStatusPort` | `C/types/privacy.py`, `C/ports/privacy.py` | P6 WP6.7 / 6.9 | P6 |
| Shell history | `RUN_ID_RE`, `HistoryScope`, `RerunDecision`, `ShellSessionView.current_cwd(session_id, client_address)` | `C/types/shell_history.py`, `C/ports/shell_sessions.py` | P6 WP6.5 | P6 |
| Documents | `DocContext`, `VerifiedCitation`, `DocReadSummary`, `DocAnswerOutcome`, `doc_block`, `DocContextError`; `DocSessions` | `C/types/documents.py`, `C/ports/documents.py` | P7 WP7.1 / 7.2 | P7 |
| Owner-auth (P8) | `OWNER_AUTH_METHODS`, `OwnerAuthEnvelope`, `OwnerKeyInfo`, `OwnerAuthStatus`, `OwnerAuthChallenge`, `PreparedRegistration`, `OwnerAuthRefused`; `OwnerAuthAuthority` | `C/types/owner_auth.py`, `C/ports/owner_auth.py` | P8 WP8.1 / 8.2 | P8 |

---

## 3. Core services, use cases and orchestrator hooks

| Name | Signature | File | Built in | Used by |
|---|---|---|---|---|
| `IPCBridge.broadcast_lifecycle` | `async (domain, action, payload) -> int` (global `seq`) | `Co/services/ipc_bridge.py` | P0 WP0.4 | P3, P4, P6, P8 |
| `IPCBridge.send_task_event` | `async (*, client, request_id, domain, action, payload, require_in_flight=True, task_seq=None) -> bool` | `Co/services/ipc_bridge.py` | P0 WP0.4 (`task_seq` requested by P2) | P1 (pre-P2 fallback), P2 `TaskJournal.emit` |
| `IPCBridge.release_task_events` | `(request_id) -> None` | same | P0 WP0.4 | P2 |
| `IPCBridge.is_request_cancelled` | `(request_id) -> bool` | same | P0 WP0.4 (requested by P1) | P1 `IPCApprovalPort` |
| `InfrastructureHandlers._verify_owner_auth` | `(method, params, connection_id) -> bool` | `Co/handlers/infrastructure.py` | P0 WP0.5 | T0 `tool.confirm` (P8 replaces the block) |
| `resolve_approval_timeout_s` | `(raw: str \| None, *, warn) -> float` (120 default, clamp 30–600) | `Co/reliability.py` | P1 WP1.1 | `main.py` |
| `UsageMeter` | `(*, key, mode, deep_think, monotonic_ms=…)`; `record`, `snapshot`, `freeze` | `Co/services/usage_meter.py` | P1 WP1.4 | P2 (`key=task_id`), P5, P6 |
| `_final_result` | nested in `process_prompt`: `(content, tool_calls=None, *, doc=None) -> bytes`; the only `ResultMessage.create` there | `Co/orchestrator.py` | P1 WP1.4 (`task_id` P2 WP2.1, `doc` P7 WP7.2) | P2, P7 |
| `TaskJournal` | `begin(*, request_id, session_id, client, prompt, mode, deep_think, origin="prompt") -> TaskContext`; `announce(task_id, *, parent_task_id=None, plan_id=None, root_prompt=None, mode=None)`; `next_step(task_id) -> int`; `attach_usage(task_id, usage)`; `async emit(task_id, domain, action, payload, *, require_in_flight) -> bool`; `publish_progress`; `async finish(task_id, *, ending)`; `note_stop_requested(request_id, reason)`; `stop_reason(task_id)`; `note_terminal_error`; `note_plan`; `parent_for_approval_turn(session_id)`; queries `list_summaries`, `receipt_record`, `apply_undo_results`, `undo_lock`, `purge` | `Co/services/task_journal.py` | P2 WP2.1 / 2.2 / 2.4 | P1, P4, P5, P6, P7 |
| `TaskJournal` additions | `record_approval_outcome(outcome, request)` (P1's sink); `task_title(task_id)` (requested by P4); `async find_command(run_id)`, `async list_commands(*, before_ms, limit, session_id)`, `count_receipts(*, ended_before_ms=None)`, `async delete_all()` (flush + deletion epoch) (requested by P6) | same | P2 WP2.2 | P1, P4, P6 |
| `compute_outcome` | `(record, *, now_ms) -> TaskOutcome \| None`; `shell_rerun` rule (requested by P6) | `Co/services/receipt_rules.py` | P2 WP2.1 | P2, P6 |
| `TaskUseCases` | `handle_list`, `handle_receipt`, `handle_files_undo` | `Co/use_cases/manage_tasks.py` | P2 WP2.2 / 2.4 | `main.py` |
| `FoldersUseCases` | `handle_list/add/set_mode/remove`, `start_monitor`, `stop_monitor` | `Co/use_cases/manage_folders.py` | P3 WP3.6 | `composition.register_folders` |
| `PolicyGate` (X-8) | `(*, initial, classifier, audit, to_thread)`; `async enforce(tool, arguments, *, request_id, requester) -> GateOutcome`; `level_for(action_ids)`; `reachable_actions`; `tool_fully_off`; `install(snapshot, *, changed)`; `forget_task(task_id)`; `snapshot()` | `Co/services/policy_gate.py` | P4 WP4.2 | orchestrator, shell plugin (`policy_level`), CU (`permission_levels`), P6 re-run via `_run` |
| `PermissionUseCases`, `RuleUseCases`, `RuleMaintenance` | §6.2.3–6.2.5 of `05-…`; `add_from_card(key) -> str \| None` is the `RuleRecorder` | `Co/use_cases/manage_permissions.py`, `manage_rules.py` | P4 WP4.5 / 4.6 / 4.7 | `IPCApprovalPort`, `main.py` |
| `StepTracker` | `(*, task_id, emit, clock, next_step)`; `begin` (calls `next_step`), `waiting`, `running`, `note_decision`, `finish`, `finish_with`, `close_open`, plan-op methods | `Co/services/steps.py` | P5 WP5.1 / 5.5 | orchestrator |
| `SteeringRegistry` | `open`, `close`, `get`, `submit`, `take`, `request_pause`, `request_resume`, `set_computer_use` | `Co/services/steering.py` | P5 WP5.2 / 5.3 | orchestrator, infra |
| `PlanReviewService` | implements `PlanPreapprovalPort`; `register_live_plan`, `live_plan_id`, `approve`, `accept_plan_ref`, `update`, `revoke`, `task_ended` | `Co/services/plan_review.py` | P5 WP5.4 / 5.6 / 5.7 | `IPCApprovalPort`, infra |
| `HistoryGate` | `(active_tasks)`; `deleting`, `try_begin_delete()`, `end_delete()` | `Co/services/history_gate.py` | P6 WP6.8 | infra, P6 |
| `ShellRerunUseCases`, `PrivacyUseCases` | §6.2.3 / §6.2.6 of `07-…` | `Co/use_cases/shell_rerun.py`, `manage_privacy.py` | P6 WP6.5 / 6.7–6.9 | `main.py` |
| `OwnerAuthHandlers` | `handle_status`, `handle_challenge`, `handle_register` | `Co/use_cases/manage_owner_auth.py` | P8 WP8.2 | `main.py` |

---

## 4. Adapters, shared infrastructure and composition

| Name | Signature | File | Built in | Used by |
|---|---|---|---|---|
| `SealedDocument` (X-1) | `(path, key, aad, max_bytes, *, source="sealed_file", description=…, shared_roots=())`; `.load() -> SealedLoad(state, document, problem)`; `.save(document)` raises `AdapterError`. Composition supplies configured roots for M7's shared-parent check. | `agent_host/memory/sealed_file.py` | P0 WP0.2 | P2, P3, P4, P6, P8 |
| `open_directory`, `is_shared_directory`, `path_spellings` | `(path, *, create=False) -> int` holds a no-follow directory fd; `(directory, homes, roots) -> bool` implements P0-D4; `(path) -> tuple[Path, ...]` is for deny comparisons only. `files/io.py` re-exports `open_directory`. | `agent_host/memory/private_files.py` | P0 WP0.2 (extracted from existing P0 helpers) | files, blocked paths, sealed stores |
| `MemoryStore.purpose_key`, `derive_purpose_key` | `(purpose: KeyPurpose) -> bytes`; shared helper `(master_key: bytes, purpose: KeyPurpose) -> bytes` = `hmac(master, b"<purpose>-key:v1")`; purposes `permissions`, `rules`, `folders`, `receipts`, `privacy`, `owner-auth`, `shell-allow`, `computer-checkpoint`, `notes-library`, `pairing`, `audit-log`, `audit-chain`. `KeyPurpose` remains re-exported from `store.py`. | `agent_host/memory/store.py`, `memory/purpose_keys.py` | P0 WP0.2, pairing WP0.7, audit purposes/extraction WP0.8 | P0 pairing/startup audit (no DB), P2, P3, P4, P6, P8 |
| `PairingCredential`, `PairingCredentialPort` | frozen `(state, token=None)` with secret omitted from repr; `load()`, `save(token)`, `revoke()` | `C/ports/pairing.py` | P0 WP0.7 (in progress) | pairing controller |
| `PairingCredentialStore` | `(path, key, *, shared_roots=())`; strict v1, private sealed 4096-byte document, never imports a legacy plaintext token | `agent_host/memory/pairing_store.py` | P0 WP0.7 (in progress) | composition |
| `AuditLogger` | `(log_path: Path, *, encrypt: bool \| None = None, clock: Clock \| None = None)`; default sealed-v2/HMAC-v2, immutable migration/rotation; `log_event`, `read_events`, `verify_integrity_chain`, `prune_older_than`, `rotate_log` retain public shapes. Known archives are read-only through this API. | `agent_host/audit_logger.py`; [storage contract](../audit-storage.md) | P0 WP0.8 / A-16 | all audit producers; P6 builds status/report separately |
| `SystemClock` / `ManualClock` | `wall_ms()`, `monotonic_ms()`; test clock adds `advance(ms)`, `set_wall(ms)` | `agent_host/memory/clock.py`, `tests/support/clock.py` | P0 WP0.5 | all |
| `build_blocked_set` | `(*, home, extra_homes=(), memory_root=None, audit_log_path=None, allowed_roots=(), install_root=None, env_files=()) -> BlockedSet` | `A/tools/_path_security.py` | P0 WP0.1 (A-2) | composition |
| `install_write_paths` | `(root: Path) -> tuple[Path, ...]`; lexical and real install/virtualenv paths, refuses `/` | same | P0 WP0.1 (A-17/H2) | chat shell and computer-use composition |
| `SHELL_INSTALL_PROTECTION`, `ComputerShellContext.hard_denied_writes` | `"shell.install_protection.v1"`; immutable `tuple[str, ...]`. `for_capabilities(set[str])` refuses shell actions on unsupported clients. | `C/types/computer_shell.py` | P0 WP0.1 (A-17/H2) | auth negotiation, shell, CU |
| `default_blocked_set`, `install_root`, `account_homes`, `blocked_failure(display, entry)`, `SEALED_STORE_NAMES`, `ALWAYS_BLOCKED_HOME_ENTRIES`, `LIFTABLE_HOME_ENTRIES` | see `01-…` §6.3 | same | P0 WP0.1 | P3, P7 |
| Shell `classify`, `assess_for_computer_use` | existing arguments plus `blocked: BlockedSet \| None = None`; standalone default uses the supplied `home` | `A/tools/shell/classifier.py`, `computer_use.py` | P0 WP0.1b (C1) | chat shell, CU |
| `ShellPlugin.configure`, `register_shell` | optional `blocked`; composition passes the same configured set as files/input paths. `default_blocked_set(*, home=None)` is the standalone fallback | `A/tools/shell/plugin.py`, `agent_host/composition.py`, `A/tools/_path_security.py` | P0 WP0.1b (C1) | composition; P4 swaps P3 snapshot |
| `normalize_user_path` | P0: `(raw, *, allowed_roots, must_exist, operate_on_symlink_path=False, check_target_root=True, blocked=None) -> Result[Path]`; **P3 replaces it with** `(raw, *, roots: RootsSnapshot, access: Access, must_exist, operate_on_symlink_path=False, check_target_root=True, protect_ancestors=False)`; refusals keep `context["reason"]` | same | P0 WP0.1 → P3 WP3.1 (old form deleted WP3.3) | files, infra `input_paths`, P2 undo, P7 |
| `canonical_path`, `display_path`, `escape_for_display`, `cloud_drive_root`, `probe_identity` | §6.3.1 of `04-…` | `agent_host/memory/folder_paths.py` | P3 WP3.1 | P3 |
| `SealedFolderStore` | implements `FolderStore` and `RootsProvider`; `.open(*, document, meta, fresh_intent, db_preexisted, seed_roots, seed_from_env, ceiling, blocked: BlockedSet, home, program_dirs, clock, audit, probe)` | `A/storage/folder_store.py` | P3 WP3.2 | composition |
| `ShellSandboxFactory` | `for_snapshot(snapshot, *, read_only_paths_supported) -> ShellSandbox` | `A/tools/shell/sandbox_scope.py` | P3 WP3.4 | shell, CU |
| `IPCApprovalPort` | `(ipc_bridge, pending, responses, *, timeout_s=120.0, clock=None, timeout_exempt=nullcontext, audit=None, outcome_sink=None, record_rule=None, preapprovals=None)`; `_ask` steps: P5 pre-approval branch → deadline → send → wait → decide → outcome → audit → **8a** P4 rule → sink → emit (P2 task branch) → return | `A/ipc_approval.py` | P1 WP1.2 (+ P2 WP2.1/2.2, P4 WP4.6, P5 WP5.7) | orchestrator, files, shell, P4 gate |
| `build_approval_wiring` | `(ipc_bridge, pending, *, timeout_s, clock, audit, timeout_exempt, outcome_sink=None, record_rule=None, preapprovals=None)` | `agent_host/composition.py` | P1 WP1.2 (+ P2, P4, P5 keywords) | `main.py` |
| `SealedReceiptStore` | `(directory, key)`; `<task_id>.bin` AAD `receipt:v1:<task_id>`, `index.bin` AAD `receipt-index:v1` | `A/storage/receipt_store.py` | P2 WP2.2 | P2 journal |
| `UndoEngine`, `FileOpRecorder`, `ModelUndoTokens` | `UndoEngine(changes, *, write_roots, is_blocked)`; `FileOpRecorder.record_direct(*, action ∈ create_folder \| rename \| copy \| edit_copy, source, destination) -> (UndoSpec, op_id)`; `ModelUndoTokens.issue/take/forget` | `A/tools/files/undo.py`, `recording.py` | P2 WP2.2 / 2.4 (`edit_copy` requested by P7) | P3 (rewire), P7 |
| `OperationJournal.position` / `read_from` | `() -> int`; `(offset, max_bytes) -> Iterator[dict]` | `Co/reliability.py` | P2 WP2.1 | P2 recovery, P7 `recover_temps` |
| `build_task_wiring` | `(*, config, memory_manager, ipc_bridge, server, audit_logger, operation_journal, tool_executor, clock, retention=None) -> TaskWiring(journal, use_cases)` | `agent_host/composition.py` | P2 WP2.1 (`retention` for P6) | `main.py`, P4, P6 |
| `build_folder_access`, `register_folders`, `mark_fresh_install` | §6.4 of `04-…` (`build_folder_access(..., blocked=blocked_paths)`) | `agent_host/composition.py` | P3 WP3.2 / 3.6 | `main.py` |
| `SealedPermissionLevelStore`, `PluginActionClassifier`, `SealedRuleStore`, `build_permission_wiring` | §6.3 / §6.4 of `05-…` | `A/storage/…`, `A/policy_actions.py`, `composition.py` | P4 WP4.1 / 4.2 / 4.6 | `main.py` |
| `SealedPrivacyStore` | implements `PrivacySettingsPort` and `ReceiptRetentionPolicy` | `A/storage/privacy_store.py` | P6 WP6.7 | P2 purge, P6 |
| `AuditStatusService`, `AuditLogger.verify_chain_report` | §6.3.8 of `07-…` | `A/audit/status.py`, `agent_host/audit_logger.py` | P6 WP6.9 | P6 |
| `DocSessionRegistry`, `EditCopyService` | §6.3 of `08-…` | `A/tools/files/doc/` | P7 WP7.1 / 7.3 | files plugin |
| `SignedOwnerAuth`, `OwnerKeyStore`, `ChallengeStore` | §6.3 of `09-…` | `A/ipc/owner_auth_*.py` | P8 WP8.2 | composition |
| `IPCServer.advertise_feature` | `(name: str) -> None`; merged into `_auth_feature_list` | `agent_host/ipc/server.py` | P0 WP0.4 | P1, P2, P5, P7 |
| `ClientConnection.authenticated` | `bool`; broadcasts skip unauthenticated clients | `agent_host/ipc/server.py` | P0 WP0.4 | all broadcasts |

---

## 5. IPC methods (all UI-only, D-21)

`OA` = owner auth required (P0 asserted claim in P0–P7; P8 signature when signed).

| Method | Params | Result | OA | Errors (D-24) | Owner | Feature |
|---|---|---|---|---|---|---|
| `tool.confirm` (T0) | `request_id, approved, decision, owner_authenticated?, owner_auth?` | ack | when the card has `requires_owner_auth` (P8: approving only) | existing; P8 adds `owner_auth_*`, `expired`, `busy` | existing; P0 WP0.5, P8 WP8.4 | existing |
| `task.list` | `session_id?, before_ms?, limit?` | `{tasks, next_before_ms, retention, store}` | no | `invalid_params` | P2 WP2.3 | `task.list` |
| `task.receipt` | `task_id, check_undo?` | receipt (§7.2.2 of `03-…`) | no | `invalid_params`, `not_found`, `store_unavailable` | P2 WP2.3 | `task.receipt` |
| `files.undo` | `task_id, op_ids \| "all"` | `{task_id, results, outcome, undone_at_ms, counts}` | **no** (P2-D17, P8-D10) | `invalid_params`, `not_found`, `busy`, `store_unavailable` | P2 WP2.5 | `files.undo` |
| `folders.list` | `{}` | listing | no | – | P3 WP3.6 | `folders.list` |
| `folders.add` | `path, mode, owner_authenticated, expected_version?` | listing | **always** | `invalid_params` (+`resolved_path`), `not_found`, `blocked_path`, `outside_ceiling`, `owner_auth_*`, `version_conflict`, `cap`, `store_unavailable` | P3 WP3.6 | `folders.add` |
| `folders.set_mode` | `path, mode, owner_authenticated?, expected_version?` | listing (+`audit` on A-6) | `readOnly → readWrite` | as `add` minus `cap` | P3 WP3.6 | `folders.set_mode` |
| `folders.remove` | `path, expected_version?` | listing (+`audit` on A-6) | no | `invalid_params`, `not_found`, `version_conflict`, `store_unavailable` | P3 WP3.6 | `folders.remove` |
| `permissions.list` | `{}` | `{version, store_state, tools}` | no | – | P4 WP4.5 | `permissions.list` |
| `permissions.set` | `action_id, level, owner_authenticated?, expected_version?` | `{action, version}` (+`audit`) | loosening | `invalid_params`, `not_found`, `locked`, `above_floor`, `owner_auth_*`, `version_conflict`, `store_unavailable` | P4 WP4.5 | `permissions.set` |
| `permissions.reset` | `tool_id, owner_authenticated?, expected_version?` | `{tool, version}` (+`audit`) | when any action loosens | as `set` minus `locked` / `above_floor` | P4 WP4.5 | `permissions.reset` |
| `rules.list` | `{}` | `{version, store_state, recovered_at_ms, rules}` | no | – | P4 WP4.7 | `rules.list` |
| `rules.update` | `rule_id, remove_if_unused, owner_authenticated?, expected_version?` | `{rule, version}` (+`audit`) | longer window | `invalid_params`, `not_found`, `owner_auth_*`, `version_conflict`, `store_unavailable` | P4 WP4.7 | `rules.update` |
| `rules.remove` | `rule_id, expected_version?` | `{removed, rule_id, restore_token, restore_until_ms, version}` (+`audit`) | no | `invalid_params`, `not_found`, `version_conflict`, `store_unavailable` | P4 WP4.7 | `rules.remove` |
| `rules.restore` | `restore_token, owner_authenticated` | `{rule, version}` | **always** (A-11) | `invalid_params`, `not_found`, `not_owner`, `expired`, `owner_auth_*`, `superseded`, `cap`, `store_unavailable` | P4 WP4.7 | `rules.restore` |
| `shell.allow_list` / `shell.allow_remove` | legacy | legacy | no | legacy | existing; P4 WP4.6 moves to rules v2 | existing |
| `prompt.steer` | `request_id, session_id, steer_id, text` | `{status, steer_id, position}` | no | `invalid_params`, `not_in_flight`, `not_owner`, `busy` (+`use`), `cap`, `store_unavailable` | P5 WP5.2 | `prompt.steer` |
| `prompt.pause` / `prompt.resume` | `request_id, session_id` | `{status}` | no | `invalid_params`, `not_in_flight`, `not_owner`, `busy`, `store_unavailable` | P5 WP5.3 (A-8) | `prompt.pause`, `prompt.resume` |
| `files.plan_update` | `session_id, plan_id, digest, exclude_op_ids` (full set, A-9) | `PlanSnapshot.to_wire()` | no | `invalid_params`, `not_found`, `expired`, `superseded` (+`current_plan_id`, `plan`), `version_conflict` (+`plan`), `not_owner`, `blocked_path` (+`op_ids`), `store_unavailable` | P5 WP5.6 | `files.plan_update` |
| `plan.approve` | `session_id, plan_id, digest, owner_authenticated?` | `{plan_id, digest, expires_at_ms, owner_authenticated, already}` | when the plan is high risk | `invalid_params`, `not_found`, `expired`, `superseded`, `version_conflict`, `not_owner`, `busy`, `owner_auth_*`, `store_unavailable` | P5 WP5.7 | `plan.approve` |
| `shell.rerun` | `run_id, session_id` (A-10; nothing else read) | `{task_id, rerun_of, run_id, decision, exit_code, duration_ms, timed_out, stopped, summary}` | no (its card is T0) | `invalid_params`, `not_found`, `capability_missing`, `busy`, `store_unavailable` | P6 WP6.5 | `shell.rerun` |
| `shell.history` | `before_ms?, limit, session_id?, scope?` (A-10) | `{commands, next_before_ms, session_cwd, retention, unreadable}` | no | `invalid_params`, `store_unavailable` | P6 WP6.5 | `shell.history` |
| `notes.list_all` | `limit?, cursor?` | `{notes, next_cursor}` | no | `invalid_params` | P6 WP6.2 | `notes.list_all` |
| `notes.reorder` | `note_ids, session_id?` | `{notes}` | no | `invalid_params`, `not_found`, `cap`, `store_unavailable` | P6 WP6.2 | `notes.reorder` |
| `notes.update` / `notes.create` additions; `session.delete(_many)` `keep_notes` | `tags?, group?`; `keep_notes: bool` (A-10) | unchanged + `notes_kept` | no | as today + `invalid_params` | P6 WP6.2 | detected by key / `notes.list_all` |
| `privacy.get` | `{}` | settings | no | – | P6 WP6.7 | `privacy.get` |
| `privacy.set` | `receipt_retention?, default_memory_mode?, expected_version?, dry_run?` | `{settings, purged, purge_incomplete}` or `{would_purge, settings}` | no | `invalid_params`, `version_conflict`, `store_unavailable` | P6 WP6.7 | `privacy.set` |
| `history.delete_all` | `confirm: "delete_all_history"` | counts | **no** (P6-D17) | `invalid_params`, `busy`, `store_unavailable` | P6 WP6.8 | `history.delete_all` |
| `audit.status` | `{}` | `AuditStatus` | no | – | P6 WP6.9 | `audit.status` |
| `owner_auth.status` | `{}` | `{mode, state, key_fp, key_kind, registered_at_ms, via, generation, last_reset_at_ms, challenge_ttl_ms, methods}` | no | – | P8 WP8.2 | `owner_auth.status` |
| `owner_auth.challenge` | `method` (∈ `OWNER_AUTH_METHODS`) | `{nonce, method, issued_at_ms, expires_at_ms, ttl_ms, key_fp}` | no | `invalid_params`, `owner_auth_required`, `busy`, `store_unavailable` | P8 WP8.2 | `owner_auth.challenge` |
| `owner_auth.register` | `public_key, key_kind, origin, owner_auth, previous_owner_auth?` | status + `unchanged` | proof of possession | `invalid_params`, `owner_auth_required`, `owner_auth_invalid`, `expired`, `store_unavailable` | P8 WP8.2 | `owner_auth.register` |

**Prompt params** (not methods; never in any schema, P5/P7 X-9 tests): `prompt.plan_ref {plan_id, digest, intent: approve | revise}` (P5 WP5.7, feature `prompt.plan_ref`); `prompt.doc_context {path}` (P7 WP7.2, feature `prompt.doc_context`).

**Owner-auth coverage** (`OWNER_AUTH_METHODS`, P8 §6.2.5): `tool.confirm` (T0 cards with `requires_owner_auth`, and CU guard categories in `OWNER_AUTH_CATEGORIES`: shell, credential, purchase, delete, permission, settings, unknown), `folders.add`, `folders.set_mode` (widening), `permissions.set` (loosening), `permissions.reset` (loosening), `rules.update` (longer), `rules.restore`, `plan.approve` (high risk), `owner_auth.register`. **Not covered:** `files.undo`, `history.delete_all`, `privacy.set`, every tightening, `shell.rerun` (its card is a T0 card), `request_permission`, the CU task approval.

**Swift params builders** (the single place each signed request is built; P8 WP8.6 signs exactly these): `IPCClient.foldersAddParams(path:mode:expectedVersion:)`, `foldersSetModeParams(path:mode:expectedVersion:)` (P3 WP3.8); `permissionsSetParams(actionId:level:expectedVersion:)`, `permissionsResetParams(toolId:expectedVersion:)` (P4 WP4.5); `rulesUpdateParams(ruleId:removeIfUnused:expectedVersion:)`, `rulesRestoreParams(restoreToken:)` (P4 WP4.7); `planApproveParams(sessionId:planId:digest:)` (P5 WP5.7); `confirmApprovalParams(approvalId:decision:ownerAuthenticated:)`, `toolConfirmParams(requestId:approved:scope:)` (P8 WP8.6). All `nonisolated static … -> [String: AnyCodable]`.

---

## 6. Events

**Request-scoped** (envelope id = the prompt's request id, no `seq`, payload has `task_id` and
`task_seq` from `TaskJournal.emit`; before P2 only `approval.resolved` exists and its `task_seq`
comes from the bridge):

| Event | Payload (besides `task_id`, `task_seq`) | Emitter | Owner |
|---|---|---|---|
| `approval.resolved` | `approval_id, decision, via, at_ms, rule_id?` | `IPCApprovalPort` only (AST test) | P1 WP1.2; `rule_id` P4 WP4.6; `plan_review` P5 WP5.7 |
| `task.started` | `parent_task_id, plan_id, request_id, session_id, origin, mode, deep_think, started_at_ms` | `TaskJournal.announce` | P2 WP2.1 |
| `task.updated` | `counts, amended` | `TaskJournal.publish_progress` / amendments | P2 WP2.1 |
| `task.finished` | `outcome, ending, counts, ended_at_ms, stopped_at_step, problem_codes, saved, usage?` | `TaskJournal.finish` | P2 WP2.1 |
| `step.started` / `step.updated` / `step.finished` | `StepRecord.to_wire()` (`total` only on `plan_op` steps) | `StepTracker` | P5 WP5.1 / 5.5 |
| `step.correction` | `steer_id, status, after_index, skipped_call?, reason?` | infra steer handler, orchestrator | P5 WP5.2 |
| `step.paused` / `step.resumed` | `after_index, max_until_ms` / – | orchestrator `_pause_point` | P5 WP5.3 |
| `plan.ready` | `PlanSnapshot.to_wire()` + `mode` | orchestrator | P5 WP5.4 |
| `doc.read` | `request_id, path, unit, page?, lines?, pages_read_count` | orchestrator | P7 WP7.2 |
| `doc.edit_proposed` / `doc.edit_resolved` | `request_id, edit_id, …` (§7.4 of `08-…`) | files plugin (`send_doc_event`) | P7 WP7.3 |

**Broadcast** (global `seq`, authenticated clients only, sent after the reply):

| Event | Payload | Owner |
|---|---|---|
| `folders.changed` | `version, store_state, cause` | P3 WP3.6 |
| `permissions.changed` | `version, action_ids` | P4 WP4.5 |
| `rules.changed` | `version, change, rule_ids` | P4 WP4.6 / 4.7 |
| `notes.created` / `updated` / `deleted` (existing), `notes.reordered`, `notes.kept` | existing; `{session_id, note_ids}`; `{session_id: null, from_session_id, count}` | P6 WP6.2 |
| `privacy.updated`, `privacy.history_deleted` | `{settings}`; counts | P6 WP6.7 / 6.8 |
| `owner_auth.changed` | `mode, state, key_fp, generation` | P8 WP8.2 |

---

## 7. Card argument keys (T0 `tool_call.arguments`)

Host-only, stripped from model arguments (`HOST_CARD_KEYS`, P1): `approval_id`, `expires_at_ms`,
`timeout_ms` (P1 WP1.2), `task_id` (reserved, unused in v1), `action_id` (P4 WP4.2),
`digest`, `preapproved`, `via` (P5 WP5.4 / 5.7), `ref` (P7 WP7.3). Unchanged card fields: `title`,
`detail`, `reasons`, `risk`, `offers_always`, `requires_owner_auth` (P5-D9 / A-9: `true` on every
high-risk `files apply` card). `plan_id` is a real `files apply` argument, not a host key.

---

## 8. Error reasons and extra `data`

The 17 reasons of D-24 (P0 `ErrorReason`). Extra `data` keys, all informational:

| Reason | Extra key | Type | Phase |
|---|---|---|---|
| `blocked_path` | `blocked` (label), `index` (`input_paths` position) | str, int | P0 |
| `blocked_path` | `op_ids` | [str] | P5 `files.plan_update` |
| `invalid_params` | `resolved_path` | str | P3 `folders.add` |
| `busy` | `use: "computer.steer"` | str | P5 `prompt.steer` |
| `superseded` | `current_plan_id`, `plan` | str, object | P5 |
| `version_conflict` | `plan` | object | P5 |
| `owner_auth_*`, `expired`, `busy`, `store_unavailable` (owner-auth paths) | `owner_auth_state`, `mode` | str | P8 |

Success-result marker (not an error): `"audit": "store_unavailable"` on a narrowing whose audit or
store write failed (A-6; P3, P4).

---

## 9. Feature keys (`auth.hello` `features`)

None goes into Swift's `requiredBackendFeatures`. Handler names are advertised automatically;
flags use `advertise_feature` (P0-D18).

| Key | Kind | Phase / WP | Swift gate |
|---|---|---|---|
| `system.approval_events` | flag | P1 WP1.3 | none (data-gated, P1-D11) |
| `result.usage` | flag | P1 WP1.5 | none (data-gated) |
| `system.task_events` | flag | P2 WP2.1 | `TaskEventRouter` |
| `task.list`, `task.receipt` | handlers | P2 WP2.3 | Task History, receipts, onboarding, privacy row |
| `files.undo` | handler | P2 WP2.5 | live undo |
| `folders.list`, `folders.add`, `folders.set_mode`, `folders.remove` | handlers | P3 WP3.6 | `folders.list` gates every folder surface |
| `permissions.list`, `permissions.set`, `permissions.reset` | handlers | P4 WP4.5 | Tool Permissions |
| `rules.list`, `rules.update`, `rules.remove`, `rules.restore` | handlers | P4 WP4.7 | Without Asking, Undo, Edit in Settings |
| `system.step_events` | flag | P5 WP5.1 | host steps, terminal label, totals |
| `prompt.steer` | handler | P5 WP5.2 | corrections |
| `prompt.pause`, `prompt.resume` | handlers | P5 WP5.3 | palette pause |
| `system.plan_events` | flag | P5 WP5.4 | structured Plan Review |
| `files.plan_update` | handler | P5 WP5.6 | include / exclude |
| `plan.approve` | handler | P5 WP5.7 | one-click Approve (with `prompt.plan_ref`) |
| `prompt.plan_ref` | flag | P5 WP5.7 | Approve / Revise |
| `notes.list_all`, `notes.reorder` | handlers | P6 WP6.2 | library, drag, `keep_notes` |
| `shell.rerun`, `shell.history` | handlers | P6 WP6.5 | Re-run, Earlier |
| `privacy.get`, `privacy.set` | handlers | P6 WP6.7 | retention, memory default |
| `history.delete_all` | handler | P6 WP6.8 | Delete All History |
| `audit.status` | handler | P6 WP6.9 | audit row |
| `prompt.doc_context` | flag | P7 WP7.2 | document chat |
| `owner_auth.status`, `owner_auth.challenge`, `owner_auth.register` | handlers | P8 WP8.2 | signing (all three required) |

App capability (`device.register`, not `features`): `shell.read_only_paths` (P3 WP3.7).

---

## 10. Sealed files and keys

All under dedicated subfolders of `config.memory_root.parent` (0600 files, 0700 directories),
always blocked (D-07), and named in P0's `SEALED_STORE_NAMES`. Review M7 supersedes the older
phase specs' flat filenames: use the paths below when wiring each store. Existing flat names
and their quarantined copies remain denied; they are not silently imported. The existing
`shell/allow.bin` path and its encrypted format do not change.

Every `SealedDocument` construction in composition supplies `shared_roots=config.allowed_roots`
(or their authoritative snapshot once P3 is wired). A parent at or above a configured root,
either home spelling, or a shared system directory is refused before creating/chmodding it.
All user-controlled parent components are opened without following symlinks. Only macOS's
fixed `/tmp`, `/var`, `/etc` aliases are normalized for file operations. A save exception after
the atomic replacement (for example a directory-fsync error) can leave the complete new
document in place; stores must not infer rollback from the exception alone.

| File | Purpose key | AAD | Schema | Owner | Damaged / failed-narrowing behaviour |
|---|---|---|---|---|---|
| `shell/allow.bin` (v1) | `shell-allow` | `shell-allow:v1` | `{version: 1, commands}` | existing; P0 WP0.2 moves it onto `SealedDocument` | empty; migrated and deleted by P4 WP4.6 |
| `rules/rules.bin` | `rules` | `rules:v2` | `{schema_version: 2, version, records, v1_imported}` | P4 WP4.6 | moved aside, store empty (tightest) |
| `permissions/permissions.bin` | `permissions` | `permissions:v1` | `{schema_version: 1, version, levels}` | P4 WP4.1 | safe mode; `mark_damaged` after a failed tightening |
| `folders/folders.bin` (+ `folders/folders.fresh` intent and adjacent seed marker, M8) | `folders` | `folders:v1` | `{schema_version: 1, version, folders}` | P3 WP3.2 | `damaged`: no roots; failed narrowing moves it aside |
| `receipts/index.bin`, `receipts/<task_id>.bin` | `receipts` | `receipt-index:v1`, `receipt:v1:<task_id>` | §6.3.1 of `03-…` | P2 WP2.2 | unreadable / rebuilt; never blocks a task |
| `privacy/privacy.bin` | `privacy` | `privacy:v1` | `{schema_version: 1, version, receipt_retention, default_memory_mode, updated_at_ms}` | P6 WP6.7 | defaults shown, purge suspended; quarantined on next set |
| `owner_auth/owner_auth.bin`, `owner_auth/owner_auth.reset` | `owner-auth` | `owner-auth:v1`, `owner-auth-reset:v1` | §6.3.1 of `09-…` | P8 WP8.2 / 8.3 | fail closed; reset tool only |
| `memory.db` notes key (not a file) | `notes-library` | per row (`note_id`) | `enc_scope = 'library'` | P6 WP6.1 | – |

---

## 11. Swift interfaces

| Name | Shape | Owner | Used by |
|---|---|---|---|
| `IPCClient.backendFeatures` | `@Published private(set) var backendFeatures: Set<String>`; set after `auth.hello`, cleared on disconnect | P0 WP0.6 | every gated surface |
| `IPCClient.supports(_:)` | `(String) -> Bool` | P0 WP0.6 | P6, P7 |
| `AppState.backendFeatures`, `AppState.supportsBackendFeature(_:)` | forwarding | P0 WP0.6 | P2, P3, P4 |
| `IPCRequestError.refused` | `case refused(reason: String, message: String, data: [String: AnyCodable] = [:])`; `var reason: String?`; `var refusalData` | P0 WP0.6 | P2–P8 error mapping |
| `RunEvent` additions | `.approvalResolved` (P1), `.finished(TaskReceipt)` via `TaskEventRouter` (P2), `.ruleSaved` (P4), `.stepCorrection`, `.runPaused`, `.runResumed`, `.planReady(IPCPlanSnapshot)` (P5) | as listed | timeline, cards |
| `WireID.uuid(_:prefix:)` / `WireID.hex(_:prefix:)` | wire id ↔ UUID for `task-`, `op-`, `problem-`, `shell-`, `approval-` | P2 WP2.3 | P6 From link |
| `TaskEventRouter`, `ReceiptCenter.openReceipt(taskID:)`, `AppNavigation.openTerminal(selectingRun:)` | §10.5 of `03-…` | P2 WP2.3 | P5 Plan Review, P6 |
| `Usage` / `UsagePayload` | optional fields (P1-D14) | P1 WP1.5 | P2 receipts |
| `FolderAccessIPC`, `PermissionIPC`, `TaskListing`, `OwnerAuthIPC` | per-phase IPC protocols | P3, P4, P2, P8 | surfaces |

---

## 12. Two id families named `op_id`

They never mix, and the wire keeps them apart by place:
- **Receipt op id** `op-<32 hex>`: an applied change in a receipt (`task.receipt.operations[]`,
  `files.undo`), P2.
- **Plan op id** `op-<n>` (`op-<source_index>`): an op of the model's proposal (`plan.ready.ops[]`,
  `files.plan_update.exclude_op_ids`, `step.*.plan_op_id`), P5.

`files.undo` accepts only the first form and `files.plan_update` only the second (each validates
its pattern).
