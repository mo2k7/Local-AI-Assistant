# 05 · Phase 4: Per-action permission levels and rules v2

Status: draft for implementation. Implements **R2** (D-08) and **R3** (D-15) on top of P0–P3.
Audience: an implementation agent with repo access and no other context. Read `CLAUDE.md` and
`00-architecture.md` first; they win over this file.

Line numbers below are against `redesign/main` at `d74e315` (2026-10-23). P0–P3 merge before this
phase and will shift some of them: match by the quoted code, not by the number.

---

## 1. Outcome

After this phase the owner can:

- **Set Allow / Ask First / Never for each of the 18 actions** in Settings › Tool Permissions, and
  the backend enforces it **at execution time** for every model tool call, every shell command
  and every computer-use act:
  - `never` refuses with no card and no side effect;
  - `askFirst` asks once per task where the tool has no card of its own;
  - `allow` changes nothing, and host-mandatory cards stay.
- **Loosen only with Touch ID** (owner auth through the X-4 port). Tightening is instant.
- **Reset a tool** to its defaults.
- **See every Always Allow rule with its full metadata** in Settings › Allowed Without Asking:
  where it came from, how often it was used, when it was last used, and its "remove if unused"
  expiry. The owner can change the expiry, remove a rule, and **Undo the removal** within 30 s.
- From an approval card answered "Always Allow", use **Edit in Settings**: it lands on the exact
  rule (its `rule_id` comes from `approval.resolved`).
- Choose **Ask First for "Click and type in that app"**. Computer use then shows a new guard card,
  `owner_policy`, before any act that has no guard category of its own.

`STUB` markers removed (9; listed exactly in §10.1):

- **R2:** `PermissionBackend.swift:63` and `:68`, `ToolPermissionsModel.swift:109`,
  `ToolPermissionsPane.swift:24`.
- **R3:** `PermissionBackend.swift:83` and `:93`, `SettingsWindowView.swift:28`,
  `WithoutAskingPane.swift:34` and `:208`.

## 2. Scope

**In scope**
- The 18-action catalogue as contracts data (`contracts/types/permissions.py`).
- The sealed levels store (`permissions.bin`) with safe mode.
- `PolicyGate` (X-8) in core, wired into:
  - the orchestrator's tool dispatch;
  - the shell plugin;
  - the computer-use task start;
  - every computer-use act.
- `request_permission` changes so that it can never loosen and never double-asks.
- `permissions.list` / `permissions.set` / `permissions.reset` and the `permissions.changed`
  broadcast.
- The `owner_policy` computer-use guard category: backend, protocol doc, fixture, overlay
  rendering (T07).
- Rules v2 (`rules.bin`): records, migration from `shell/allow.bin` v1, damaged-file recovery,
  use counting, backend expiry (at startup and every 6 h).
- `rules.list` / `rules.update` / `rules.remove` / `rules.restore` with the 30 s restore token, and
  the `rules.changed` broadcast.
- The legacy `shell.allow_list` / `shell.allow_remove`, kept working on the v2 store.
- `rule_id` on `approval.resolved`. "Always" rules are created by `IPCApprovalPort`.
- The Swift work that removes every R2 and R3 stub.

**Out of scope**
- Folder access, read/write roots and the `folders.*` methods: **P3** (`04-phase3-folders.md`).
  This phase only consumes P3's per-operation roots through the shell classifier.
- Approval deadlines and the base `approval.resolved` event: **P1** (`02-phase1-deadlines-usage.md`).
  P4 adds one field to that event.
- `task_id` / `TaskContext` and receipts: **P2** (`03-phase2-tasks-receipts-undo.md`).
- `shell.rerun` and its forced fresh card: **P6** (`07-phase6-rerun-notes-privacy.md`). It goes
  through the shell plugin, so it inherits this phase's gate unchanged.
- Signed owner auth: **P8** (`09-phase8-signed-owner-auth.md`). This phase calls only the X-4 port.
- Rules for tools other than `shell`. Files apply never offers "always" and computer use has only
  task scope. The v2 schema is ready for more tools, but nothing creates them.
- Plan pre-approval (D-12, **P5**). It satisfies the apply card *after* the gate has passed.

## 3. Preconditions

Merged first:

| From | What P4 uses | Name used here |
|---|---|---|
| P0 X-1 | `agent_host/memory/sealed_file.py` `SealedDocument(path, key, aad, max_bytes)` with `.load() -> SealedLoad(state, document)` and `.save(document)` (raises `AdapterError`), and the memory store's purpose keys `hmac(master, b"<purpose>-key:v1")` | `SealedDocument`, `memory_manager.store.purpose_key("permissions" \| "rules")` |
| P0 X-2 | `IPCBridge.broadcast_lifecycle(domain, action, payload) -> int` (async) | `broadcast_lifecycle` |
| P0 X-3 | D-24 error helper in `contracts/types/ipc_errors.py` | `reason_error(request_id, reason, message, *, extra=None)`; use cases raise `RequestRefused` / `SettingsStoreError` and handlers convert with it |
| P0 X-4 | `OwnerAuthVerifier.verify(method, params, OwnerAuthClaim) -> OwnerAuthResult` (`.verified`; the refusal reason is `owner_auth_error_reason(result)`), `OwnerAuthClaim.from_params(str(client.address), params)`, and the composition-root instance | `owner_auth` |
| P0 X-5 | `Clock` port: `wall_ms() -> int`, `monotonic_ms() -> int` | `clock` |
| P0 X-9 / X-10 | `tests/regression/test_ui_only_methods_unreachable.py`, `docs/redesign-protocol.md` and `tests/unit/test_redesign_protocol_doc.py` | – |
| P0 (Swift, D-11) | `IPCClient.backendFeatures: Set<String>` (the `auth.hello` features), `AppState.backendFeatures`, and the reason-carrying error for D-24 (WP0.6) | `backendFeatures`, `IPCRequestError.refused(reason:message:data:)` / `.reason` |
| P1 | `approval.resolved` (request-scoped, one per card; emitted at step 10 of `IPCApprovalPort._ask`), `ApprovalOutcome.rule_id` (reserved for P4), `expires_at_ms` / `timeout_ms` on T0 cards, `HOST_CARD_KEYS` (includes `action_id`) and `_without_host_keys`, and the Swift mapping of `approval.resolved` to `RunEvent.approvalResolved` | – |
| P2 X-6 | `contracts/types/task_context.py` `current_task() -> TaskContext \| None` (`.task_id`), and the infra `finally` that ends a task | `current_task()` |
| P2 | `TaskJournal.task_title(task_id) -> str \| None` (requested by P4, P2 WP2.2) | `task_titles` |
| P3 | Per-operation roots in the shell classifier (`shell.out` follows the live folder list) and `SettingsCapabilities.canAddFolders` from features | – |

These are the canonical names (P0 for X-1…X-10, P2 for tasks and receipts, P1 for approval events; A-13).

**Features the app needs before it enables each surface** (D-11; all are handler names, so
`auth.hello` advertises them automatically):

| Surface | Required feature |
|---|---|
| Tool Permissions controls | `permissions.list` |
| Reset, loosen and tighten | `permissions.set`, `permissions.reset` |
| Rule metadata | `rules.list` |
| Expiry editor | `rules.update` |
| Undo on removal | `rules.restore` |

Nothing goes into Swift's `requiredBackendFeatures`.

## 4. Decisions applied

| 00 decision | How this phase applies it |
|---|---|
| D-01 | Every loosening (`permissions.set`, `permissions.reset`, a longer `rules.update`, `rules.restore`) calls `owner_auth.verify("<method>", params, OwnerAuthClaim.from_params(str(client.address), params))`, the method as a string literal (P8 §6.2.5). No handler reads `owner_authenticated` itself (P0's `TestOwnerAuthBoundary`). |
| D-03 | Ask First answers are scoped to the `task_id` from P2's `TaskContext`. |
| D-08 | Catalogue in contracts, the gate in core, safe mode, today's shell behaviour, and the `owner_policy` category. `request_permission` never loosens. |
| D-09 | `permissions.bin` and `rules.bin` use `SealedDocument` with the `permissions` and `rules` purpose keys and an explicit `schema_version`. |
| D-10 | `permissions.changed` and `rules.changed` are broadcasts with the global `seq`. `rule_id` rides on the request-scoped `approval.resolved`. |
| D-11 | Every Swift surface is feature-gated and keeps its honest unavailable state against old backends. |
| D-15 | Records v2, migration with `origin: "migrated"`, the four `rules.*` methods, and the restore token: single use, 128-bit, 30 s, in memory, exact record. No add from the app. Expiry at startup and every 6 h. Use counts are updated on auto-approval. |
| D-21 | `permissions.*` and `rules.*` are IPC handlers only. X-9 is extended. |
| D-22 | One audit record before every acknowledged loosening; it is refused if the audit write fails. A tightening (a stricter level, a rule removal, a shorter expiry, an expiry sweep) applies in memory even when its audit or save fails, and its reply carries `"audit": "store_unavailable"` (A-6, P4-D21). No command text in any record. |
| D-23 | `docs/redesign-protocol.md`, `docs/computer-use-live-protocol.md` and `docs/shell-protocol.md` are updated in the WP that changes the wire. |
| D-24 | Only the fixed reasons are used: `invalid_params`, `not_found`, `owner_auth_required`, `owner_auth_invalid`, `above_floor`, `locked`, `version_conflict`, `store_unavailable`, `not_owner`, `expired`, `superseded`, `cap`. |

**Spec-level decisions (P4-Dk)**

- **P4-D1 · Base actions.**
  - Every shell `run` matches `shell.in`.
  - Every computer-use input act matches `computer.type`.
  - Every `files apply` matches `files.change`.
  - Risk adds actions (`shell.net`, `files.trash`, `computer.buy`, …) and never removes one.

  *Why:* otherwise adding `curl` to a command would escape a `never` on `shell.in`, so taking more
  risk would mean being asked less.
- **P4-D2 · Ask First answers are per task.**
  - A gate card's **once** covers `(task_id, action_id)` for the rest of the task.
  - **deny** and **timeout** are sticky for the task (like computer-use denials).
  - Any level change for an action drops that action's grants and denials in every task.
  - With no `task_id`, "once" covers only that call.

  *Why:* this is D-08's "task-scoped" card, and a stale answer can never outlive a tightening.
- **P4-D3 · `request_permission` defers or refuses, never loosens.**
  - If every reachable action of the requested tool is `never`: `granted: false`, no card.
  - For `files`, `manage_notes` and `browse_web`: `granted: true` with a "decided when you call it"
    note. No card and no session grant (the gate cards at execution).
  - For `shell`, `computer_use` and `read_screen`: unchanged.
  - Its grants are never read by the gate.

  *Why:* the old soft card was model-authored text and gated nothing. Keeping it would double-ask.
- **P4-D4 · Fail closed on classification.** A tool with no registered classifier, a classifier
  exception, or an unknown action value refuses the call. The only exemptions are registered ones,
  each with a reason (§6.3.2).
- **P4-D5 · Device-proxied calls are outside the gate.** A call the orchestrator proxies to an
  iOS client (device registry, `supported_tools`) is executed and asked by that device's own
  PermissionBroker. Mac execution is always gated.
- **P4-D6 · Computer-use mapping.**
  - `run_shell` also matches the shell actions its rights imply (base `shell.in`, plus `shell.net`
    and `shell.out`).
  - `navigate` does not match `web.*`: it is a click-and-type act in an app the owner approved.
  - An owner-requested undo (the overlay's Undo) is not gated: it is the owner's own instruction,
    and it is still guarded as today.
- **P4-D7 · `owner_policy` cards.**
  - `owner_auth: false`.
  - "Allow for this task" covers every unguarded act in that app (the bundle id, or the web host)
    for the rest of the task.
  - A denial is keyed on the element or point, exactly like other guard categories, never on the
    whole app.
- **P4-D8 · Re-check after a gate-owned card.** After a gate card resolves, the gate reads the
  level again. A tightening to `never` while the card was open wins. A tool-owned card (shell,
  apply, the computer-use task card) is past the gate and its call finishes.
- **P4-D9 · Rule identity and labels.**
  - `rule_id = "rule-" + str(uuid4())` (lowercase canonical UUID), so Swift maps it to the existing
    `AlwaysAllowRule.id: UUID` with no model change.
  - `verb` and `scope` are stored as machine values (`run`, `any_folder`). The wire adds
    `verb_label` and `scope_label`.
- **P4-D10 · `rules.restore` needs owner auth.** It re-grants, and D-01 puts every new
  loosening behind X-4. The token is also bound to the connection that removed the rule.
- **P4-D11 · Expiry direction.** `days30 < days90 < never` in looseness. A longer window needs
  owner auth. A shorter one is instant, and the sweep runs at once.
- **P4-D12 · Downgrade: document the breakage; don't dual-write `allow.bin`.**
  - After a verified migration the v1 file is deleted, so an older backend sees no allow list and
    asks again (fail closed).
  - A v1 file that reappears (written by an older backend) is merged on the next start. Commands
    already imported once are never re-imported.

  *Why:* one source of truth. A mirror could resurrect rules the owner removed.
- **P4-D13 · Damaged stores.**
  - A damaged `rules.bin` is renamed aside at startup and the store restarts empty. Empty is the
    tightest state.
  - A damaged `permissions.bin` runs in safe mode until the next successful save. Resetting to
    defaults could loosen.
- **P4-D14 · Use counts.** Counts are kept in memory and flushed at most every 30 s and at
  shutdown. A flush doesn't change `version`. Lost counts only make a rule look older, so it can
  only expire earlier.
- **P4-D15 · `IPCApprovalPort` creates "always" rules** (through a contracts-typed `RuleRecorder`
  from `RuleUseCases`). It needs the `rule_id` before it emits `approval.resolved`.
- **P4-D16 · `origin_title` is resolved at list time** from P2's receipts and never stored in
  `rules.bin`. Deleting history (P6) therefore removes it.
- **P4-D17 · The rule store re-stats its file on every match** and reloads if it changed. This
  keeps today's "deletion or tampering takes effect immediately".
- **P4-D18 · Levels store hygiene.**
  - Unknown action ids are dropped.
  - Entries for locked or unavailable actions are ignored.
  - A stored level looser than today's `max_level` is clamped and audited.
  - `schema_version != 1` means damaged (safe mode).
- **P4-D19 · Fixed actions.**
  - `web.dl`: default = max = `never`, `available: false`.
  - `files.perm`: `locked: true` at `never` (no hard-delete path exists).
  - Both refuse `permissions.set` with `locked`.
- **P4-D20 · No capability gating for `owner_policy`.** Old apps render an unknown category fail
  closed (Touch ID, raw title), which is safe. Only a new app can set `computer.type` to Ask First
  in the first place.
- **P4-D21 · Narrowing always applies (A-6).**
  - A tightening `permissions.set`, a `permissions.reset` that only tightens, `rules.remove`
    (and legacy `shell.allow_remove`), a shorter `rules.update` expiry and the expiry sweep take
    effect in memory (`gate.install`, the rule store's in-memory records) even when the audit
    record or the store write fails. A failed audit still saves.
  - A failed save marks the file damaged for the next start: the store moves it aside
    (`permissions.bin.damaged-<ms>` / `rules.bin.damaged-<ms>`). `permissions.bin` missing with a
    newer `.damaged-*` sibling loads as `damaged` (safe mode, never the looser defaults);
    `rules.bin` missing loads as empty (the tightest). This process keeps the narrowed state.
  - The reply is the normal result plus `"audit": "store_unavailable"`.
  - Loosening keeps the strict rule: audit first, any failure refuses with `store_unavailable`.
  - *Why:* access must never stay wider than the owner chose because a log or a disk failed.
- **P4-D22 · Blocked-path arguments are sensitive reads (A-4, WP4.3).** The shell classifier
  marks any command argument that resolves (P3's `canonical_path`, then
  `RootsSnapshot.blocked_match` on the per-run snapshot) into the always-blocked set as
  `SENSITIVE_READ_REASON`. Such a command is carded and `never_always`, so no rule auto-approves
  it and no card offers "Always". The sandbox read rules are unchanged (a read-deny would break
  ordinary tools that read `~/Library/Caches`).
- **P4-D23 · The shell gate is inside the plugin's run path.** The `PolicyGate` level check for
  `shell` sits in `ShellPlugin._run` (§6.3.3 item 5), the one path every command takes: a model
  call through the orchestrator and P6's `shell.rerun` (which calls `_run` directly, without the
  orchestrator). The orchestrator's `enforce` for `shell` is an earlier refusal for `never`
  only, never the only check.

## 5. Current code (verified)

| Path:line | Today |
|---|---|
| `agent_host/core/orchestrator.py:69` | `ALWAYS_CONFIRM_TOOL_NAMES = {"computer_use"}`: the computer-use task card is host-mandatory. |
| `agent_host/core/orchestrator.py:164-165` | `approval_port` / `permission_classifier` are optional constructor args. The gate follows the same pattern. |
| `agent_host/core/orchestrator.py:244-251` | `approval_requester(client, request_id)` binds `IPCApprovalPort.requester`. |
| `agent_host/core/orchestrator.py:253-287` | `_shell_tool_context` builds `ShellToolContext`; P4 adds `policy_level`. |
| `agent_host/core/orchestrator.py:295-436` | `_handle_permission_request`. Deferred tools are acknowledged; T0 tools (except files) need nothing; otherwise one soft card per session per `grant_key`. Grants live in `_session_permission_grants` and **nothing reads them at execution**. |
| `agent_host/core/orchestrator.py:1480-1489` | Schema validation (`validate_tool_call`) and `ComputerTaskRequest.from_mapping`. |
| `agent_host/core/orchestrator.py:1541-1562` | `request_permission` branch, which ends in `continue`. **The gate goes right after it (before line 1564).** |
| `agent_host/core/orchestrator.py:1564-1592` | Plan Mode discovery budget check (files find/read/info). |
| `agent_host/core/orchestrator.py:1594-1860` | The computer-use task card (`computer.approval_request`) and the destructive-tool confirmation. |
| `agent_host/core/orchestrator.py:1968-2043` | The `shell` dispatch into `ShellPlugin.execute(ctx=_shell_tool_context(...))`. |
| `agent_host/core/orchestrator.py:2045-2167` | The `computer_use` launch through `self._computer_use_launcher`. |
| `agent_host/core/orchestrator.py:2169-2271` | The `manage_notes` dispatch. |
| `agent_host/core/orchestrator.py:2290-2300` | Device-aware routing (`_is_mobile_client`, `_device_supported`) for iOS proxying. |
| `agent_host/core/orchestrator.py:2339-2366` | `files` through `FilesPlugin.execute_scoped` with `FileToolContext(request_approval=…)`. |
| `agent_host/core/orchestrator.py:2671-2672` | `process_prompt`'s `finally` (`reset_request_context`); P2 ends the task here. |
| `agent_host/adapters/ipc_approval.py:48-80` | `IPCApprovalPort._ask`: sends the T0 card, waits, `_decide`. P1 adds the deadline and `approval.resolved` in `finally`. |
| `agent_host/adapters/ipc_approval.py:83-95` | `_decide`: `always` without `offers_always`, or a missing owner auth, means `deny`. |
| `agent_host/adapters/ipc_approval.py:98-116` | `PluginPermissionClassifier`: per-tool rules, fails closed to a card. |
| `agent_host/contracts/types/approval.py:19-33` | `ApprovalRequest` (frozen): tool, title, detail, reasons, risk, offers_always, requires_owner_auth. |
| `agent_host/contracts/types/tool_context.py:72-95` | `ShellToolContext`. |
| `agent_host/adapters/tools/shell/plugin.py:45` | Imports `_normalize` from `allow_store`. |
| `agent_host/adapters/tools/shell/plugin.py:219-241` | `configure(client, allow_store, allowed_roots, home, audit, …)`. |
| `agent_host/adapters/tools/shell/plugin.py:278-299` | `permission_class`: read-only and confident means no permission; otherwise `risky`. |
| `agent_host/adapters/tools/shell/plugin.py:323-399` | `_run`: classify, then `_plan` (refusal), then the Plan Mode block, then `_approve`, then the audit decision, then an `always` adds to the allow store, then run. |
| `agent_host/adapters/tools/shell/plugin.py:510-534` | `_approve`. `card_free` means `auto_read_only`; an exact allow-store hit (not `never_always`, ≤ 120 s) means `allow_store`; otherwise a card with `offers_always = not never_always`. |
| `agent_host/adapters/tools/shell/plugin.py:674-697` | `_audit_decision`: the `shell` record with `command_sha256`, before any run. |
| `agent_host/adapters/tools/shell/allow_store.py:30-39,95-151` | v1 store: AAD `shell-allow:v1`, `{"version":1,"commands":[…]}`, path `~/Library/Application Support/AIAgent/shell/allow.bin`, fails closed to empty, re-reads the file on every call. |
| `agent_host/adapters/tools/shell/ipc_handlers.py:60-85` | `shell.allow_list` / `shell.allow_remove` on `ExactCommandAllowStore`. |
| `agent_host/composition.py:109-123` | `build_approval_wiring` builds the port, the answer table and the classifier (files registered). |
| `agent_host/composition.py:177-201` | `register_shell`: `ExactCommandAllowStore(memory_root.parent/"shell"/"allow.bin", shell_allow_key())`, `plugin.configure`, and the handler registration including the allow list. |
| `agent_host/main.py:514-518` | `build_approval_wiring(ipc_bridge, pending_tool_confirmations, timeout_s=…)`. |
| `agent_host/main.py:520-570` | `PromptOrchestrator(...)`. |
| `agent_host/main.py:809-811` | `register_shell(...)`. |
| `agent_host/main.py:828-832` | `notes.*` handler registration; the new handlers go after these. |
| `agent_host/main.py:966-993` | Shutdown `finally`. `main.py` is 1,395 lines; the architecture test caps it at 1,500. |
| `agent_host/core/handlers/infrastructure.py:735-748` | `tool.confirm` for `approval-…` ids records `(decision, owner_authenticated)`. |
| `agent_host/core/handlers/infrastructure.py:1063-1205` | `_run_computer_session`: builds `Guard()`, `IPCGuardPrompt`, `LiveSession(...)`. |
| `agent_host/computer_use/guard.py:60-71` | `GuardCategory`: 9 values (`unknown` included). |
| `agent_host/computer_use/guard.py:75-92` | `NO_TASK_SCOPE` and `OWNER_AUTH_CATEGORIES`. |
| `agent_host/computer_use/guard.py:456-466` | `_WHY` card reasons. |
| `agent_host/computer_use/guard.py:707-736` | `Guard.check`: `None` for an act with no category. |
| `agent_host/computer_use/guard.py:738-763` | `record`: a denial adds `target_key`, `deny_key`, `element_key` and the landing keys; `task` adds `target_key`. |
| `agent_host/computer_use/live_ipc.py:338-430` | `IPCGuardPrompt.ask` builds `ui.guard`; `owner_auth = category in OWNER_AUTH_CATEGORIES` (line 409). |
| `agent_host/computer_use/live_session.py:1-21` | Ring rule: stdlib plus this package (and contracts; see `test_computer_use_imports_nothing_outward`). |
| `agent_host/computer_use/live_session.py:1239-1240` | A routine stops at an approval boundary (`guard.check` not `None`). |
| `agent_host/computer_use/live_session.py:1568-1670` | `_attempt`: guard verdict, scope permission, sticky denials, `_decide`, pre-check, `_execute(guarded=…)`. |
| `agent_host/computer_use/live_session.py:1772-1840` | `_precheck`: same app, host and targets and the same verdict key on a fresh perceive, or nothing is done. |
| `agent_host/computer_use/live_session.py:2174-2180` | A single retry for an unguarded AX radio-button click. |
| `docs/computer-use-live-protocol.md:676-702` | `ui.guard` example (`send_submit`). |
| `docs/computer-use-live-protocol.md:912-915` | C8 rows `guard.category`, `guard.buttons`, `guard.owner_auth`. |
| `tests/unit/test_cu_guard.py:106-123` | The category set equals the doc row. |
| `tests/unit/test_cu_live_protocol_doc.py:162-208` | Guard card doc examples match the backend. |
| `ui/AIAgentUI/Services/Permissions/PermissionBackend.swift:33-48,54-118` | `PermissionBackend` protocol and `LivePermissionBackend`. Levels throw `.unavailable`; rules are shell commands with honest defaults. |
| `ui/AIAgentUI/Services/Permissions/PermissionStore.swift:122-165` | `setLevel` / `reset` (one `setLevel` per action) / `removeRule` / `setRemoveIfUnused`. |
| `ui/AIAgentUI/Views/Settings/ToolPermissionsModel.swift:99-142` | The floor table `backendFloor` (the stub) and `isOffered`. |
| `ui/AIAgentUI/Views/Settings/WithoutAskingPane.swift:24-40,253-278` | Usage text (the stub) and the removal confirm sheet (C22). |
| `ui/AIAgentUI/Views/Settings/SettingsWindowView.swift:20-34` | `SettingsCapabilities.live` (the stub). |
| `ui/AIAgentUI/Views/Approval/ApprovalCard.swift:333-339` | `settingsRuleID` derives a UUID from the shell command. |
| `ui/AIAgentUI/Navigation/AppNavigation.swift:76-84` | `editInSettings(ruleID:)` and `deepLink(forRuleID:)` (UUID strings only). |
| `ui/AIAgentUI/Navigation/ApprovalCardRegistry.swift:58-64` and `RunEventRouter.swift:49-53` | Host resolution routed to the card model. |
| `ui/AIAgentUI/Views/ComputerUse/Live/LiveOverlayModel.swift:199-349` | Guard category sets, titles, icons and denied phrases. An unknown category fails closed: owner auth, high risk. |
| `ui/AIAgentUI/Services/ComputerUse/Live/GuardNotifier.swift:36-41` | `titledCategories`. |

## 6. Design

### 6.1 Contracts (Ring 0)

All new files are stdlib-only. `tests/unit/test_architecture_rules.py::TestContractsImportRules`
proves it.

#### 6.1.1 `agent_host/contracts/types/permissions.py` (new)

```python
"""Per-action permission levels (D-08): the backend-owned catalogue, the effective levels, what a
tool call matches, and what the PolicyGate decided.

Ring 0: standard library only. Labels and details are the design's exact strings
(reference/Settings.logic.md ``static T``); test_permission_catalogue.py keeps them equal to
ui/AIAgentUI/Models/Redesign/ToolActionCatalog.swift.
"""

from __future__ import annotations

import json
import unicodedata
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass
from types import MappingProxyType
from typing import Literal, get_args

PermissionLevel = Literal["never", "askFirst", "allow"]
#: Strictest first: never < askFirst < allow.
LEVELS: tuple[PermissionLevel, ...] = get_args(PermissionLevel)
_RANK: Mapping[str, int] = MappingProxyType({lvl: i for i, lvl in enumerate(LEVELS)})

ToolId = Literal["files", "shell", "computerUse", "notes", "web", "system"]
StoreState = Literal["defaults", "ok", "damaged"]
SettingsErrorReason = Literal["not_found", "version_conflict", "store_unavailable", "cap",
                              "superseded"]


def is_level(value: object) -> bool:
    return isinstance(value, str) and value in _RANK


def looser(candidate: PermissionLevel, than: PermissionLevel) -> bool:
    """True when ``candidate`` grants more than ``than``."""
    return _RANK[candidate] > _RANK[than]


def strictest(levels: Iterable[PermissionLevel]) -> PermissionLevel:
    """The most restrictive of ``levels``; ``"allow"`` when there are none."""
    result: PermissionLevel = "allow"
    for level in levels:
        if _RANK[level] < _RANK[result]:
            result = level
    return result


def safe_mode_level(default: PermissionLevel) -> PermissionLevel:
    """D-08: the level used while the store is damaged, min(default, askFirst)."""
    return strictest((default, "askFirst"))


@dataclass(frozen=True)
class ToolInfo:
    tool_id: ToolId
    name: str
    detail: str


@dataclass(frozen=True)
class ActionPolicy:
    """One Settings › Tool Permissions row. ``max_level`` is the loosest level the host accepts
    (C14). ``locked`` pins the level at ``default_level`` (a host invariant).
    ``available=False`` means the capability does not exist (pinned at ``never``)."""

    action_id: str
    tool: ToolId
    label: str
    detail: str
    default_level: PermissionLevel
    max_level: PermissionLevel
    high_risk: bool
    locked: bool = False
    available: bool = True

    def __post_init__(self) -> None:
        if looser(self.default_level, self.max_level):
            raise ValueError(f"{self.action_id}: default is looser than max")
        if self.high_risk and self.max_level == "allow":
            raise ValueError(f"{self.action_id}: a high-risk action can never be Allow")
        if self.locked and self.default_level != self.max_level:
            raise ValueError(f"{self.action_id}: a locked action has one level")
        if not self.available and (self.default_level, self.max_level) != ("never", "never"):
            raise ValueError(f"{self.action_id}: an unavailable action is pinned at never")

    @property
    def settable(self) -> bool:
        return self.available and not self.locked


TOOLS: tuple[ToolInfo, ...] = (
    ToolInfo("files", "Files", "Finds, reads, moves, renames and deletes files"),
    ToolInfo("shell", "Shell", "Runs terminal commands in zsh"),
    ToolInfo("computerUse", "Computer Use", "Operates other apps with its own cursor"),
    ToolInfo("notes", "Notes", "Summaries, guides, flashcards and tables"),
    ToolInfo("web", "Web", "Searches and reads web pages"),
    ToolInfo("system", "System and Keychain", "System Settings and saved passwords"),
)

CATALOGUE: tuple[ActionPolicy, ...] = (
    ActionPolicy("files.read", "files", "Read and search files",
                 "Only inside your allowed folders", "allow", "allow", False),
    ActionPolicy("files.change", "files", "Move, rename and copy",
                 "Every change can be undone from the receipt", "askFirst", "askFirst", False),
    ActionPolicy("files.trash", "files", "Move to Trash",
                 "Put Back from the receipt or the Trash", "askFirst", "askFirst", True),
    ActionPolicy("files.perm", "files", "Delete permanently",
                 "Skips the Trash and can’t be undone", "never", "never", True, locked=True),
    ActionPolicy("shell.in", "shell", "Commands in allowed folders",
                 "Read-only commands like ls and git status included", "askFirst", "askFirst",
                 False),
    ActionPolicy("shell.out", "shell", "Commands outside allowed folders",
                 "Anywhere else on this Mac", "askFirst", "askFirst", True),
    ActionPolicy("shell.net", "shell", "Commands that use the network",
                 "curl, git push, brew install and similar", "askFirst", "askFirst", False),
    ActionPolicy("shell.sudo", "shell", "Commands with sudo",
                 "Runs as administrator", "askFirst", "askFirst", True),
    ActionPolicy("computer.app", "computerUse", "Start using an app",
                 "Asks once per app in each task", "askFirst", "askFirst", False),
    ActionPolicy("computer.type", "computerUse", "Click and type in that app",
                 "Any key or mouse move from you pauses it", "allow", "allow", False),
    ActionPolicy("computer.buy", "computerUse", "Purchases and payments",
                 "App Store, Apple Pay and checkout pages", "askFirst", "askFirst", True),
    ActionPolicy("notes.make", "notes", "Create and edit notes",
                 "Stored on this Mac", "allow", "allow", False),
    ActionPolicy("notes.del", "notes", "Delete notes", "", "askFirst", "allow", False),
    ActionPolicy("web.search", "web", "Search the web", "", "allow", "allow", False),
    ActionPolicy("web.open", "web", "Open web pages", "Read only, no forms", "allow", "allow",
                 False),
    ActionPolicy("web.dl", "web", "Download files", "Saved to ~/Downloads", "never", "never",
                 False, available=False),
    ActionPolicy("system.set", "system", "Change System Settings",
                 "Privacy, network and login items", "askFirst", "askFirst", True),
    ActionPolicy("system.kc", "system", "Read passwords and tokens",
                 "From your login keychain", "askFirst", "askFirst", True),
)
CATALOGUE_BY_ID: Mapping[str, ActionPolicy] = MappingProxyType(
    {a.action_id: a for a in CATALOGUE})


def default_levels() -> dict[str, PermissionLevel]:
    return {a.action_id: a.default_level for a in CATALOGUE}


def safe_mode_levels() -> dict[str, PermissionLevel]:
    return {a.action_id: safe_mode_level(a.default_level) for a in CATALOGUE}


@dataclass(frozen=True)
class LevelsSnapshot:
    """The effective level of every catalogue action, as one immutable value. The gate swaps
    whole snapshots, so a check never sees half of a change."""

    version: int
    state: StoreState
    levels: Mapping[str, PermissionLevel]

    @staticmethod
    def build(version: int, state: StoreState,
              levels: Mapping[str, PermissionLevel]) -> "LevelsSnapshot":
        full = {a.action_id: levels.get(a.action_id, a.default_level) for a in CATALOGUE}
        return LevelsSnapshot(version, state, MappingProxyType(full))

    def level(self, action_id: str) -> PermissionLevel:
        return self.levels.get(action_id, "never")  # an unknown id fails closed

    def level_for(self, action_ids: Iterable[str]) -> PermissionLevel:
        return strictest(self.level(a) for a in action_ids)


@dataclass(frozen=True)
class ActionMatch:
    """What one tool call does, in catalogue terms. ``action_ids`` lists the most specific
    first; ``()`` means the call is outside the catalogue (an explicit exemption).
    ``own_card``: the tool raises its own owner card for this call. ``detail``: the
    host-built card line for a gate card (untrusted parts already passed through
    ``card_quote``)."""

    action_ids: tuple[str, ...] = ()
    own_card: bool = False
    detail: str = ""

    def __post_init__(self) -> None:
        unknown = [a for a in self.action_ids if a not in CATALOGUE_BY_ID]
        if unknown:
            raise ValueError(f"unknown catalogue actions: {unknown}")


@dataclass(frozen=True)
class GateOutcome:
    allowed: bool
    action_ids: tuple[str, ...] = ()
    level: PermissionLevel | None = None
    message: str = ""  # model-facing text when refused; fixed host strings only


#: computer use and the shell plugin read levels through this (no core import).
PolicyLookup = Callable[[tuple[str, ...]], PermissionLevel]

#: Model-facing refusal texts, shared by the gate, the shell plugin and computer use.
#: ``{label}`` is always a catalogue label, never model text.
NEVER_TEXT = ("The owner turned off \u201c{label}\u201d in Settings \u203a Tool Permissions, so this "
              "was not done. Don't retry it; adapt your plan or tell the owner what you couldn't do.")
DENIED_TEXT = ("The owner didn't allow \u201c{label}\u201d for this task, so this was not done. "
               "Don't retry it in this task.")
DENIED_BEFORE_TEXT = ("The owner already said no to \u201c{label}\u201d in this task, so this was "
                      "not done (they were not asked again).")
TIGHTENED_TEXT = ("The owner turned off \u201c{label}\u201d while the request was waiting, so this "
                  "was not done.")
NO_OWNER_TEXT = ("\u201c{label}\u201d needs the owner's OK and they couldn't be asked, so this was "
                 "not done.")
UNCLASSIFIED_TEXT = ("This call couldn't be checked against the owner's Tool Permissions, so it was "
                     "not done.")
AUDIT_TEXT = ("This was not done: the audit log couldn't be written, and nothing is asked or run "
              "without its record.")


class SettingsStoreError(Exception):
    """A sealed settings store refused or failed. ``reason`` is a D-24 reason."""

    def __init__(self, reason: SettingsErrorReason, message: str) -> None:
        super().__init__(message)
        self.reason: SettingsErrorReason = reason


_HIDDEN = frozenset({"Cc", "Cf", "Zl", "Zp"})


def card_quote(value: object, limit: int = 300) -> str:
    """Untrusted text for a host-built card line. It is JSON-quoted, with control, format
    (bidi, zero-width), line and paragraph separator characters shown as \\uXXXX. Text past
    ``limit`` characters is cut and marked "… (+N more chars)"."""
    text = value if isinstance(value, str) else str(value)
    shown, more = text[:limit], max(0, len(text) - limit)
    quoted = json.dumps(shown, ensure_ascii=False)
    escaped = "".join(f"\\u{ord(ch):04x}" if unicodedata.category(ch) in _HIDDEN else ch
                      for ch in quoted)
    return escaped + (f" … (+{more} more chars)" if more else "")
```

#### 6.1.2 `agent_host/contracts/ports/permissions.py` (new)

```python
from collections.abc import Mapping
from typing import Any, Protocol

from agent_host.contracts.types.permissions import ActionMatch, LevelsSnapshot, PermissionLevel


class PermissionLevelStore(Protocol):
    def load(self) -> LevelsSnapshot:
        """Current effective levels. Never raises: missing → defaults, damaged → safe mode."""
        ...

    def save(self, levels: Mapping[str, PermissionLevel], *,
             expected_version: int) -> LevelsSnapshot:
        """Persist ``levels`` (every catalogue id). Raises SettingsStoreError
        (version_conflict | store_unavailable)."""
        ...

    def mark_damaged(self) -> None:
        """A-6: after a failed tightening save, move ``permissions.bin`` aside so the next
        ``load()`` is ``damaged`` (safe mode), never the older, looser file. Never raises."""
        ...


class ActionClassifier(Protocol):
    def classify(self, tool: str, arguments: Mapping[str, Any]) -> ActionMatch:
        """Raises ValueError for an unregistered tool or an unknown action (fail closed)."""
        ...

    def reachable_actions(self, tool: str) -> tuple[str, ...]:
        """Every catalogue action the tool's rule can return; () when not governed."""
        ...
```

#### 6.1.3 `agent_host/contracts/types/rules.py` (new)

```python
"""Always Allow rules, records v2 (D-15). Ring 0: standard library only."""

from __future__ import annotations

import re
import unicodedata
import uuid
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass
from types import MappingProxyType
from typing import Literal, get_args

RuleTool = Literal["shell"]
RuleVerb = Literal["run"]
RuleScope = Literal["any_folder"]
RuleOrigin = Literal["card", "migrated"]
UnusedExpiry = Literal["never", "days30", "days90"]
RulesState = Literal["ok", "damaged"]

VERB_LABELS: Mapping[str, str] = MappingProxyType({"run": "Run"})
SCOPE_LABELS: Mapping[str, str] = MappingProxyType({"any_folder": "in any folder"})
_EXPIRY_DAYS: Mapping[str, int] = MappingProxyType({"days30": 30, "days90": 90})
_EXPIRY_RANK: Mapping[str, int] = MappingProxyType({"days30": 0, "days90": 1, "never": 2})
DAY_MS = 86_400_000
STALE_AFTER_DAYS = 30
MAX_RULES = 2_000
MAX_TARGET_CHARS = 8_000
SHELL_STRIP = " \t\r\n"  # ASCII only, exactly as the v1 store (allow_store.py:34)
_RULE_ID = re.compile(r"rule-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")


def normalize_shell_target(text: str) -> str:
    return text.strip(SHELL_STRIP)


def new_rule_id() -> str:
    return f"rule-{uuid.uuid4()}"


def is_rule_id(value: object) -> bool:
    return isinstance(value, str) and _RULE_ID.fullmatch(value) is not None


def is_expiry(value: object) -> bool:
    return isinstance(value, str) and value in _EXPIRY_RANK


def expiry_looser(candidate: UnusedExpiry, than: UnusedExpiry) -> bool:
    return _EXPIRY_RANK[candidate] > _EXPIRY_RANK[than]


@dataclass(frozen=True)
class RuleKey:
    """What a rule matches: exactly this tool, verb, target and scope."""

    tool: RuleTool
    verb: RuleVerb
    target: str
    scope: RuleScope

    def __post_init__(self) -> None:
        if (self.tool not in get_args(RuleTool) or self.verb not in get_args(RuleVerb)
                or self.scope not in get_args(RuleScope)):
            raise ValueError("unknown rule tool, verb or scope")
        if (not self.target or self.target != normalize_shell_target(self.target)
                or len(self.target) > MAX_TARGET_CHARS):
            raise ValueError("a rule target is a non-empty, normalised, bounded string")


@dataclass(frozen=True)
class AlwaysAllowRule:
    rule_id: str
    tool: RuleTool
    verb: RuleVerb
    target: str
    scope: RuleScope
    origin: RuleOrigin
    origin_task_id: str | None
    created_at_ms: int
    uses: int
    last_used_ms: int | None
    remove_if_unused: UnusedExpiry

    def __post_init__(self) -> None:
        RuleKey(self.tool, self.verb, self.target, self.scope)  # validates
        if not is_rule_id(self.rule_id) or self.origin not in get_args(RuleOrigin):
            raise ValueError("bad rule id or origin")
        if not is_expiry(self.remove_if_unused) or self.uses < 0 or self.created_at_ms < 0:
            raise ValueError("bad expiry, uses or created_at_ms")

    @property
    def key(self) -> RuleKey:
        return RuleKey(self.tool, self.verb, self.target, self.scope)

    def idle_since_ms(self) -> int:
        return self.last_used_ms if self.last_used_ms is not None else self.created_at_ms

    def expires_at_ms(self) -> int | None:
        days = _EXPIRY_DAYS.get(self.remove_if_unused)
        return None if days is None else self.idle_since_ms() + days * DAY_MS

    def is_expired(self, now_ms: int) -> bool:
        expires = self.expires_at_ms()
        return expires is not None and now_ms >= expires

    def is_stale(self, now_ms: int) -> bool:
        return now_ms - self.idle_since_ms() >= STALE_AFTER_DAYS * DAY_MS


@dataclass(frozen=True)
class RulesSnapshot:
    version: int
    state: RulesState
    rules: tuple[AlwaysAllowRule, ...]  # oldest first (created_at_ms, then rule_id)
    recovered_at_ms: int | None = None  # a damaged file was moved aside at this time
    unsaved: bool = False               # A-6: a narrowing applied in memory; its save failed


#: IPCApprovalPort calls this after an "always" answer; returns the rule id or None.
RuleRecorder = Callable[["RuleKey"], Awaitable[str | None]]
#: P2's receipts: the owner-written title of a task, or None (purged or unknown).
TaskTitleLookup = Callable[[str], str | None]


def clean_title(text: str, limit: int = 120) -> str:
    """Owner text for display: control, format and separator characters removed, capped."""
    kept = "".join(ch for ch in text if unicodedata.category(ch) not in {"Cc", "Cf", "Zl", "Zp"})
    return kept[:limit]
```

#### 6.1.4 `agent_host/contracts/ports/rules.py` (new)

```python
from typing import Protocol

from agent_host.contracts.types.rules import (AlwaysAllowRule, RuleKey, RuleTool,
                                              RulesSnapshot, UnusedExpiry)


class RuleStore(Protocol):
    """Every mutating method bumps ``version`` and raises SettingsStoreError
    (not_found | version_conflict | store_unavailable | cap | superseded).
    ``flush_uses`` is the exception: it never bumps ``version``. All methods block (file I/O);
    core calls them through asyncio.to_thread."""

    def snapshot(self) -> RulesSnapshot: ...
    def match(self, key: RuleKey, *, now_ms: int) -> AlwaysAllowRule | None: ...
    def record_use(self, rule_id: str, *, at_ms: int) -> None: ...
    def flush_uses(self) -> bool: ...
    def add(self, rule: AlwaysAllowRule) -> RulesSnapshot: ...
    def update_expiry(self, rule_id: str, remove_if_unused: UnusedExpiry, *,
                      expected_version: int | None) -> tuple[AlwaysAllowRule, RulesSnapshot]: ...
    def remove(self, rule_id: str, *,
               expected_version: int | None) -> tuple[AlwaysAllowRule, RulesSnapshot]: ...
    def find_target(self, tool: RuleTool, target: str) -> AlwaysAllowRule | None: ...
    def expire(self, *, now_ms: int) -> tuple[tuple[AlwaysAllowRule, ...], RulesSnapshot]: ...
```

#### 6.1.5 Changes to existing contracts

- `contracts/types/approval.py` `ApprovalRequest` gains two optional fields. Both have defaults,
  so every existing constructor still works.

  ```python
  action_id: str | None = None   # D-08 catalogue action this card is about (display, audit)
  rule: RuleKey | None = None    # D-15: what an "always" answer saves
  ```

  `__post_init__` adds: `if self.rule is not None and not self.offers_always: raise ValueError`.
  If P1 already added `action_id`, keep P1's field and add only `rule`.
- `contracts/types/tool_context.py` `ShellToolContext` gains
  `policy_level: PolicyLookup | None = None`. `None` keeps today's behaviour (tests). Production
  always wires it (§9 WP4.3 regression test).

### 6.2 Core (Ring 1)

#### 6.2.1 `agent_host/core/services/policy_gate.py` (new, X-8)

```python
GATE_DEFERRED_TOOLS: frozenset[str] = frozenset({"files", "manage_notes", "browse_web"})

class PolicyGate:
    MAX_TASKS = 512

    def __init__(self, *, initial: LevelsSnapshot, classifier: ActionClassifier,
                 audit: AuditPort,
                 to_thread: Callable[..., Awaitable[Any]] = asyncio.to_thread) -> None: ...
    def snapshot(self) -> LevelsSnapshot: ...
    def level_for(self, action_ids: tuple[str, ...]) -> PermissionLevel: ...   # a PolicyLookup
    def reachable_actions(self, tool: str) -> tuple[str, ...]: ...
    def tool_fully_off(self, tool: str) -> bool: ...
    def install(self, snapshot: LevelsSnapshot, *, changed: Iterable[str]) -> None: ...
    def forget_task(self, task_id: str) -> None: ...
    async def enforce(self, tool: str, arguments: Mapping[str, Any], *, request_id: str,
                      requester: ApprovalRequester | None) -> GateOutcome: ...
```

State:
- `_snapshot: LevelsSnapshot`, swapped by reference.
- `_tasks: OrderedDict[str, _TaskAnswers]` with `granted: set[str]` and `denied: set[str]`, an LRU
  of `MAX_TASKS`.

The gate holds no locks: everything runs on the event loop, and `install` is a single reference
assignment.

**Model-facing texts** (the constants in `contracts/types/permissions.py`, §6.1.1, rendered here; `{label}` is the catalogue label, never model text):

| Constant | Text |
|---|---|
| `NEVER_TEXT` | The owner turned off “{label}” in Settings › Tool Permissions, so this was not done. Don't retry it; adapt your plan or tell the owner what you couldn't do. |
| `DENIED_TEXT` | The owner didn't allow “{label}” for this task, so this was not done. Don't retry it in this task. |
| `DENIED_BEFORE_TEXT` | The owner already said no to “{label}” in this task, so this was not done (they were not asked again). |
| `TIGHTENED_TEXT` | The owner turned off “{label}” while the request was waiting, so this was not done. |
| `NO_OWNER_TEXT` | “{label}” needs the owner's OK and they couldn't be asked, so this was not done. |
| `UNCLASSIFIED_TEXT` | This call couldn't be checked against the owner's Tool Permissions, so it was not done. |
| `AUDIT_TEXT` | This was not done: the audit log couldn't be written, and nothing is asked or run without its record. |

**`enforce` algorithm**

1. `ctx = current_task()` (P2, X-6); `task_id = ctx.task_id if ctx is not None else None`.
2. `match = await to_thread(classifier.classify, tool, arguments)`. On any exception: audit
   `policy_decision{outcome: "unclassifiable"}` (best effort) and return
   `GateOutcome(False, message=UNCLASSIFIED_TEXT)`.
3. If `match.action_ids == ()`, return `GateOutcome(True)`. This is an explicit exemption, and no
   audit is written.
4. `snap = self._snapshot` (one read). `level = snap.level_for(match.action_ids)`.
5. If `level == "never"`:
   - audit `policy_decision{outcome: "refused"}`. A refusal is safe, so a failed write doesn't
     change the result.
   - Return refused with `NEVER_TEXT` for the first id whose level is `never`.
6. If `level == "allow"`, return allowed.
7. `askFirst`. If `match.own_card`, return allowed: the tool's own card is the ask.
8. `uncovered = [a for a in ids if snap.level(a) == "askFirst" and a not in granted(task_id)]`.
   - If any of them is in `denied(task_id)`: audit `outcome: "denied_before"` and return refused
     with `DENIED_BEFORE_TEXT`.
   - If `uncovered` is empty, return allowed. No audit: the task already answered.
9. If `requester is None`, return refused with `NO_OWNER_TEXT`.
10. Build the card:
    ```python
    ApprovalRequest(
        tool=tool,
        title=CATALOGUE_BY_ID[uncovered[0]].label,
        detail=match.detail or CATALOGUE_BY_ID[uncovered[0]].label,
        reasons=tuple(f"You chose Ask First for “{CATALOGUE_BY_ID[a].label}” in Settings › "
                      "Tool Permissions" for a in uncovered),
        risk="high" if any(CATALOGUE_BY_ID[a].high_risk for a in uncovered) else "low",
        offers_always=False,
        requires_owner_auth=any(CATALOGUE_BY_ID[a].high_risk for a in uncovered),
        action_id=uncovered[0],
    )
    ```
11. Audit `policy_decision{outcome: "asked"}`. On `AuditLogError`, return refused with
    `AUDIT_TEXT`; no card is sent.
12. `decision = await requester(request)`. The P1 port enforces the deadline, exempts the wait
    from the prompt timeout, and emits `approval.resolved`.
13. Re-read `self._snapshot` (P4-D8). If any of `match.action_ids` is now `never`: audit
    `outcome: "refused_after_card"` and return refused with `TIGHTENED_TEXT`.
14. If `decision == "once"`: add `uncovered` to `granted(task_id)` when `task_id` is set. Audit
    `outcome: "granted_once"`; on `AuditLogError` return refused with `AUDIT_TEXT`. Return allowed.
15. Otherwise (`deny`, or a timeout or disconnect, which the port reports as `deny`): add
    `uncovered` to `denied(task_id)`. Audit `outcome: "denied"` (best effort). Return refused with
    `DENIED_TEXT`.

**Audit record** `policy_decision`:

```text
{request_id, task_id, tool, action_ids, level, outcome}
```

`outcome` is one of `refused`, `asked`, `granted_once`, `denied`, `denied_before`,
`refused_after_card` or `unclassifiable`. The record never holds arguments or the card detail
(D-22).

**Other methods**

- `level_for(ids)` returns `self._snapshot.level_for(ids)`, or `"allow"` for `()`.
- `reachable_actions(tool)` returns `classifier.reachable_actions(tool)`.
- `tool_fully_off(tool)` is true when `reachable_actions(tool)` is non-empty and every one of
  them is `never`.
- `install(snapshot, changed)`:
  1. `self._snapshot = snapshot`;
  2. for every task, `granted -= changed` and `denied -= changed` (P4-D2).
- `forget_task(task_id)` pops the task's answers.

#### 6.2.2 Orchestrator (`agent_host/core/orchestrator.py`)

1. **Constructor.** Add `policy_gate: Any = None` after `permission_classifier` (line 165) and store
   it as `self._policy_gate`.
2. **`_executes_on_device(client, tool_name) -> bool`.** A new private method holding the logic of
   lines 2290-2300: an iOS or iPadOS client, and the tool is in its `supported_tools`. The
   device-proxy branch (2302) calls it instead of recomputing.
3. **Gate insertion** after the `request_permission` branch (after line 1562, before the Plan Mode
   discovery check):

   ```python
   if self._policy_gate is not None and not self._executes_on_device(client, tool_call.name):
       _gate = await self._policy_gate.enforce(
           tool_call.name, dict(tool_call.arguments or {}), request_id=request_id,
           requester=self.approval_requester(client=client, request_id=request_id),
       )
       if not _gate.allowed:
           if show_tool_call_card:
               await self._ipc_bridge.send_request_message(
                   client=client, request_id=request_id,
                   payload=ToolCallNotification.failed(
                       request_id, tool_call.name, tool_call.arguments, _gate.message,
                   ).to_bytes(),
                   require_in_flight=True,
               )
           conversation_history.append(model_content)
           conversation_history.append(types.Content(role="user", parts=[
               types.Part.from_function_response(
                   name=tool_call.name,
                   response={"ok": False, "output": {"error": _gate.message}},
               ),
           ]))
           last_non_terminal_result = (_gate.message, {
               "name": tool_call.name, "arguments": tool_call.arguments,
               "status": "failed", "result": _gate.message[:200],
           })
           continue
   ```

   For `computer_use` this runs **before** the task card, so a `never` on `computer.app` means no
   card is ever shown.
4. **`_handle_permission_request`** (P4-D3). Insert after `_audit` is defined (line 326), before
   the classification:

   ```python
   gate = self._policy_gate
   if gate is not None and gate.tool_fully_off(target):
       _audit("policy_never")
       return {"granted": False, "reason": "policy_never", "note": (
           f"The owner turned off `{target}` in Settings › Tool Permissions. Don't call it; "
           "tell the owner what you couldn't do.")}
   if gate is not None and target in GATE_DEFERRED_TOOLS:
       _audit("deferred_to_policy_gate")
       return {"granted": True, "note": (
           f"Calls to `{target}` are checked against the owner's Tool Permissions when you make "
           "them: they run, the owner is asked, or they are refused. Call it now; don't request "
           "permission for it again.")}
   ```

   The rest of the method is unchanged (`shell`, `computer_use`, `read_screen`).
   `_session_permission_grants` is never consulted by the gate (test in §9 WP4.2).
5. **`_shell_tool_context`** passes
   `policy_level=self._policy_gate.level_for if self._policy_gate is not None else None`
   (WP4.3).
6. **`process_prompt` `finally`** (line 2671). Read `ctx = current_task()` and add
   `if self._policy_gate is not None and ctx is not None: self._policy_gate.forget_task(ctx.task_id)`.

#### 6.2.3 `agent_host/core/use_cases/manage_permissions.py` (new)

```python
class PermissionUseCases:
    def __init__(self, *, store: PermissionLevelStore, gate: PolicyGate,
                 owner_auth: OwnerAuthVerifier, audit: AuditPort,
                 broadcast: Callable[[str, str, dict[str, Any]], Awaitable[int]],
                 to_thread: Callable[..., Awaitable[Any]] = asyncio.to_thread) -> None: ...
    async def handle_list(self, request: Any, client: Any) -> None: ...
    async def handle_set(self, request: Any, client: Any) -> None: ...
    async def handle_reset(self, request: Any, client: Any) -> None: ...
    @staticmethod
    def list_payload(snapshot: LevelsSnapshot) -> dict[str, Any]: ...   # §7.1, also used by tests
```

One `asyncio.Lock` serialises `set` and `reset`. `list` reads `gate.snapshot()` without the lock.

**`handle_set` algorithm**

1. Read `params` (unknown keys are ignored).
   - `action_id` must be a `str` of at most 64 characters; otherwise `invalid_params`.
   - `level` must pass `is_level`; otherwise `invalid_params`.
   - `expected_version` is absent or an `int ≥ 0` that is not a `bool`; otherwise
     `invalid_params`.
2. `policy = CATALOGUE_BY_ID.get(action_id)`. Missing: `not_found`.
3. Not `policy.settable`: `locked`.
4. `looser(level, policy.max_level)`: `above_floor`.
5. Under the lock:
   1. `snap = gate.snapshot()`.
   2. If `expected_version` was given and differs from `snap.version`: `version_conflict`.
   3. `current = snap.level(action_id)`. If `level == current`, reply with the current action
      payload and `snap.version`. Nothing is audited or broadcast (idempotent).
   4. If `looser(level, current)`:
      `auth = owner_auth.verify("permissions.set", params, OwnerAuthClaim.from_params(
      str(client.address), params))`. If not `auth.verified`, refuse with
      `owner_auth_error_reason(auth)`.
   5. `new_levels = {**snap.levels, action_id: level}`.
   6. Audit `permission_level_changed`:
      `{action_id, from: current, to: level, owner_authenticated: looser(level, current), version: snap.version + 1, store_state: snap.state}`.
      On `AuditLogError`: a loosening refuses with `store_unavailable`; a tightening sets
      `audit_failed = True` and continues (A-6, P4-D21).
   7. `new_snap = await to_thread(store.save, new_levels, expected_version=snap.version)`. On
      `SettingsStoreError(r)`: best-effort audit `permission_level_change_failed {action_id}`;
      a loosening refuses with `r`; a tightening (unless `r` is `version_conflict`) calls
      `await to_thread(store.mark_damaged)`, builds
      `new_snap = LevelsSnapshot.build(snap.version, snap.state, new_levels)` in memory and sets
      `unsaved = True`.
   8. `gate.install(new_snap, changed={action_id})`.
6. Broadcast `("permissions", "changed", {"version": new_snap.version, "action_ids": [action_id]})`.
7. Reply `{"action": <action payload>, "version": new_snap.version}`, plus
   `"audit": "store_unavailable"` when `audit_failed` or `unsaved` (A-6).

**`handle_reset`**

- `tool_id` must be one of the six tool ids; otherwise `invalid_params`.
- Under the lock, with the same `expected_version` rule:
  1. `changes = [(id, snap.level(id), policy.default_level)]` for every settable action of the
     tool whose level differs from its default.
  2. If there are none, reply with the current tool payload.
  3. If any change loosens, verify owner auth with method `"permissions.reset"` (claim and
     reason as in `handle_set`).
  4. Audit `permission_levels_reset`:
     `{tool_id, changes: [{action_id, from, to}], owner_authenticated, version}`.
  5. Save, then `install(changed=ids)`. A reset that only tightens follows `handle_set`'s A-6
     rules (audit or save failure → applied in memory, `"audit": "store_unavailable"`); a reset
     that loosens anything refuses on either failure.
- Broadcast with `action_ids` set to the changed ids.
- Reply `{"tool": <tool payload>, "version": n}`.

In safe mode, defaults may be looser than the effective levels, so a reset can need owner auth.

#### 6.2.4 `agent_host/core/use_cases/manage_rules.py` (new)

```python
RESTORE_TTL_MS = 30_000
MAX_PENDING_RESTORES = 64
_FORBIDDEN_RULE_KEYS = frozenset({"tool", "verb", "target", "scope", "command", "origin", "rule",
                                  "record", "uses", "created_at_ms", "last_used_ms"})

@dataclass(frozen=True)
class _PendingRestore:
    rule: AlwaysAllowRule      # the exact record as removed (pending uses merged)
    client_address: str
    expires_at_ms: int         # clock.monotonic_ms() deadline

class RuleUseCases:
    def __init__(self, *, store: RuleStore, owner_auth: OwnerAuthVerifier, audit: AuditPort,
                 broadcast: Callable[[str, str, dict[str, Any]], Awaitable[int]],
                 clock: Clock, task_titles: TaskTitleLookup | None,   # TaskJournal.task_title
                 token_factory: Callable[[], str] = lambda: secrets.token_urlsafe(16),
                 to_thread: Callable[..., Awaitable[Any]] = asyncio.to_thread) -> None: ...
    async def handle_list(self, request: Any, client: Any) -> None: ...
    async def handle_update(self, request: Any, client: Any) -> None: ...
    async def handle_remove(self, request: Any, client: Any) -> None: ...
    async def handle_restore(self, request: Any, client: Any) -> None: ...
    async def handle_shell_allow_list(self, request: Any, client: Any) -> None: ...   # legacy
    async def handle_shell_allow_remove(self, request: Any, client: Any) -> None: ... # legacy
    async def add_from_card(self, key: RuleKey) -> str | None: ...    # the RuleRecorder
    async def expire_now(self) -> int: ...
    async def flush_uses_now(self) -> bool: ...
    def rule_payload(self, rule: AlwaysAllowRule, now_ms: int) -> dict[str, Any]: ...
```

One `asyncio.Lock` serialises every mutation, including `add_from_card`, expiry and flush.

**`rule_payload`** (the wire `Rule`, §7.2): `origin_title` is
`clean_title(task_titles(origin_task_id))` when both are present, otherwise `None`. `stale` is
`rule.is_stale(now_ms)`.

**`handle_remove`**

1. `rule_id` must pass `is_rule_id`; otherwise `invalid_params`. Any key in
   `_FORBIDDEN_RULE_KEYS` present: `invalid_params`. `expected_version` follows the rule above.
2. Under the lock:
   1. Find `rule_id` in `store.snapshot().rules`; missing: `not_found`.
   2. Audit `rule_removed`:
      `{rule_id, tool, target_sha256, target_chars, via: "rules.remove", version: snap.version + 1}`.
      On failure: `audit_failed = True` and continue (a removal is a tightening, A-6).
   3. `removed, snap = to_thread(store.remove, rule_id, expected_version=…)`. A save failure
      inside `remove` still removes the record in memory and returns `snap.unsaved = True`
      (§6.3.5); only `not_found` and `version_conflict` refuse.
3. `token = token_factory()`. Store `_PendingRestore(removed, str(client.address), clock.monotonic_ms() + RESTORE_TTL_MS)`,
   dropping the oldest entry beyond `MAX_PENDING_RESTORES` and any expired entries.
4. Broadcast `{"version", "change": "removed", "rule_ids": [rule_id]}`.
5. Reply:
   `{"removed": true, "rule_id", "restore_token": token, "restore_until_ms": clock.wall_ms() + 30_000, "version"}`,
   plus `"audit": "store_unavailable"` when `audit_failed` or `snap.unsaved`.

Removal is a tightening, so it needs no owner auth.

**`handle_restore`**

1. `restore_token` must be a `str` of 16–64 URL-safe characters; otherwise `invalid_params`.
   Forbidden keys present: `invalid_params`. The method takes **nothing** but the token and the
   auth claim.
2. `pending = _restores.get(token)`:
   - missing: `not_found` (never issued, already used, or lost in a restart);
   - `pending.client_address != str(client.address)`: `not_owner`. The token is not consumed, so
     the right window can still use it within the TTL;
   - `clock.monotonic_ms() > pending.expires_at_ms`: pop it and refuse `expired`.
3. `owner_auth.verify("rules.restore", params, OwnerAuthClaim.from_params(str(client.address),
   params))`. If not `verified`, refuse with `owner_auth_error_reason(result)`; the token is
   **kept** for a retry within the TTL (A-11).
4. Pop the token (single use from here on).
5. Under the lock:
   1. If the store already has `pending.rule.key` or `pending.rule.rule_id`: `superseded`
      (re-added through a card meanwhile).
   2. Audit `rule_restored {rule_id, owner_authenticated: true, version}`.
   3. `snap = store.add(pending.rule)`: the exact record, with the same `rule_id`,
      `created_at_ms`, uses, `last_used_ms`, expiry and origin.
6. Broadcast `restored`. Reply `{"rule": <payload>, "version"}`.

**`handle_update`**

1. `rule_id` (validated) and `remove_if_unused` (`is_expiry`). Forbidden keys present:
   `invalid_params` (no widening, ever).
2. Under the lock:
   1. Look up the rule; `not_found` if missing.
   2. If the expiry is unchanged, reply as is.
   3. If `expiry_looser(new, old)`, verify owner auth for `"rules.update"` (claim and reason as
      in `handle_restore`; P8 covers this method).
   4. Audit `rule_changed {rule_id, field: "remove_if_unused", from, to, owner_authenticated, version}`.
      On failure a longer window refuses with `store_unavailable`; a shorter one continues
      (A-6).
   5. `store.update_expiry(…)` (a shorter window that fails to save still applies in memory,
      `snap.unsaved`).
   6. If the change tightened, run `store.expire(now)` at once and audit each removal (P4-D11).
3. Broadcast `updated`, and `expired` if anything went. Reply `{"rule", "version"}` (plus
   `"audit": "store_unavailable"` under A-6). The reply rule may already be past
   `expires_at_ms`; the broadcast that follows removes it.

**`add_from_card(key)`** (the `RuleRecorder`, P4-D15)

Under the lock:
1. If the snapshot state isn't `"ok"`, return `None`.
2. If a rule with the same key exists, return its id (no change, no audit).
3. Otherwise build
   `AlwaysAllowRule(new_rule_id(), …key, origin="card", origin_task_id=(ctx.task_id if (ctx := current_task()) else None), created_at_ms=clock.wall_ms(), uses=0, last_used_ms=None, remove_if_unused="never")`.
4. Audit `rule_added {rule_id, tool, target_sha256, target_chars, origin: "card", origin_task_id}`.
   On failure, return `None`.
5. `store.add` (`cap` or `store_unavailable` means return `None`).
6. Broadcast `added`. Return the id.

The run that the "always" approved still goes ahead whatever this returns; only the rule is lost.

**`expire_now`**: under the lock, `store.expire(clock.wall_ms())`. Audit `rule_expired {rule_id, remove_if_unused, idle_days}` for each removal (best effort: the removal is a tightening). Broadcast `expired` when any were removed. Return the count.

**`flush_uses_now`**: `store.flush_uses()` under the lock. When it wrote something, broadcast
`{"version", "change": "used", "rule_ids": []}`.

**Legacy handlers** (old apps; wire unchanged, `docs/shell-protocol.md` §3.5):
- `shell.allow_list` replies `{"commands": [r.target for shell rules, oldest first]}`.
- `shell.allow_remove {command}`:
  1. Same validation as today: a non-empty `str` of at most 8,000 characters, else
     `ErrorMessage.invalid_request(id, "command must be a string")`.
  2. `normalize_shell_target`, then `find_target("shell", cmd)`.
  3. If found: audit `rule_removed{via: "shell.allow_remove"}`, then `store.remove`, then
     broadcast. No restore token.
  4. Reply `{"removed": true, "commands": […]}`. A missing command is not an error (as today).
  5. A store failure gives `invalid_request "The shell allow list could not be saved"` (as today).

#### 6.2.5 `RuleMaintenance` (in `manage_rules.py`)

```python
class RuleMaintenance:
    FLUSH_EVERY_S = 30.0
    SWEEP_EVERY_S = 6 * 3600.0
    def __init__(self, rules: RuleUseCases, clock: Clock,
                 sleep: Callable[[float], Awaitable[None]] = asyncio.sleep) -> None: ...
    async def startup(self) -> None: ...   # expire_now(); records the sweep time
    async def run(self) -> None: ...       # forever: sleep 30 s; flush; sweep when 6 h have passed
    async def shutdown(self) -> None: ...  # flush_uses_now() (best effort)
```

#### 6.2.6 Computer use in core (`core/handlers/infrastructure.py`)

- The constructor gains `policy_gate: Any = None`.
- `_run_computer_session`, before the `if self._computer_session_active:` busy check (so before the
  slot is claimed): if
  `self._policy_gate is not None and self._policy_gate.level_for(("computer.app",)) == "never"`,
  return `_computer_refused(…, "The owner turned off “Start using an app” in Settings › Tool Permissions")`.
  This is defence in depth for the `computer.start` entry. The orchestrator path has already been
  refused by the gate.
- `LiveSession(...)` (line 1181) gains
  `permission_levels=self._policy_gate.level_for if self._policy_gate is not None else None`.

### 6.3 Adapters (Ring 2)

#### 6.3.1 `agent_host/adapters/storage/permission_store.py` (new)

`SealedPermissionLevelStore(path: Path, key: bytes)` implements `PermissionLevelStore` over
`SealedDocument(path, key, b"permissions:v1", 65_536)`. Its path is
`config.memory_root.parent / "permissions.bin"`.

| Field | Type | Constraint |
|---|---|---|
| `schema_version` | int | exactly `1` (not bool) |
| `version` | int | ≥ 1, +1 per successful save |
| `levels` | object | catalogue id → level. Only entries that differ from the default are stored. |

**`load()`**
1. `SealedDocument.load()`.
2. `missing`: `LevelsSnapshot.build(0, "defaults", {})`.
3. `damaged`, or any parse error (not a dict, wrong `schema_version`, bad `version`, `levels` not
   an object of string to level): log a warning and return
   `LevelsSnapshot.build(0, "damaged", safe_mode_levels())`.
4. `ok`, entry by entry:
   - unknown id: dropped, `report.dropped += 1`;
   - not `settable`: ignored;
   - looser than `max_level`: clamped to `max_level`, `report.clamped += (id,)`.

   `missing` with a `permissions.bin.damaged-*` sibling newer than the last successful save
   (written by `mark_damaged`) is treated as `damaged` (safe mode), not defaults (A-6).

   Then `LevelsSnapshot.build(version, "ok", parsed)`.
5. The adapter keeps `self._version` and exposes `last_report: LoadReport(clamped: tuple[str, ...], dropped: int)`
   for the composition root's startup audit.

**`save(levels, expected_version)`**, under a `threading.Lock`:
1. `expected_version != self._version` raises `version_conflict`.
2. Write
   `{"schema_version": 1, "version": self._version + 1, "levels": {id: lvl for settable ids if lvl != default}}`.
   A level looser than max raises `ValueError` (a programming error).
3. `SealedDocument.save` failing (`AdapterError`) raises `store_unavailable`.
4. `self._version += 1` and return the `"ok"` snapshot.

In safe mode `self._version == 0`, and the first save writes every safe-mode level that differs
from its default **explicitly**. The owner never silently drops from safe mode to a looser
default.

`mark_damaged()`: `os.replace(permissions.bin, permissions.bin.damaged-<wall_ms>)` inside the
0700 directory (no free space needed); a failure is logged CRITICAL.

`ReadOnlyDefaultLevels` (same file) is used when there's no `purpose_key`: `load()` returns
defaults and `save()` raises `store_unavailable`.

#### 6.3.2 `agent_host/adapters/policy_actions.py` (new), `PluginActionClassifier`

```python
class PluginActionClassifier:
    def register(self, tool: str, rule: Callable[[Mapping[str, Any]], ActionMatch], *,
                 reachable: tuple[str, ...]) -> None: ...
    def exempt(self, tool: str, *, reason: str) -> None: ...
    def classify(self, tool: str, arguments: Mapping[str, Any]) -> ActionMatch: ...
    def reachable_actions(self, tool: str) -> tuple[str, ...]: ...
    def governed(self) -> Mapping[str, tuple[str, ...]]: ...   # for the coverage test
    def exemptions(self) -> Mapping[str, str]: ...
```

- `classify` returns `ActionMatch()` for an exempt tool and raises `ValueError` for an
  unregistered one.
- A rule that returns an id outside `reachable` raises `ValueError`. The gate turns it into a
  refusal.

**Mapping** (the exact rules; `q(x)` is `card_quote(x)`):

| Tool | `action` / argument | `action_ids` (specific first) | `own_card` | Card `detail` |
|---|---|---|---|---|
| `files` | `find` | `files.read` | no | `Search your files for {q(query)}` |
| `files` | `read` | `files.read` | no | `Read {q(path)}` |
| `files` | `info` | `files.read` | no | `Look at {q(path)}` |
| `files` | `propose` | `files.read` | no | `Look through your files to plan {n} change(s)` (n = `len(ops)`) |
| `files` | `create_folder` | `files.change` | no | `Create the folder {q(path)}` |
| `files` | `rename` | `files.change` | no | `Rename {q(path)} to {q(new_name)}` |
| `files` | `copy` | `files.change` | no | `Copy {q(path)} to {q(to)}` |
| `files` | `undo` | `files.change` | no | `Undo an earlier file change` |
| `files` | `apply` | `files.trash`, `files.change` when the plan has a `delete` op or `overwrite_policy: "overwrite"` (`FileChanges.plan_moves_to_trash(plan_id)`, a new locked read-only method; an unknown plan id gives `False`, and apply then fails on its own); otherwise `files.change` | **yes** | – |
| `manage_notes` | `create` | `notes.make` | no | `Create a note titled {q(title)}`, or `Create a note` |
| `manage_notes` | `update` | `notes.make` | no | `Edit the note {q(note_id)}` |
| `manage_notes` | `reorder` | `notes.make` | no | `Reorder {n} notes` (n = `len(note_ids_in_order)`) |
| `manage_notes` | `delete` | `notes.del` | no | `Delete the note {q(note_id)}` |
| `browse_web` | `url` and/or `urls` | `web.open` (+ `web.search` if `search_query` too) | no | `Open {q(url)}`; `Open {n} web pages: {q(u1)}, {q(u2)}, {q(u3)}` plus ` and {k} more` |
| `browse_web` | `search_query` only | `web.search` | no | `Search the web for {q(search_query)}` |
| `browse_web` | `compliance_action` only | `()`: exempt (local cache maintenance, no network) | – | – |
| `shell` | `run` | `shell.in` (the plugin checks the full set, §6.3.3) | **yes** | – |
| `shell` | `jobs`, `stop` | `()`: exempt (lists this chat's jobs; stops one, a tightening) | – | – |
| `computer_use` | any | `computer.app` | **yes** | – |
| `read_screen` | – | exempt: one owner-visible capture, not in the catalogue, unchanged | – | – |
| `grant_folder_access` | – | exempt: iOS-only, proxied to the device (P4-D5) | – | – |

Each rule is a method on its plugin so the knowledge stays with the tool:
- `FilesPlugin.policy_actions(self, arguments)` (an instance method: `apply` needs the plan
  store);
- `ManageNotesPlugin.policy_actions(arguments)`, `BrowseWebPlugin.policy_actions(arguments)`,
  `ShellPlugin.policy_actions(arguments)` and `ComputerUsePlugin.policy_actions(arguments)`
  (`@staticmethod`).

`reachable` per tool:

| Tool | Reachable actions |
|---|---|
| `files` | `files.read`, `files.change`, `files.trash` |
| `manage_notes` | `notes.make`, `notes.del` |
| `browse_web` | `web.search`, `web.open` |
| `shell` | `shell.in`, `shell.out`, `shell.net`, `shell.sudo` |
| `computer_use` | `computer.app` |

`files.perm`, `web.dl`, `computer.type`, `computer.buy`, `system.set` and `system.kc` are reached
only inside the computer-use session (§6.3.6) or never.

#### 6.3.3 Shell plugin (`agent_host/adapters/tools/shell/plugin.py`)

1. **Line 45.** Import `normalize_shell_target as _normalize` from `contracts.types.rules`.
   `allow_store.py` stays untouched as the v1 format reference.
2. **`configure`.** Rename `allow_store` to `rule_store: RuleStore | None`.
3. **Static `policy_actions(arguments)`** (§6.3.2).
4. **New `_policy_ids(assessment, plan) -> tuple[str, ...]`.** Ids in this order:
   - `"shell.sudo"` if `assessment.sudo`;
   - `"shell.out"` if `assessment.outside_writes or plan.extra_write_paths` (any write grant
     beyond the default sandbox, including protected `.git` paths);
   - `"shell.net"` if `assessment.network or plan.git_network`;
   - always `"shell.in"` (P4-D1).
5. **In `_run`**, after the `_plan` refusal (line 357) and before the Plan Mode block (line 358):

   ```python
   ids = self._policy_ids(assessment, plan)
   level = ctx.policy_level(ids) if ctx.policy_level is not None else "askFirst"
   if level == "never":
       self._audit_decision(ctx, command, assessment, "policy_never", plan, action_ids=ids)
       label = CATALOGUE_BY_ID[next(i for i in ids if ctx.policy_level((i,)) == "never")].label
       return _failure(NEVER_TEXT.format(label=label))   # NEVER_TEXT, CATALOGUE_BY_ID: contracts
   ```

   Under `askFirst`, today's behaviour stands unchanged: card-free read-only commands run, an
   allow-store hit runs, and everything else is carded. `allow` is unreachable (every shell
   `max_level` is `askFirst`).
6. **`_approve`** (line 510) returns `(decision, carded, rule_id)`:
   - The store hit uses `self._rule_store.match(RuleKey("shell", "run", plan.command, "any_folder"), now_ms=wall_ms())`
     under the same conditions as today (`not plan.never_always and timeout_s <= 120`).
   - The card sets:
     - `offers_always = not plan.never_always and self._rule_store is not None and self._rule_store.snapshot().state == "ok"`;
     - `rule = RuleKey("shell", "run", plan.command, "any_folder") if offers_always else None`;
     - `action_id = ids[0]`.
7. **After the decision is audited** (line 368): if the decision is `allow_store` and the audit
   succeeded, call `self._rule_store.record_use(rule_id, at_ms=wall_ms())`. **Delete** the
   `allow_store.add` block (lines 375-379). The port now creates the rule (P4-D15).
8. **`_audit_decision`** gains `action_ids` (a list) and `rule_id` (str or None). Decision
   vocabulary: + `policy_never`.

`wall_ms` is `lambda: int(time.time() * 1000)` by default. Tests inject it through
`configure(wall_ms=…)`.

A rule whose command now classifies differently:
- `never_always` (sudo, outside writes, `open`, a writable program, background) is recomputed on
  every run, so the rule is not consulted and the command is carded;
- a `never` on any id it now matches refuses it before the store is read.

The rule stays listed. That is test `test_rule_inert_when_reclassified`.

#### 6.3.4 `IPCApprovalPort` (`agent_host/adapters/ipc_approval.py`)

- The constructor gains `record_rule: RuleRecorder | None = None`.
- The card fields gain `"action_id": approval.action_id` when it is set (P1 strips host keys from
  model-authored arguments; make sure `action_id` is in P1's `_without_host_keys` set).
- In `_ask`, at P1's hook **8a**: after `_decide` (step 6), after the `approval_resolved` audit
  (step 8), and before the sink and the emit (steps 9–10). Recording after the audit means a
  failed audit (which turns `always` into `deny`) never leaves a rule behind:

```python
if outcome.decision == "always" and approval.rule is not None and self._record_rule is not None:
    try:
        rule_id = await self._record_rule(approval.rule)
    except Exception as exc:          # the run stays approved; only "always" is lost
        logger.warning("always-allow rule not saved: %s", exc)
        rule_id = None
    if rule_id is not None:
        outcome = dataclasses.replace(outcome, rule_id=rule_id)   # P1's reserved field
# P1 step 9 (sink) and step 10 (emit) then carry rule_id in approval.resolved.
```

#### 6.3.5 `agent_host/adapters/storage/rule_store.py` (new), `SealedRuleStore`

```python
class SealedRuleStore:
    MAX_BYTES = 4_000_000
    MAX_IMPORTED = 10_000
    def __init__(self, path: Path, key: bytes, *, v1_path: Path, v1_key: bytes | None) -> None: ...
    def open(self, *, now_ms: int) -> OpenReport: ...   # load, recover, migrate; call once
    # RuleStore methods (§6.1.4)
```

`OpenReport(migrated: int, merged: int, recovered: bool, v1_unreadable: bool, state: RulesState)`.

- **Path:** `config.memory_root.parent / "rules.bin"`.
- **Key:** `purpose_key("rules")`.
- **AAD:** `b"rules:v2"`.
- **v1:** `config.memory_root.parent / "shell" / "allow.bin"`, read with `shell_allow_key()` and
  AAD `b"shell-allow:v1"` through a second `SealedDocument` (byte-compatible with
  `ExactCommandAllowStore`, proven by `test_migrates_a_file_written_by_the_v1_store`).

Document (`schema_version: 2`):

| Field | Type | Constraint |
|---|---|---|
| `schema_version` | int | exactly `2` |
| `version` | int | ≥ 1, +1 per mutation (not per use flush) |
| `records` | array | ≤ 2,000 objects (below). Unique `rule_id`; unique `(tool, verb, target, scope)`. |
| `v1_imported` | array of str | SHA-256 hex of every v1 command ever imported (≤ 10,000, oldest dropped) |

Record:

| Field | Type | Constraint |
|---|---|---|
| `rule_id` | str | `rule-<uuid4>` (`is_rule_id`) |
| `tool` | str | `shell` |
| `verb` | str | `run` |
| `target` | str | exact command, normalised, 1–8,000 chars |
| `scope` | str | `any_folder` |
| `origin` | str | `card` \| `migrated` |
| `origin_task_id` | str \| null | P2 `task-…` or null |
| `created_at_ms` | int | ≥ 0 (migration time for migrated rules) |
| `uses` | int | ≥ 0 |
| `last_used_ms` | int \| null | |
| `remove_if_unused` | str | `never` \| `days30` \| `days90` |

Any violation means the whole document is damaged.

**`open(now_ms)`**: atomic, and the v1 file is kept until v2 is verified.

1. Load v2. If it is damaged (or fails to parse):
   - `os.replace(rules.bin, rules.bin.damaged-<now_ms>)` inside the private directory. This
     renames a symlink itself, never its target.
   - On success: `recovered = True`, `recovered_at_ms = now_ms`, and v2 is treated as missing.
   - On `OSError`: `state = "damaged"` (no matches, mutations raise `store_unavailable`). Return.
2. `records = parsed v2 or []`, `imported = set(v2.v1_imported or [])`, `version = v2.version or 0`.
3. If `v1_key` is set and `os.path.lexists(v1_path)`, load v1:
   - **damaged** (unreadable, wrong owner or mode, symlink, malformed): log it, set
     `v1_unreadable = True`, and **leave the file in place** (an older backend would read it as
     empty too). Skip to step 6.
   - **ok:** `commands` is a list of normalised non-empty strings (`version == 1`).
4. `new = [c for c in dict.fromkeys(commands) if sha256(c) not in imported and no shell record has target c]`.
   Each becomes `AlwaysAllowRule(new_rule_id(), "shell", "run", c, "any_folder", origin="migrated", origin_task_id=None, created_at_ms=now_ms, uses=0, last_used_ms=None, remove_if_unused="never")`.
   Stop at `MAX_RULES`; log any overflow.
5. If `new` is non-empty or v2 was missing:
   1. Save `{schema_version: 2, version: version + 1, records: records + new, v1_imported: imported ∪ {sha256(c) for c in commands}}`.
   2. **Verify:** re-load v2. It must be `ok` and parse to exactly the records just written
      (`rule_id`, target). Otherwise raise `MigrationError`: the v1 file is kept, `state = "damaged"`
      for this run, and the next start retries.
   3. `os.unlink(v1_path)` through the parent directory fd, then `fsync` the directory. If the
      unlink fails, log it. The next start sees the commands in `v1_imported` and never re-adds
      them (P4-D12).
6. Set `state = "ok"`. Keep the records in memory. Remember the file identity
   `(st_dev, st_ino, st_size, st_mtime_ns)` from `os.stat(path, follow_symlinks=False)`.

| Crash at | Next start sees | Result |
|---|---|---|
| before step 5.1 | v2 missing or old, v1 intact | migrates again |
| after 5.1, before 5.3 | v2 ok (with the imports), v1 intact | step 4 finds nothing new; unlinks v1 |
| after the unlink, before the dir fsync | v1 may reappear | same as the row above |
| an older backend recreated v1 (downgrade) | v2 ok, v1 with new commands | only commands never imported are added |

**`match(key, now_ms)`** (P4-D17), under the lock:
1. `os.stat(path, follow_symlinks=False)`. A different identity (or missing) means reload:
   - missing: empty, state `ok`;
   - damaged: state `damaged`, no matches.
2. If `state != "ok"`, return `None`.
3. `rule = by_key.get(key)`. If it is `None` or `rule.is_expired(now_ms)` (pending uses merged),
   return `None` (fail closed between sweeps). Otherwise return it.

**`record_use(rule_id, at_ms)`** adds `+1` and `max(at_ms)` into `_pending[rule_id]`.
**`flush_uses()`** merges `_pending` into the records and saves with the **same** `version`.
- On `AdapterError`: keep `_pending` and return `False`.
- With nothing pending: return `False`.

**Mutations** (`add`, `update_expiry`, `remove`, `expire`):
1. Reload if the file changed.
2. `state == "damaged"` raises `store_unavailable`.
3. `expected_version` mismatch raises `version_conflict`.
4. Check the operation:
   - `add`: the same key or `rule_id` raises `superseded`; `MAX_RULES` raises `cap`;
   - `update_expiry` and `remove`: a missing rule raises `not_found`.
5. Merge `_pending` into the affected record (and drop the pending entry on `remove`).
6. Save with `version + 1`. `AdapterError`:
   - `add` and a longer `update_expiry` raise `store_unavailable` (nothing changes);
   - `remove`, a shorter `update_expiry` and `expire` (narrowings, A-6) apply in memory, move
     `rules.bin` aside (`rules.bin.damaged-<ms>`; the next start loads an empty store, the
     tightest) and return the snapshot with `unsaved=True`.
7. Update the identity and return the new snapshot.

`expire` with nothing expired returns `((), snapshot)` without saving.

#### 6.3.6 Computer use (`agent_host/computer_use/`): stdlib and contracts only

**`agent_host/computer_use/policy_actions.py`** (new):

```python
from agent_host.computer_use.actions import BACKEND_ONLY_ACTIONS, PlannedAction
from agent_host.computer_use.guard import GuardCategory, GuardVerdict

_EXEMPT = frozenset({"wait", "read_text"}) | BACKEND_ONLY_ACTIONS
_CATEGORY_ACTIONS = {
    GuardCategory.PURCHASE: "computer.buy",
    GuardCategory.SETTINGS: "system.set",
    GuardCategory.PERMISSION: "system.set",
    GuardCategory.CREDENTIAL: "system.kc",
}

def policy_action_ids(action: PlannedAction, verdict: GuardVerdict | None) -> tuple[str, ...]:
    """Catalogue actions one act performs, most specific first (P4-D1, P4-D6)."""
    if action.name in _EXEMPT:
        return ()
    ids: list[str] = []
    if verdict is not None and verdict.category in _CATEGORY_ACTIONS:
        ids.append(_CATEGORY_ACTIONS[verdict.category])
    if action.name == "run_shell":
        rights = action.args.get("rights") or {}
        if rights.get("extra_write_paths") or rights.get("git_argv"):
            ids.append("shell.out")
        if rights.get("network"):
            ids.append("shell.net")
        ids.append("shell.in")
    ids.append("computer.type")
    return tuple(dict.fromkeys(ids))
```

**`guard.py`**
1. Add `OWNER_POLICY = "owner_policy"` to `GuardCategory`, after `UNKNOWN`.
   - It is **not** in `NO_TASK_SCOPE`, `OWNER_AUTH_CATEGORIES` or `_SEVERITY`: classification
     never produces it.
2. Add `_WHY[GuardCategory.OWNER_POLICY] = "You chose Ask First for clicking and typing in Settings › Tool Permissions"`.
3. Add a new method:

   ```python
   def policy_verdict(self, action: PlannedAction, state: ScreenState) -> GuardVerdict:
       """P4-D7: the owner_policy card for an act that has no guard category."""
       c = _Classifier(action, state)
       scope = c.host or state.bundle_id
       element_key, _named = c._target_key(GuardCategory.OWNER_POLICY)
       return GuardVerdict(
           category=GuardCategory.OWNER_POLICY,
           what=c._what(GuardCategory.OWNER_POLICY),
           why=_WHY[GuardCategory.OWNER_POLICY],
           target_key=f"owner_policy|{scope}|*",
           allow_for_task_permitted=bool(scope),
           frame=c._frame(GuardCategory.OWNER_POLICY),
           full_what=c._what(GuardCategory.OWNER_POLICY, full=True),
           deny_key=element_key,
           element_key=c._named_identity(GuardCategory.OWNER_POLICY),
       )
   ```

   `_what_base` also gains display text for `scroll` (`Scroll{where}`), `select_text`
   (`Select text in {describe}{where}`) and `focus_window` (`Switch windows{where}`), so an
   `owner_policy` card never shows a bare action name.
4. **`record`.** For `OWNER_POLICY` the denial keys are `(deny_key, element_key, *landing_keys)`,
   never the app-wide `target_key`. `task` still adds `target_key`, so one "Allow for this task"
   covers the app and a denial covers only that element.

**`live_session.py`**
1. `LiveSession.__init__` gains the keyword `permission_levels: PolicyLookup | None = None`
   (`None` means `"allow"`), imported from `agent_host.contracts.types.permissions`. Don't name
   it `policy`: the positional `policy: SessionPolicy` already exists.
2. New helper `_permission_level(action, verdict) -> PermissionLevel`:
   `self._permission_levels(policy_action_ids(action, verdict))` when `self._permission_levels`
   and ids are set, otherwise `"allow"`.
3. **`_attempt`**, after the scope check (line 1606) and before the sticky-denial check:

   ```python
   level = self._permission_level(action, verdict)
   if level == "never":
       self._refuse_by_policy(action, verdict)   # note, audit, emit skipped, _count_refused()
       return None
   policy_verdict = (self._guard.policy_verdict(action, state)
                     if verdict is None and level == "askFirst" else None)
   ```

   - The sticky-denial check and the decision use `shown = verdict or policy_verdict`.
     `permission.preapproved` (the task scope) applies **only** to a guard verdict, never to
     `owner_policy`.
   - Not "once" or "task": the same refusal path as today.
   - `_execute(..., guarded=shown is not None, category=shown.category.value if shown else None)`,
     so an `owner_policy` act is never retried (line 2175).
4. **`_refuse_by_policy`.**
   - History note: `Not done: the owner turned off “{label}” in Settings › Tool Permissions. Don't try it again; finish what you can without it or use ask_user.`
     The label is from `CATALOGUE_BY_ID` (the first id whose level is `never`).
   - Audit `{"type": "computer_policy", "step", "action": action.name, "action_ids": [...], "level": "never"}`,
     with no text.
5. **`_precheck(action, state, verdict, level)`** gains `level`. Each fresh check also requires
   `self._permission_level(targeted, fresh_verdict) == level`, and the `_NOT_SCREEN_RESOLVED` path does the
   same. If the level changed, the act is stale: nothing is done and the model re-plans (the
   "`computer.type` changed mid-session" edge).
6. **Routines** (line 1239): a step whose `_permission_level(action, None) != "allow"` stops the routine
   ("approval boundary"), like a guarded step.
7. **The radio-button retry** (line 2175) runs only if `_permission_level(action, None) == "allow"`
   immediately before it.
8. **Owner-requested undo** (`_undo`, line 2712) is not gated (P4-D6).

**`live_ipc.py`**: no change. `owner_auth` is computed from `OWNER_AUTH_CATEGORIES`, which gives
`false` for `owner_policy`; `buttons` come from `GuardVerdict.buttons`.

### 6.4 Composition

`agent_host/composition.py` gains `PermissionWiring` and `build_permission_wiring`:

```python
@dataclass
class PermissionWiring:
    gate: Any                       # PolicyGate
    level_store: Any                # SealedPermissionLevelStore | ReadOnlyDefaultLevels
    classifier: Any                 # PluginActionClassifier
    permissions: Any                # PermissionUseCases
    rule_store: Any | None          # SealedRuleStore (None without a key: no rules, fail closed)
    rules: Any | None               # RuleUseCases
    maintenance: Any | None         # RuleMaintenance
    _task: asyncio.Task[None] | None = None

    def register(self, server: Any) -> None:
        server.register_handler("permissions.list", self.permissions.handle_list)
        server.register_handler("permissions.set", self.permissions.handle_set)
        server.register_handler("permissions.reset", self.permissions.handle_reset)
        if self.rules is not None:
            server.register_handler("rules.list", self.rules.handle_list)
            server.register_handler("rules.update", self.rules.handle_update)
            server.register_handler("rules.remove", self.rules.handle_remove)
            server.register_handler("rules.restore", self.rules.handle_restore)
        legacy = self.rules
        server.register_handler("shell.allow_list", legacy.handle_shell_allow_list
                                if legacy else _empty_allow_list)
        server.register_handler("shell.allow_remove", legacy.handle_shell_allow_remove
                                if legacy else _no_allow_store)

    async def startup(self) -> None: ...        # maintenance.startup()
    def start_maintenance(self) -> None: ...    # self._task = asyncio.create_task(maintenance.run())
    async def shutdown(self) -> None: ...       # cancel the task, then maintenance.shutdown()


def build_permission_wiring(
    config: Config, memory_manager: Any, audit_logger: Any, ipc_bridge: Any,
    tool_executor: Any, async_plugins: dict[str, Any], *,
    owner_auth: Any, clock: Any,
    task_titles: Callable[[str], str | None] | None = None,   # P2's TaskJournal.task_title
) -> PermissionWiring: ...
```

`_empty_allow_list(request, client)` replies `{"commands": []}` and `_no_allow_store(request, client)`
replies `ErrorMessage.invalid_request(id, "The shell allow list is not available")`. Both are
module-level handlers in `composition.py` and keep today's no-key behaviour (`ipc_handlers.py:61,73-76`).

`build_permission_wiring` steps:
1. `store = memory_manager.store` and `purpose = getattr(store, "purpose_key", None)`.
2. Build the levels store: `SealedPermissionLevelStore(config.memory_root.parent / "permissions.bin", purpose("permissions"))`,
   or `ReadOnlyDefaultLevels()` if `purpose` isn't callable.
3. `initial = level_store.load()`. Audit:
   - `permissions_store_loaded {state, version, clamped, dropped}`;
   - `permissions_store_damaged {}` if damaged.
4. Build the classifier:
   1. Register `files` (`tool_executor.get("files").policy_actions`), `manage_notes`,
      `browse_web`, `shell` and `computer_use` with their `reachable` tuples.
   2. Exempt `read_screen` and `grant_folder_access`.
   3. `request_permission` is not registered: the orchestrator handles it before the gate.
5. `gate = PolicyGate(initial=initial, classifier=classifier, audit=audit_logger)`.
6. `permissions = PermissionUseCases(store=level_store, gate=gate, owner_auth=owner_auth, audit=audit_logger, broadcast=ipc_bridge.broadcast_lifecycle)`.
7. Rules, if `purpose` is callable:
   1. Build `SealedRuleStore(…, v1_path=memory_root.parent/"shell"/"allow.bin", v1_key=store.shell_allow_key())`.
   2. Run `report = rule_store.open(now_ms=clock.wall_ms())`.
   3. Audit `rules_store_opened {state, migrated, merged, recovered, v1_unreadable}`.
   4. Build `RuleUseCases(...)` and `RuleMaintenance(...)`.
8. Return the wiring.

**`build_approval_wiring`** gains a keyword argument `record_rule: Any | None = None`, passed to
`IPCApprovalPort`.

**`register_shell`** changes:
1. It gains a keyword argument `rule_store: Any | None = None`.
2. **Delete** the `ExactCommandAllowStore` construction (lines 177-182).
3. Call `plugin.configure(..., rule_store=rule_store)`.
4. Build `ShellIPCHandlers(client)`; the `allow_store` parameter is removed.
5. **Stop** registering `shell.allow_list` / `shell.allow_remove`. `PermissionWiring.register` now
   owns them.

**`main.py`** edits (about 11 lines; the file stays under the 1,500-line cap):

| Where | Edit |
|---|---|
| before line 514 | `permission_wiring = build_permission_wiring(config, memory_manager, audit_logger, ipc_bridge, tool_executor, _async_plugins, owner_auth=owner_auth, clock=clock, task_titles=tasks.journal.task_title)` (P0's `owner_auth` and `clock`; P2's `tasks`) |
| line 516 | `build_approval_wiring(..., record_rule=permission_wiring.rules.add_from_card if permission_wiring.rules else None)` |
| `PromptOrchestrator(...)` | `policy_gate=permission_wiring.gate` |
| `InfrastructureHandlers(...)` | `policy_gate=permission_wiring.gate` |
| line 809 `register_shell(...)` | `rule_store=permission_wiring.rule_store` |
| after line 832 | `permission_wiring.register(server)` |
| before `await server.start()` | `await permission_wiring.startup()` |
| after `self_check_task = …` | `permission_wiring.start_maintenance()` |
| `finally`, before `await server.stop()` | `await permission_wiring.shutdown()` |

### 6.5 Concurrency and failure modes

| Situation | Behaviour | Test |
|---|---|---|
| A tool call already past the gate when a level tightens | It finishes. The next call reads the new snapshot. | `test_policy_gate.py::test_call_past_the_gate_finishes_next_call_sees_new_level` |
| The level tightens while a **gate** card is open | The re-check after the answer refuses (`refused_after_card`) | `test_policy_gate.py::test_tightening_during_gate_card_wins` |
| The level changes after a task grant | `install` drops the grants and denials for that action; the next call asks again | `test_policy_gate.py::test_level_change_drops_task_answers` |
| Two windows set levels at once | `expected_version` mismatch gives `version_conflict`; one lock serialises the saves | `test_permissions_ipc.py::test_version_conflict` |
| Two windows remove or update the same rule | `version_conflict`, or `not_found` for the second remove | `test_rules_ipc.py::test_concurrent_remove_second_is_not_found` |
| `computer.type` changes mid-session | The next act uses the new level. An act decided before the change is stale at the pre-check and re-planned. | `test_cu_live_policy.py::test_level_change_between_decision_and_act_is_stale` |
| A crash mid-write of `permissions.bin` or `rules.bin` | Atomic `os.replace`. The old file or the new file, never a mix. | `test_permission_store.py::test_failed_save_keeps_old_file`, `test_rule_store.py::test_failed_save_keeps_old_file` |
| A crash during the v1 → v2 migration | See the table in §6.3.5 | `test_rule_store.py::test_crash_before_v2_write_retries`, `::test_crash_after_v2_write_before_unlink` |
| `permissions.bin` damaged, a symlink, mode 0644, wrong owner, or `schema_version: 2` | Safe mode. `store_state: "damaged"`. The first save writes the safe levels explicitly. | `test_permission_store.py::test_damaged_store_is_safe_mode` and parametrised cases |
| `rules.bin` damaged at startup | Renamed aside. Empty store. `recovered_at_ms` is reported. | `test_rule_store.py::test_damaged_v2_is_moved_aside_and_store_restarts_empty` |
| `rules.bin` damaged or deleted at runtime | The next `match` reloads: no matches, and mutations get `store_unavailable` (damaged) or the store is empty (deleted) | `test_rule_store.py::test_runtime_damage_fails_closed` |
| The audit write fails | A loosening (level, longer expiry, restore) is refused (`store_unavailable`). A tightening (level, removal, shorter expiry) applies and saves, and the reply carries `"audit": "store_unavailable"` (A-6). No gate card is shown and no shell command runs without its record. A refusal still refuses. | `test_permissions_ipc.py::test_audit_failure_blocks_loosening`, `::test_audit_failure_still_applies_tightening`, `test_rules_ipc.py::test_audit_failure_still_removes`, `test_policy_gate.py::test_no_card_without_audit` |
| The store write fails on a tightening | Applied in memory; the file is moved aside so the next start is safe mode (levels) or empty (rules); reply `"audit": "store_unavailable"` (A-6) | `test_permissions_ipc.py::test_tighten_save_failure_applies_and_next_start_is_safe_mode`, `test_rule_store.py::test_remove_save_failure_applies_in_memory_and_restarts_empty` |
| The app disconnects with a gate card open | The port denies. The task records a denial (P4-D2). | `test_policy_gate.py::test_disconnect_counts_as_deny_for_task` |
| A restore token after expiry, after use, from another connection, or after a restart | `expired`, `not_found`, `not_owner` (token kept), `not_found` | `test_rules_restore.py::*` |
| A restore after the same rule was re-added via a card | `superseded`; the token is consumed; nothing changes | `test_rules_restore.py::test_restore_after_readd_is_superseded` |
| A gate card times out (P1 deadline) | Treated as deny for the task | `test_policy_gate.py::test_timeout_is_sticky_for_task` |
| A backend restart | Task answers and restore tokens are lost (in memory). Use counts were flushed at shutdown; up to 30 s are lost on a crash. | `test_rule_maintenance.py::test_shutdown_flushes_uses` |
| An old app with a new backend | Gate cards are ordinary T0 cards. `shell.allow_*` works. Unknown broadcast domains are ignored. `owner_policy` cards fail closed to Touch ID. | `test_rules_ipc.py::test_legacy_shell_allow_list_and_remove` |
| A new app with an old backend | Features absent: levels unavailable, legacy rules, no Undo, legacy Edit-in-Settings id | Swift `PermissionStoreTests.liveLevelsUnavailableWithoutFeature` |
| An older backend reads `rules.bin` / `permissions.bin` | It doesn't read them: no levels enforced; no allow list, so every non-read-only command asks (§11) | `test_rule_store.py::test_v1_file_removed_after_verified_migration` |

## 7. Wire contract

Replies are `ResultMessage.create(id, json.dumps(payload))`, the shape the app's
`decodeJSONPayload` reads. Errors are D-24 `ErrorMessage.create(id, code, message, data={"reason": r})`:
- `-32602` for `invalid_params`;
- `-32600` for the other refusals;
- `-32603` is never used deliberately.

Every example below goes into `docs/redesign-protocol.md` as an `<!-- example: <name> -->` block
(D-23), named per P0's rule (`<method>.params` / `<method>.result`, `event.<domain>.<action>`).
WP4.5 and WP4.7 also add the examples the doc test needs that are not shown here:
`permissions.list.params` and `rules.list.params` (`{}`) and `rules.restore.result` (a
`{rule, version}` like `rules.update.result`). Requests show `params`, replies show the decoded `result.content`, and events show the
lifecycle `payload`.

### 7.1 Permissions

**`permissions.list {}`**

The result has `version` (int, 0 until the first save), `store_state` (`defaults` | `ok` |
`damaged`) and `tools[]`. Each tool is `{id, name, detail, actions[]}`; each action is
`{id, tool, label, detail, default_level, level, max_level, high_risk, locked, available}`.
Tools and actions are in catalogue order. `level` is the effective level, which is the safe-mode
level when damaged.

<!-- example: permissions.list.result -->
```json
{"version": 0, "store_state": "defaults", "tools": [
  {"id": "files", "name": "Files", "detail": "Finds, reads, moves, renames and deletes files", "actions": [
    {"id": "files.read", "tool": "files", "label": "Read and search files", "detail": "Only inside your allowed folders", "default_level": "allow", "level": "allow", "max_level": "allow", "high_risk": false, "locked": false, "available": true},
    {"id": "files.change", "tool": "files", "label": "Move, rename and copy", "detail": "Every change can be undone from the receipt", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": false, "locked": false, "available": true},
    {"id": "files.trash", "tool": "files", "label": "Move to Trash", "detail": "Put Back from the receipt or the Trash", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": true, "locked": false, "available": true},
    {"id": "files.perm", "tool": "files", "label": "Delete permanently", "detail": "Skips the Trash and can’t be undone", "default_level": "never", "level": "never", "max_level": "never", "high_risk": true, "locked": true, "available": true}
  ]},
  {"id": "shell", "name": "Shell", "detail": "Runs terminal commands in zsh", "actions": [
    {"id": "shell.in", "tool": "shell", "label": "Commands in allowed folders", "detail": "Read-only commands like ls and git status included", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": false, "locked": false, "available": true},
    {"id": "shell.out", "tool": "shell", "label": "Commands outside allowed folders", "detail": "Anywhere else on this Mac", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": true, "locked": false, "available": true},
    {"id": "shell.net", "tool": "shell", "label": "Commands that use the network", "detail": "curl, git push, brew install and similar", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": false, "locked": false, "available": true},
    {"id": "shell.sudo", "tool": "shell", "label": "Commands with sudo", "detail": "Runs as administrator", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": true, "locked": false, "available": true}
  ]},
  {"id": "computerUse", "name": "Computer Use", "detail": "Operates other apps with its own cursor", "actions": [
    {"id": "computer.app", "tool": "computerUse", "label": "Start using an app", "detail": "Asks once per app in each task", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": false, "locked": false, "available": true},
    {"id": "computer.type", "tool": "computerUse", "label": "Click and type in that app", "detail": "Any key or mouse move from you pauses it", "default_level": "allow", "level": "allow", "max_level": "allow", "high_risk": false, "locked": false, "available": true},
    {"id": "computer.buy", "tool": "computerUse", "label": "Purchases and payments", "detail": "App Store, Apple Pay and checkout pages", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": true, "locked": false, "available": true}
  ]},
  {"id": "notes", "name": "Notes", "detail": "Summaries, guides, flashcards and tables", "actions": [
    {"id": "notes.make", "tool": "notes", "label": "Create and edit notes", "detail": "Stored on this Mac", "default_level": "allow", "level": "allow", "max_level": "allow", "high_risk": false, "locked": false, "available": true},
    {"id": "notes.del", "tool": "notes", "label": "Delete notes", "detail": "", "default_level": "askFirst", "level": "askFirst", "max_level": "allow", "high_risk": false, "locked": false, "available": true}
  ]},
  {"id": "web", "name": "Web", "detail": "Searches and reads web pages", "actions": [
    {"id": "web.search", "tool": "web", "label": "Search the web", "detail": "", "default_level": "allow", "level": "allow", "max_level": "allow", "high_risk": false, "locked": false, "available": true},
    {"id": "web.open", "tool": "web", "label": "Open web pages", "detail": "Read only, no forms", "default_level": "allow", "level": "allow", "max_level": "allow", "high_risk": false, "locked": false, "available": true},
    {"id": "web.dl", "tool": "web", "label": "Download files", "detail": "Saved to ~/Downloads", "default_level": "never", "level": "never", "max_level": "never", "high_risk": false, "locked": false, "available": false}
  ]},
  {"id": "system", "name": "System and Keychain", "detail": "System Settings and saved passwords", "actions": [
    {"id": "system.set", "tool": "system", "label": "Change System Settings", "detail": "Privacy, network and login items", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": true, "locked": false, "available": true},
    {"id": "system.kc", "tool": "system", "label": "Read passwords and tokens", "detail": "From your login keychain", "default_level": "askFirst", "level": "askFirst", "max_level": "askFirst", "high_risk": true, "locked": false, "available": true}
  ]}
]}
```

The doc test asserts this example equals `PermissionUseCases.list_payload(LevelsSnapshot.build(0, "defaults", {}))`.

**`permissions.set`**

| Param | Type | Required | Meaning |
|---|---|---|---|
| `action_id` | str | yes | catalogue id |
| `level` | `allow` \| `askFirst` \| `never` | yes | |
| `owner_authenticated` | claim | only when loosening | passed to X-4 untouched |
| `expected_version` | int | no | from the last `list` |

The result is `{action, version}`.

<!-- example: permissions.set.params -->
```json
{"action_id": "files.read", "level": "never", "expected_version": 0}
```

<!-- example: permissions.set.result -->
```json
{"action": {"id": "files.read", "tool": "files", "label": "Read and search files", "detail": "Only inside your allowed folders", "default_level": "allow", "level": "never", "max_level": "allow", "high_risk": false, "locked": false, "available": true}, "version": 1}
```

<!-- example: permissions.set.params.loosen -->
```json
{"action_id": "files.read", "level": "allow", "owner_authenticated": true, "expected_version": 1}
```

| Error reason | When |
|---|---|
| `invalid_params` | `action_id` not a string of ≤ 64 characters, bad `level`, bad `expected_version` |
| `not_found` | unknown `action_id` |
| `locked` | `files.perm` or `web.dl` |
| `above_floor` | `level` looser than `max_level` |
| `owner_auth_required` / `owner_auth_invalid` | loosening without a valid claim |
| `version_conflict` | `expected_version` is stale |
| `store_unavailable` | the audit or the save failed |

Setting the current level is idempotent: it returns the record and changes, audits and broadcasts
nothing.

<!-- example: error.above_floor -->
```json
{"code": -32600, "message": "That level is looser than AI Agent allows for this action.", "data": {"reason": "above_floor"}}
```

**`permissions.reset`**

Params: `tool_id` (one of the six), `owner_authenticated` (when any action loosens) and
`expected_version`. The result is `{tool: {id, name, detail, actions[]}, version}`. The errors are
those of `set` minus `locked` and `above_floor`, with `not_found` for an unknown tool id. A tool
already at its defaults is idempotent.

<!-- example: permissions.reset.params -->
```json
{"tool_id": "notes", "owner_authenticated": true, "expected_version": 3}
```

<!-- example: permissions.reset.result -->
```json
{"tool": {"id": "notes", "name": "Notes", "detail": "Summaries, guides, flashcards and tables", "actions": [
  {"id": "notes.make", "tool": "notes", "label": "Create and edit notes", "detail": "Stored on this Mac", "default_level": "allow", "level": "allow", "max_level": "allow", "high_risk": false, "locked": false, "available": true},
  {"id": "notes.del", "tool": "notes", "label": "Delete notes", "detail": "", "default_level": "askFirst", "level": "askFirst", "max_level": "allow", "high_risk": false, "locked": false, "available": true}
]}, "version": 4}
```

**Broadcast `permissions.changed`** (domain `permissions`, action `changed`, global `seq`)

`{version, action_ids[]}`, sent after every successful `set` or `reset` that changed something.
It is sent after the reply (the reply comes first, so the window that made the change never
reloads twice). Apps reload with `permissions.list`.

<!-- example: event.permissions.changed -->
```json
{"version": 1, "action_ids": ["files.read"]}
```

### 7.2 Rules

**The `Rule` object**

| Field | Type | Meaning |
|---|---|---|
| `rule_id` | str | `rule-<uuid4>` |
| `tool` | `shell` | Swift `Tool` raw value |
| `verb` / `verb_label` | `run` / `"Run"` | |
| `target` | str | the exact command |
| `scope` / `scope_label` | `any_folder` / `"in any folder"` | |
| `origin` | `card` \| `migrated` | |
| `origin_task_id` | str \| null | |
| `origin_title` | str \| null | the owner's task title from P2 receipts (≤ 120 chars, cleaned); null when purged or unknown |
| `created_at_ms` | int | |
| `uses` | int | auto-approvals |
| `last_used_ms` | int \| null | |
| `remove_if_unused` | `never` \| `days30` \| `days90` | |
| `expires_at_ms` | int \| null | null for `never` |
| `stale` | bool | unused (or never used) for ≥ 30 days |

**`rules.list {}`** returns `{version, store_state: "ok" | "damaged", recovered_at_ms, rules[]}`,
oldest first.

<!-- example: rules.list.result -->
```json
{"version": 4, "store_state": "ok", "recovered_at_ms": null, "rules": [
  {"rule_id": "rule-9f91ce57-7e6f-48ff-9f84-7e4851582a7d", "tool": "shell", "verb": "run", "verb_label": "Run", "target": "git status --short", "scope": "any_folder", "scope_label": "in any folder", "origin": "card", "origin_task_id": "task-3b1f9c0e7a2d4e6f8a1b2c3d4e5f6a7b", "origin_title": "Push the settings fix", "created_at_ms": 1760860800000, "uses": 14, "last_used_ms": 1761210120000, "remove_if_unused": "never", "expires_at_ms": null, "stale": false},
  {"rule_id": "rule-0b9c2f7e-4a1d-4c3e-9f5a-1d2e3f4a5b6c", "tool": "shell", "verb": "run", "verb_label": "Run", "target": "swift test", "scope": "any_folder", "scope_label": "in any folder", "origin": "migrated", "origin_task_id": null, "origin_title": null, "created_at_ms": 1761220000000, "uses": 0, "last_used_ms": null, "remove_if_unused": "days90", "expires_at_ms": 1768996000000, "stale": false}
]}
```

**`rules.update`**

Params:
- `rule_id`;
- `remove_if_unused`;
- `owner_authenticated` (only when the new window is longer, P4-D11);
- `expected_version`.

Any of `tool`, `verb`, `target`, `scope`, `command`, `origin`, `rule`, `record`, `uses`,
`created_at_ms` or `last_used_ms` gives `invalid_params`. The result is `{rule, version}`.

<!-- example: rules.update.params -->
```json
{"rule_id": "rule-9f91ce57-7e6f-48ff-9f84-7e4851582a7d", "remove_if_unused": "days30", "expected_version": 4}
```

<!-- example: rules.update.result -->
```json
{"rule": {"rule_id": "rule-9f91ce57-7e6f-48ff-9f84-7e4851582a7d", "tool": "shell", "verb": "run", "verb_label": "Run", "target": "git status --short", "scope": "any_folder", "scope_label": "in any folder", "origin": "card", "origin_task_id": "task-3b1f9c0e7a2d4e6f8a1b2c3d4e5f6a7b", "origin_title": "Push the settings fix", "created_at_ms": 1760860800000, "uses": 14, "last_used_ms": 1761210120000, "remove_if_unused": "days30", "expires_at_ms": 1763802120000, "stale": false}, "version": 5}
```

**`rules.remove`**

Params: `rule_id` and `expected_version`. The result is
`{removed: true, rule_id, restore_token, restore_until_ms, version}`.

<!-- example: rules.remove.params -->
```json
{"rule_id": "rule-9f91ce57-7e6f-48ff-9f84-7e4851582a7d", "expected_version": 5}
```

<!-- example: rules.remove.result -->
```json
{"removed": true, "rule_id": "rule-9f91ce57-7e6f-48ff-9f84-7e4851582a7d", "restore_token": "5z1RBKoPQUK_l94vlZFOkg", "restore_until_ms": 1761223355000, "version": 6}
```

**`rules.restore`**

Params: `restore_token` and `owner_authenticated` (required, P4-D10); nothing else. The result is
`{rule, version}`, the exact removed record.

<!-- example: rules.restore.params -->
```json
{"restore_token": "5z1RBKoPQUK_l94vlZFOkg", "owner_authenticated": true}
```

| Method | Errors |
|---|---|
| `rules.update` | `invalid_params`, `not_found`, `owner_auth_required` / `owner_auth_invalid` (longer window), `version_conflict`, `store_unavailable` |
| `rules.remove` | `invalid_params`, `not_found`, `version_conflict`, `store_unavailable` |
| `rules.restore` | `invalid_params`, `not_found` (unknown, used or lost), `not_owner` (another connection), `expired` (> 30 s), `owner_auth_required` / `owner_auth_invalid`, `superseded` (same rule present again), `cap`, `store_unavailable` |
| `rules.list` | none (a damaged store lists `[]` with `store_state: "damaged"`) |

Idempotency:
- `update` to the same expiry returns the rule unchanged.
- A second `remove` is `not_found`.
- A second `restore` with the same token is `not_found`.

**Broadcast `rules.changed`** (domain `rules`, global `seq`)

`{version, change, rule_ids[]}`. `change` is one of `added`, `removed`, `updated`, `restored`,
`expired` or `used` (`used` carries `rule_ids: []` and the unchanged `version`).

<!-- example: event.rules.changed -->
```json
{"version": 6, "change": "removed", "rule_ids": ["rule-9f91ce57-7e6f-48ff-9f84-7e4851582a7d"]}
```

### 7.3 Legacy shell allow list

`shell.allow_list` / `shell.allow_remove` keep their wire exactly (`docs/shell-protocol.md` §3.5)
and now read and write the v2 store's shell rules. `allow_remove` gives no restore token.

Edit `docs/shell-protocol.md`:
- §3.5: add "backed by rules v2 (`rules.*`, `docs/redesign-protocol.md`) since P4";
- §5: an "Always allow" answer creates a v2 rule and `approval.resolved` carries its `rule_id`;
- §6: the `never` refusal text;
- §7: the decision `policy_never` and the fields `action_ids` and `rule_id`.

### 7.4 Request-scoped additions

- **`approval.resolved`** (P1's event) carries `rule_id` (str; P1 reserves the field), present
  only when `decision` is `always` and a rule was saved or already existed. Every other field is
  P1's (`approval_id`, `decision`, `via`, `at_ms`), plus `task_id` and `task_seq` from P2's
  `TaskJournal.emit`:

  <!-- example: event.approval.resolved.always_rule -->
  ```json
  {"approval_id": "approval-6f1c2a9e-0d3b-4c5a-8e7f-1a2b3c4d5e6f", "decision": "always", "via": "card", "at_ms": 1761223325000, "rule_id": "rule-9f91ce57-7e6f-48ff-9f84-7e4851582a7d", "task_id": "task-3b1f9c0e7a2d4e6f8a1b2c3d4e5f6a7b", "task_seq": 4}
  ```
- **T0 card** `tool_call.arguments` gains `action_id` on gate cards and shell cards (display
  only). It is stripped from model-authored arguments by P1's `_without_host_keys`.
- **Gate card shape** (a T0 card raised by the gate):
  - `tool` is the model tool name;
  - `title` is the catalogue label;
  - `detail` is the §6.3.2 template;
  - `reasons` are "You chose Ask First for “…” in Settings › Tool Permissions";
  - `risk` is `low` (high for a high-risk action);
  - `offers_always: false`.

### 7.5 Computer-use protocol: `owner_policy`

Edit `docs/computer-use-live-protocol.md` (the CLAUDE.md rule: keep the fixtures and doc tests in
sync):
1. **The fixture table** (top): add
   `| guard_owner_policy.json | ui guard for owner_policy exactly as sent (D-08, P4) |`.
2. **§3 `ui` examples**: add after `ui.guard.shell`:

   <!-- example: ui.guard.owner_policy -->
   ```json
   {
     "kind": "guard",
     "guard_id": "5d2e8f0a1b3c4d5e6f708192a3b4c5d6",
     "category": "owner_policy",
     "action": "click",
     "what": "Click \"Subject\" in Mail",
     "what_truncated": false,
     "full_what": "Click \"Subject\" in Mail",
     "why": "You chose Ask First for clicking and typing in Settings › Tool Permissions",
     "buttons": ["deny", "show_first", "once", "task"],
     "timeout_s": 60,
     "frame": [400.0, 200.0, 600.0, 30.0],
     "owner_auth": false
   }
   ```

   If P1 added `expires_at_ms` to `ui.guard`, this example and the fixture carry it too.
   `tests/fixtures/computer_use/guard_owner_policy.json` is this object exactly.
3. **C8 table**:
   - `guard.category` gains `owner_policy`;
   - `guard.buttons` adds "on an `owner_policy` card, `task` allows every click and keystroke in
     that app (web host, for a browser) for the rest of the task";
   - `guard.owner_auth` is unchanged ("`false` otherwise" covers it).
4. **New clarification C20, "Owner policy cards (D-08, P4)".** The text:

   > When the owner sets “Click and type in that app” to Ask First in Settings › Tool Permissions,
   > an act with no guard category gets an `owner_policy` card. It follows C9 exactly: real click
   > only, Esc denies, the backend owns the 60 s timer. `owner_auth` is false. The app's union
   > rule still applies if the backend ever sets it. A denial is sticky for that element (C7 of
   > CONFLICTS). "Allow for this task" covers that app or web host until the task ends.
   >
   > A `never` level refuses the act before any card and the model is told. No card is ever shown
   > for a `never`.
   >
   > Acts with their own guard category keep their own card: `computer.buy`, `system.set` and
   > `system.kc` can only refuse (`never`) or leave that card in place.
5. **Line 89** (`ui` row): no field change.

Tests that keep the doc and fixture in sync:
- `tests/unit/test_cu_guard.py::test_categories_match_the_protocol_vocabulary` (add `owner_policy`
  to the expected set);
- `tests/unit/test_cu_live_protocol_doc.py::test_owner_policy_card_example_matches_what_the_backend_sends`;
- `::test_owner_policy_fixture_is_the_doc_example`;
- Swift `T07OwnerAuth.ownerPolicyProtocolExampleRenders`.

### 7.6 Backward compatibility (wire)

| Case | Behaviour |
|---|---|
| Old app, new backend | Unknown domains `permissions` and `rules` are ignored (`AppState.handleSystemEvent` `default: break`). Gate cards are standard T0 cards. `approval.resolved.rule_id` is ignored. `shell.allow_*` is unchanged. `owner_policy` cards are possible only if a new app set the level; the old app shows them fail closed (Touch ID, raw title). |
| New app, old backend | `permissions.*` and `rules.*` are absent from `features`. Tool Permissions shows the unavailable notice. Rules come through `shell.allow_list` with honest defaults; removal asks first with no Undo. The card's Edit in Settings uses the legacy command-derived id. |

## 8. Security analysis

| Threat | Mitigation | Test file::test |
|---|---|---|
| The model loosens its own permissions | `permissions.*` and `rules.*` are IPC-only (D-21). `request_permission` grants never reach the gate. | `tests/regression/test_ui_only_methods_unreachable.py::test_p4_methods_unreachable`, `tests/regression/test_policy_never_blocks_execution.py::test_request_permission_grant_never_satisfies_gate` |
| `never` ignored at execution | The gate runs after validation and before every executor; the shell plugin and the CU session check again | `test_policy_never_blocks_execution.py::test_never_blocks_each_governed_tool` (parametrised over files/notes/web/shell/computer_use: executor, `shell.run` and the launcher never called) |
| Escape a `never` by adding risk or switching path | Base actions (P4-D1); CU `run_shell` maps to `shell.*` (P4-D6) | `test_policy_gate.py::test_base_action_cannot_be_escaped_by_adding_risk`, `tests/unit/test_cu_live_policy.py::test_cu_run_shell_respects_shell_never` |
| A new tool or action skips the gate | Unregistered means refused; coverage regression | `test_policy_gate.py::test_unregistered_tool_is_refused`, `tests/regression/test_policy_coverage.py::test_every_schema_tool_is_governed_or_exempt`, `::test_every_action_enum_value_classifies` |
| A classifier bug | An exception refuses (`unclassifiable`) | `test_policy_gate.py::test_classifier_exception_refuses` |
| A stale Ask First answer after a tightening | `install` drops answers; `never` is checked first | `test_policy_gate.py::test_level_change_drops_task_answers` |
| The gate card text spoofed by arguments (bidi, newlines) | `card_quote` | `test_policy_gate.py::test_gate_card_detail_escapes_untrusted_text` |
| A `never` overridden by an Always rule | Level check before the store | `tests/unit/test_shell_policy.py::test_rule_never_overrides_policy_never` |
| A damaged or tampered levels store loosens | Safe mode; the explicit safe save; clamp above max | `test_permission_store.py::test_damaged_store_is_safe_mode`, `::test_stored_level_above_max_is_clamped`, `::test_symlink_or_loose_mode_is_damaged`, `::test_newer_schema_is_safe_mode` |
| Loosening without owner auth | X-4 on every loosening path | `test_permissions_ipc.py::test_loosen_without_owner_auth_refused`, `test_rules_ipc.py::test_longer_expiry_needs_owner_auth`, `test_rules_restore.py::test_restore_needs_owner_auth`, `tests/unit/test_owner_auth_port_usage.py::test_p4_handlers_never_read_owner_authenticated_directly` (AST: only `verify(...)` reads the key) |
| Locked or unavailable actions changed | `locked` | `test_permissions_ipc.py::test_locked_and_unavailable_refused` |
| Above the floor | `above_floor` | `test_permissions_ipc.py::test_above_floor_refused` |
| A rule restore used as a covert "add rule" | Token-only params; exact record; single use; 30 s; same connection; owner auth | `tests/unit/test_rules_restore.py::test_restore_reinstates_exact_record_only`, `::test_restore_rejects_rule_fields`, `::test_token_single_use`, `::test_token_expires_after_30s`, `::test_other_connection_refused` |
| Rule widening through the app | Forbidden keys; no add method | `tests/regression/test_rules_no_ui_add.py::test_no_method_adds_or_widens`, `::test_update_with_target_or_scope_refused` |
| A downgrade resurrects removed rules | v1 deleted after verify; `v1_imported` hashes | `test_rule_store.py::test_v1_file_removed_after_verified_migration`, `::test_reimport_never_resurrects_removed_rule` |
| An expired rule auto-approves between sweeps | Match-time expiry | `test_rule_store.py::test_expired_rule_never_matches` |
| Rules file tampered with at runtime | Re-stat on match | `test_rule_store.py::test_runtime_damage_fails_closed` |
| Audit gaps | Audit before every change and card; failure refuses | `tests/unit/test_audit_redesign_records.py::test_p4_records_have_no_command_text`, `test_permissions_ipc.py::test_audit_failure_blocks_change` |
| CU `owner_policy` approved by keyboard or AX | Real-click path unchanged | Swift `T07OwnerAuth.ownerPolicyAllowNeedsARealClick` |
| A CU act runs after the level tightened | Pre-check compares the level | `test_cu_live_policy.py::test_level_change_between_decision_and_act_is_stale` |
| A CU `owner_policy` "task" allowance widened by a denied element | Denial keys exclude the app-wide key | `tests/unit/test_cu_guard.py::test_owner_policy_denial_is_element_scoped` |
| A gate card answered by another window | The port's same-client check (existing) | `tests/unit/test_files_approval_ipc.py` (existing) plus `test_policy_gate_orchestrator.py::test_gate_card_answer_from_other_client_refused` |

**What the UI must NOT do**
- Store levels, rules or restore tokens anywhere persistent (C4). Tokens live only in the toast
  closure.
- Offer a level looser than `max_level`, or offer anything for a `locked` or `available: false`
  action.
- Send `owner_authenticated: true` without a successful `TouchIDGateModel` run for that exact
  change.
- Offer Undo without a token, after `restore_until_ms`, or from another window.
- Add, rename, re-scope or re-target a rule, or send rule fields to `rules.update` or
  `rules.restore`.
- Treat its own `ToolActionCatalog` as authoritative once the backend reports policies.
- Approve an `owner_policy` card by keyboard or AX, or show agent text in its title.

**What the model can and cannot reach**
- **Can:** call governed tools. It then gets refusals, or gate cards whose title, reasons and
  template are host text and whose quoted arguments are escaped. It can call `request_permission`,
  which defers or refuses.
- **Cannot:**
  - call any `permissions.*` or `rules.*` method (not in `schemas/`, the tool list,
    `system_prompt.py` or the device proxy);
  - forge `action_id` or `rule_id` (host keys are stripped; `rule_id` exists only in host
    events);
  - create a rule (only an owner "Always" answer on a card that offered it);
  - change a level, extend a task grant past its task, or answer a card.

## 9. Work packages

Order: WP4.1 → WP4.2 → (WP4.3 ∥ WP4.4) → WP4.5. WP4.6 can start after WP4.1. WP4.7 follows WP4.6.
- WP4.5 advertises the level methods only once every action is enforced (WP4.2–4.4), so the owner
  can never set a level that isn't enforced.
- Branches are `backend/p4-wp4.<k>-<slug>`.

### WP4.1 · Catalogue, contracts and the levels store (M; depends on P0 X-1, X-5)

- **Files.**
  - Create `agent_host/contracts/types/permissions.py` (§6.1.1),
    `agent_host/contracts/ports/permissions.py` (§6.1.2), `agent_host/contracts/types/rules.py`
    (§6.1.3) and `agent_host/contracts/ports/rules.py` (§6.1.4).
  - Create `agent_host/adapters/storage/permission_store.py` (§6.3.1).
  - Create `tests/unit/test_permission_catalogue.py` and `tests/unit/test_permission_store.py`.
- **Steps.**
  1. Write the tests first.
  2. Implement the contracts, then the store.
  3. No wiring: nothing reads the store yet.
- **Tests.**
  - `test_permission_catalogue.py::test_ids_labels_details_match_swift_catalogue`: *Given*
    `ToolActionCatalog.swift`, *when* parsed with a regex, *then* ids, labels, details, tool and
    `isHighRisk` equal `CATALOGUE`. The default levels are equal except `web.dl` (documented,
    P4-D19).
  - `::test_every_high_risk_max_is_not_allow`.
  - `::test_files_perm_locked_never_and_web_dl_unavailable`.
  - `::test_default_never_looser_than_max`.
  - `::test_card_quote_escapes_format_and_control_characters`: *given* `"a‮b\x85c "`,
    *then* each appears as `\uXXXX`.
  - `::test_card_quote_marks_truncation`.
  - `::test_level_helpers`: `strictest`, `looser` and `safe_mode_level` for all 9 pairs.
  - `::test_contracts_are_stdlib_only`: the architecture test passes.
  - `test_permission_store.py::test_missing_is_defaults`.
  - `::test_save_and_reload_round_trip`.
  - `::test_only_non_defaults_stored`: decrypt the file and inspect `levels`.
  - `::test_damaged_store_is_safe_mode`: garbage bytes give state `damaged` and the levels
    `safe_mode_levels()`.
  - `::test_symlink_or_loose_mode_is_damaged` (parametrised: symlink, 0644, another owner via a
    mock `fstat`).
  - `::test_newer_schema_is_safe_mode` (`schema_version: 2`).
  - `::test_stored_level_above_max_is_clamped`: a stored `"files.trash": "allow"` gives `askFirst`
    and `last_report.clamped == ("files.trash",)`.
  - `::test_unknown_ids_dropped_locked_ignored`.
  - `::test_version_conflict`.
  - `::test_failed_save_keeps_old_file`: patch `SealedDocument.save` to raise; the file bytes are
    unchanged and the error is `store_unavailable`.
  - `::test_first_save_after_damage_writes_safe_levels_explicitly`.
- **Acceptance.** `poetry run pytest tests/unit/test_permission_catalogue.py tests/unit/test_permission_store.py tests/unit/test_architecture_rules.py -q`
  is green, and `ruff` and `mypy` are clean.

### WP4.2 · PolicyGate in the orchestrator, classifiers, `request_permission` (L; depends on WP4.1, P1, P2 X-6)

- **Files.**
  - **Create:**
    - `agent_host/core/services/policy_gate.py`;
    - `agent_host/adapters/policy_actions.py`;
    - `tests/unit/test_policy_gate.py`;
    - `tests/unit/test_policy_gate_orchestrator.py`;
    - `tests/regression/test_policy_never_blocks_execution.py`;
    - `tests/regression/test_policy_coverage.py`.
  - **Modify:**
    - `adapters/tools/files/plugin.py` (`policy_actions`);
    - `adapters/tools/files/changes.py` (`plan_moves_to_trash`);
    - the `policy_actions` staticmethod in `adapters/tools/manage_notes/plugin.py`,
      `adapters/tools/browse_web/plugin.py`, `adapters/tools/computer_use/plugin.py` and
      `adapters/tools/shell/plugin.py`;
    - `contracts/types/approval.py` (`action_id`, `rule`);
    - `adapters/ipc_approval.py` (emit `action_id`);
    - `core/orchestrator.py` (§6.2.2 items 1–4 and 6);
    - `core/handlers/infrastructure.py` (`policy_gate`, the `computer.app` check);
    - `composition.py` (`PermissionWiring` with gate, store and classifier only; `register`
      registers nothing yet);
    - `main.py` (build, then pass the gate to the orchestrator and infra);
    - `tests/unit/test_request_permission.py`: switch the soft-card fixture target from
      `manage_notes` to `read_screen` and add `manage_notes` to
      `test_hard_gated_and_t0_tools_do_not_prompt`;
    - `CLAUDE.md` and `AGENTS.md` Security Invariants: add "Per-action levels: `PolicyGate`
      (`core/services/policy_gate.py`) runs after schema validation for every Mac tool call; never
      route a tool around it; `request_permission` never loosens anything."
- **Steps.**
  1. Write the security tests first, against a test-seeded levels store.
  2. Build the gate.
  3. Build the classifier and each plugin's rule.
  4. Make the orchestrator edits.
  5. Wire it.

  The behaviour change ships in this WP: by default `files.change` and `notes.del` now ask once
  per task (D-08 defaults).
- **Tests.**
  - `test_policy_gate.py::test_never_refuses_without_card_and_audits`.
  - `::test_allow_proceeds_without_card`.
  - `::test_ask_first_cards_once_per_task`: *given* `notes.del = askFirst`, *when* two deletes
    run in task A and one in task B, *then* there are 2 cards.
  - `::test_deny_is_sticky_for_task` and `::test_timeout_is_sticky_for_task`.
  - `::test_no_task_id_once_covers_only_that_call`.
  - `::test_own_card_tool_gets_no_gate_card`.
  - `::test_most_restrictive_wins` (`web.search = allow`, `web.open = never`, both args: refused).
  - `::test_base_action_cannot_be_escaped_by_adding_risk`.
  - `::test_level_change_drops_task_answers`.
  - `::test_tightening_during_gate_card_wins`.
  - `::test_call_past_the_gate_finishes_next_call_sees_new_level`.
  - `::test_unregistered_tool_is_refused`.
  - `::test_classifier_exception_refuses`.
  - `::test_no_card_without_audit`.
  - `::test_disconnect_counts_as_deny_for_task`.
  - `::test_gate_card_detail_escapes_untrusted_text`.
  - `::test_unknown_action_id_fails_closed`.
  - `test_policy_gate_orchestrator.py::test_gate_runs_after_validation_before_discovery_budget`.
  - `::test_refusal_reaches_model_as_function_response`.
  - `::test_files_apply_with_delete_matches_trash`.
  - `::test_computer_use_never_shows_no_task_card`.
  - `::test_device_proxied_call_is_not_gated`.
  - `::test_gate_card_answer_from_other_client_refused`.
  - `::test_forget_task_on_prompt_end`.
  - `test_policy_never_blocks_execution.py::test_never_blocks_each_governed_tool`.
  - `::test_request_permission_grant_never_satisfies_gate`: *given* a granted session grant for
    `manage_notes`, *then* `notes.del = askFirst` still cards.
  - `::test_request_permission_refuses_fully_off_tool_without_card`.
  - `::test_request_permission_defers_gate_tools`.
  - `test_policy_coverage.py::test_every_schema_tool_is_governed_or_exempt`: every
    `schemas/*.json` `$id` except `request_permission` is registered or exempt.
  - `::test_every_action_enum_value_classifies`: for every `files`, `manage_notes` and `shell`
    action enum value, and every `browse_web` arg form, `classify` returns a match or `()`, never
    raises.
  - `::test_production_wiring_installs_gate` (the main harness: `orchestrator._policy_gate` is
    set).
- **Acceptance.** `poetry run pytest -q` is green (count reported against baseline).
  `poetry run ruff check .` and `poetry run mypy agent_host` are clean. In the orchestrator test
  harness, a model `files rename` raises one T0 card titled "Move, rename and copy", and a second
  rename in the same task raises none.

### WP4.3 · Shell enforcement and blocked-path reads (S; depends on WP4.2 and P3 WP3.4)

- **Where the shell gate sits (P4-D23).** The level check for `shell` is inside
  `ShellPlugin._run` (§6.3.3 item 5), right after the `_plan` refusal and before the Plan Mode
  block, `_approve` and the run. It reads `ctx.policy_level`, which `shell_tool_context` always
  sets in production. Every shell command goes through `_run`: model calls via the orchestrator
  and P6's `shell.rerun`, which builds its context with the same `shell_tool_context` and calls
  the plugin directly. A re-run therefore can't skip the gate, and no later phase moves it.
- **A-4 (P4-D22).** In `classifier.py`, after each argument is resolved for the write/read
  checks, `snapshot.blocked_match(<resolved arg>)` (the per-run `RootsSnapshot` P3 WP3.4 gives
  the plugin) marks the command `SENSITIVE_READ_REASON` and `never_always`; P0's sensitive-name
  table stays as an extra layer.
- **Files.**
  - **Modify:**
    - `contracts/types/tool_context.py` (`policy_level`);
    - `core/orchestrator.py` (§6.2.2 item 5);
    - `adapters/tools/shell/plugin.py` (§6.3.3 items 3–5 and 8, the policy part only; the rules
      part is in WP4.6);
    - `adapters/tools/shell/classifier.py` (A-4: blocked-path arguments);
    - `docs/shell-protocol.md` §6 and §7.
  - **Create** `tests/unit/test_shell_policy.py`.
- **Tests.**
  - `test_shell_policy.py::test_shell_in_never_blocks_read_only_commands` (`ls` refused, no
    `shell.run`).
  - `::test_shell_net_never_blocks_curl_but_not_ls`.
  - `::test_sudo_never_refuses_before_touch_id_card`.
  - `::test_ask_first_keeps_todays_card_free_read_only`.
  - `::test_ask_first_allow_store_hit_still_runs`.
  - `::test_policy_never_audited_with_action_ids_not_command`.
  - `::test_rule_never_overrides_policy_never`.
  - `::test_production_shell_context_has_policy_level`.
  - `::test_gate_is_in_run_path_without_orchestrator` (P4-D23): calling `plugin.execute` directly
    with a context whose `policy_level` returns `never` for `shell.in` (the way P6's re-run calls
    it) refuses with `NEVER_TEXT` and sends no `shell.run`.
  - `tests/unit/test_shell_classifier.py::test_blocked_path_argument_is_sensitive_read` (A-4):
    `cat ~/Library/Keychains/x`, `cat ~/.ssh/id_ed25519` through a symlink inside a root, and
    `cp ~/.aws/credentials /tmp/` each classify as a sensitive read with `never_always`.
  - `test_shell_policy.py::test_rule_never_auto_approves_blocked_path_read` (A-4): an "always"
    rule for the exact command still cards it.
  - `test_shell_classifier.py::test_lifted_cloud_drive_path_is_ordinary` (A-3): an owner-added
    iCloud Drive folder (lifted in the snapshot) is not a sensitive read.
- **Acceptance.** `test_shell_tool.py`, `test_shell_end_to_end.py`, `test_shell_classifier.py`
  and the new file are green.

### WP4.4 · Computer use: levels in the session and `owner_policy` (M; depends on WP4.2)

- **Files.**
  - **Create:**
    - `agent_host/computer_use/policy_actions.py`;
    - `tests/unit/test_cu_live_policy.py`;
    - `tests/fixtures/computer_use/guard_owner_policy.json`.
  - **Modify:**
    - `computer_use/guard.py`;
    - `computer_use/live_session.py`;
    - `core/handlers/infrastructure.py` (pass `permission_levels`);
    - `docs/computer-use-live-protocol.md` (§7.5);
    - `tests/unit/test_cu_guard.py`;
    - `tests/unit/test_cu_live_protocol_doc.py`;
    - `CLAUDE.md` and `AGENTS.md`: the computer-use bullet "Guard cards (8 categories)" becomes
      "Guard cards (8 categories, plus `owner_policy` when the owner sets Click and type to Ask
      First)".
  - **Swift:**
    - `ui/AIAgentUI/Views/ComputerUse/Live/LiveOverlayModel.swift`;
    - `ui/AIAgentUI/Services/ComputerUse/Live/GuardNotifier.swift`;
    - `ui/Tests/AIAgentUITests/Redesign/T07/ComputerUseRedesignTests.swift` (§10.6).
- **Tests.**
  - `test_cu_live_policy.py::test_unguarded_act_under_ask_first_shows_owner_policy_card`.
  - `::test_owner_policy_task_allowance_covers_app_until_task_end`.
  - `::test_owner_policy_once_covers_one_act`.
  - `::test_never_on_computer_type_refuses_every_input_act_without_card`.
  - `::test_read_text_and_wait_are_not_gated`.
  - `::test_purchase_never_refuses_before_guard_card`.
  - `::test_cu_run_shell_respects_shell_never`.
  - `::test_level_change_between_decision_and_act_is_stale`.
  - `::test_owner_policy_act_is_never_retried`.
  - `::test_routine_stops_at_owner_policy_boundary`.
  - `::test_owner_undo_is_not_gated`.
  - `::test_policy_refusal_audit_has_no_text`.
  - `::test_computer_start_refused_when_computer_app_never`.
  - `test_cu_guard.py::test_categories_match_the_protocol_vocabulary` (updated set).
  - `::test_owner_policy_denial_is_element_scoped`.
  - `::test_owner_policy_not_owner_auth_and_permits_task`.
  - `test_cu_live_protocol_doc.py::test_owner_policy_card_example_matches_what_the_backend_sends`:
    `Guard().check(click #4)` is `None`; `policy_verdict` yields the example's `what`, `why`,
    `buttons`, `frame` and `owner_auth`.
  - `::test_owner_policy_fixture_is_the_doc_example`.
  - `test_architecture_rules.py::TestComputerUseImportRules::test_computer_use_imports_nothing_outward`
    stays green.
- **Acceptance.**
  - `poetry run pytest tests/unit/test_cu_*.py -q` is green.
  - `swift build --package-path ui`, `swift test --package-path ui` (only the 8 known
    `AXElementMapTests` may fail, display asleep) and `swift build -c release --package-path ui`
    pass.

### WP4.5 · Permissions IPC and the Tool Permissions pane (M; depends on WP4.2–WP4.4)

- **Files.**
  - **Create:**
    - `agent_host/core/use_cases/manage_permissions.py`;
    - `tests/unit/test_permissions_ipc.py`;
    - `tests/unit/test_owner_auth_port_usage.py` (or extend P0's equivalent).
  - **Modify:**
    - `composition.py` (`PermissionUseCases`; `register` adds the three methods);
    - `main.py` (`permission_wiring.register(server)`);
    - `tests/regression/test_ui_only_methods_unreachable.py` (add `permissions.list`,
      `permissions.set`, `permissions.reset`);
    - `docs/redesign-protocol.md` (§7.1 examples and reasons);
    - `tests/unit/test_redesign_protocol_doc.py` (P4 permissions examples).
  - **Swift:** the level parts of §10.2 and §10.3, and §10.4; `handoff/status/STUBS.md` (remove
    the 4 R2 rows; R2 count 0).
- **Tests.**
  - `test_permissions_ipc.py::test_list_payload_equals_doc_example`.
  - `::test_tighten_without_auth`.
  - `::test_loosen_without_owner_auth_refused`.
  - `::test_loosen_with_auth_verifies_via_port`: a fake verifier records `("permissions.set", params, True)`.
  - `::test_above_floor_refused`.
  - `::test_locked_and_unavailable_refused`.
  - `::test_unknown_action_not_found`.
  - `::test_version_conflict`.
  - `::test_idempotent_set_no_audit_no_broadcast`.
  - `::test_reset_needs_auth_only_when_loosening`.
  - `::test_reset_in_safe_mode_needs_auth`.
  - `::test_broadcast_after_reply`.
  - `::test_audit_failure_blocks_loosening`.
  - `::test_audit_failure_still_applies_tightening` (A-6): the gate sees the new level; the reply
    has `"audit": "store_unavailable"`.
  - `::test_save_failure_store_unavailable` (a loosening).
  - `::test_tighten_save_failure_applies_and_next_start_is_safe_mode` (A-6).
  - `::test_set_installs_snapshot_in_gate`.
  - `test_owner_auth_port_usage.py::test_p4_handlers_never_read_owner_authenticated_directly`.
  - `test_ui_only_methods_unreachable.py::test_p4_methods_unreachable`.
- **Acceptance.**
  - The backend suite is green.
  - The Swift checks (§8 of 00) pass.
  - `grep -n "STUB(T01): no per-action\|STUB(T11): the backend doesn't send\|STUB(T11): per-action" -r ui/AIAgentUI`
    returns nothing.
  - `everyRemainingStubIsBackendBlocked` is green.

### WP4.6 · Rules v2 store, migration and "always" through the port (L; depends on WP4.1 and P1 `approval.resolved`)

- **Files.**
  - **Create:**
    - `agent_host/adapters/storage/rule_store.py`;
    - `agent_host/core/use_cases/manage_rules.py` (`add_from_card`, legacy handlers,
      `expire_now`, `flush_uses_now`, `RuleMaintenance`; no `rules.*` handlers yet);
    - `tests/unit/test_rule_store.py`;
    - `tests/unit/test_rule_maintenance.py`;
    - `tests/unit/test_ipc_approval_rules.py`;
    - `tests/unit/test_rules_ipc.py` (the legacy cases now; WP4.7 adds the `rules.*` cases);
    - `tests/unit/rule_store_helpers.py` (`seed_shell_rule(store, command)`,
      `shell_targets(store)`, `RecordingApprover(store)`: emulates the port's "always" → `add`).
  - **Modify:**
    - `adapters/tools/shell/plugin.py` (§6.3.3 items 1, 2, 6 and 7);
    - `adapters/tools/shell/ipc_handlers.py` (drop the allow list);
    - `adapters/ipc_approval.py` (§6.3.4);
    - `composition.py` (rule store and use cases in the wiring; `build_approval_wiring(record_rule=…)`;
      `register_shell(rule_store=…)`; `register` moves the legacy handlers);
    - `main.py` (startup, maintenance and shutdown lines);
    - `tests/unit/test_shell_tool.py` (harness uses `SealedRuleStore` and `RecordingApprover`;
      `h.store.add(c)` → `seed_shell_rule`; `h.store.list()` → `shell_targets`);
    - `tests/unit/test_shell_ipc_handlers.py` (move the allow-list cases to
      `test_rules_ipc.py::test_legacy_*`);
    - `tests/unit/test_shell_end_to_end.py`;
    - `docs/shell-protocol.md` §3.5, §5 and §7 (`rule_id`);
    - `docs/redesign-protocol.md` (`approval.resolved.rule_id`).
- **Steps.**
  1. Write the migration and restore-safety tests first.
  2. Build the store.
  3. Switch the plugin.
  4. Add the port recorder.
  5. Wire it.
- **Tests.**
  - `test_rule_store.py::test_migrates_a_file_written_by_the_v1_store`: write v1 with the real
    `ExactCommandAllowStore.add`, then `open()` gives `origin "migrated"`, the same commands in
    order, and v1 deleted.
  - `::test_v1_file_removed_after_verified_migration`.
  - `::test_crash_before_v2_write_retries`: patch the save to raise once; v1 is kept; the next
    `open` migrates.
  - `::test_crash_after_v2_write_before_unlink`: patch `os.unlink` to raise; the next `open` adds
    nothing and unlinks.
  - `::test_reimport_never_resurrects_removed_rule`.
  - `::test_downgrade_recreated_v1_new_commands_merged`.
  - `::test_unreadable_v1_left_in_place_store_empty`.
  - `::test_damaged_v2_is_moved_aside_and_store_restarts_empty`.
  - `::test_runtime_damage_fails_closed`.
  - `::test_expired_rule_never_matches`.
  - `::test_match_is_exact_tool_verb_target_scope`.
  - `::test_uses_flush_does_not_bump_version`.
  - `::test_remove_merges_pending_uses_into_removed_record`.
  - `::test_add_same_key_superseded_and_cap`.
  - `::test_version_conflict`.
  - `::test_failed_save_keeps_old_file`.
  - `::test_ciphertext_bound_to_rules_aad` (a v1-AAD blob in `rules.bin` is damaged).
  - `test_rule_maintenance.py::test_startup_sweep_removes_expired`.
  - `::test_sweep_every_six_hours_with_fake_clock`.
  - `::test_flush_every_30s`.
  - `::test_shutdown_flushes_uses`.
  - `test_ipc_approval_rules.py::test_always_saves_rule_and_resolved_carries_rule_id`.
  - `::test_always_without_offers_always_is_deny_no_rule`.
  - `::test_rule_save_failure_keeps_run_approved_no_rule_id`.
  - `::test_existing_rule_returns_same_rule_id`.
  - `test_shell_tool.py::test_always_stores_exact` (updated).
  - `::test_allow_store_hit_records_use`.
  - `::test_rule_inert_when_reclassified`.
  - `::test_always_not_offered_when_rule_store_damaged`.
  - `test_rules_ipc.py::test_legacy_shell_allow_list_and_remove`.
  - `::test_legacy_remove_audits_and_broadcasts_without_token`.
  - `tests/unit/test_audit_redesign_records.py::test_p4_records_have_no_command_text` (create the
    file if P0 didn't): rule records carry `target_sha256` and `target_chars`, never the target.
- **Acceptance.** The backend suite is green. A manual first start against a copy of a real
  `shell/allow.bin` migrates, and `rules.bin` decrypts with the `rules` key.

### WP4.7 · Rules IPC, Without Asking, Undo and Edit in Settings (M; depends on WP4.6, WP4.5's Swift error mapping)

- **Files.**
  - **Modify:**
    - `core/use_cases/manage_rules.py` (`handle_list`, `handle_update`, `handle_remove`,
      `handle_restore`, restore tokens);
    - `composition.py` (`register` adds `rules.*`);
    - `tests/regression/test_ui_only_methods_unreachable.py` (add the four `rules.*` names);
    - `docs/redesign-protocol.md` (§7.2);
    - `tests/unit/test_redesign_protocol_doc.py`;
    - `handoff/status/CONFLICTS.md` C22: append "Resolved by P4: with `rules.restore` the pane
      removes at once and offers Undo (Touch ID)".
  - **Create:**
    - `tests/unit/test_rules_restore.py`;
    - `tests/regression/test_rules_no_ui_add.py`.
  - **Extend** `tests/unit/test_rules_ipc.py` (created in WP4.6).
  - **Swift:** §10.3, §10.5; `handoff/status/STUBS.md` (remove the 5 R3 rows; R3 count 0).
- **Tests.**
  - `test_rules_ipc.py::test_list_payload_matches_doc_example_shape`.
  - `::test_origin_title_resolved_from_receipts_and_cleaned`.
  - `::test_origin_title_absent_after_history_delete`.
  - `::test_shorter_expiry_instant_and_sweeps`.
  - `::test_longer_expiry_needs_owner_auth`.
  - `::test_update_unknown_rule_not_found`.
  - `::test_concurrent_remove_second_is_not_found`.
  - `::test_remove_returns_token_and_broadcasts`.
  - `::test_audit_before_ack`.
  - `::test_audit_failure_still_removes` (A-6).
  - `test_rule_store.py::test_remove_save_failure_applies_in_memory_and_restarts_empty` (A-6).
  - `test_rules_restore.py::test_restore_reinstates_exact_record_only`.
  - `::test_restore_rejects_rule_fields`.
  - `::test_restore_needs_owner_auth`.
  - `::test_failed_auth_keeps_token_for_retry`.
  - `::test_token_single_use`.
  - `::test_token_expires_after_30s` (fake monotonic clock).
  - `::test_other_connection_refused`.
  - `::test_restore_after_readd_is_superseded`.
  - `::test_token_lost_on_restart_is_not_found`.
  - `::test_token_is_128_bit_urlsafe`.
  - `test_rules_no_ui_add.py::test_no_method_adds_or_widens`: every registered handler name with
    a `rules` or `shell.allow` prefix is in the known set, and none accepts a `target`.
  - `::test_update_with_target_or_scope_refused`.
- **Acceptance.**
  - The backend suite is green.
  - The Swift checks pass.
  - `grep -n "STUB(" ui/AIAgentUI/Services/Permissions/PermissionBackend.swift ui/AIAgentUI/Views/Settings/ToolPermissionsModel.swift ui/AIAgentUI/Views/Settings/ToolPermissionsPane.swift ui/AIAgentUI/Views/Settings/SettingsWindowView.swift ui/AIAgentUI/Views/Settings/WithoutAskingPane.swift`
    prints nothing, or only the R10 lines P3 still owns in `PermissionBackend.swift`.
  - `everyRemainingStubIsBackendBlocked` is green.

## 10. App integration (Swift)

### 10.1 Stubs removed (exactly 9)

| File:line (at `d74e315`) | Marker | Removed in | Replacement |
|---|---|---|---|
| `ui/AIAgentUI/Services/Permissions/PermissionBackend.swift:63` | `STUB(T01): no per-action levels IPC (… permissions.list)` | WP4.5 | `loadLevels()` → `permissions.list` |
| `ui/AIAgentUI/Services/Permissions/PermissionBackend.swift:68` | `STUB(T01): no per-action levels IPC (… permissions.set)` | WP4.5 | `setLevel` → `permissions.set` |
| `ui/AIAgentUI/Views/Settings/ToolPermissionsModel.swift:109` | `STUB(T11): the backend doesn't send max_level yet` | WP4.5 | `backendFloor` table deleted; `maxLevel(for:)` reads `store.policy(for:)` |
| `ui/AIAgentUI/Views/Settings/ToolPermissionsPane.swift:24` | `STUB(T11): per-action levels aren't adjustable live` | WP4.5 | the notice stays for old backends and damaged stores; comment rewritten, no marker |
| `ui/AIAgentUI/Services/Permissions/PermissionBackend.swift:83` | `STUB(T01): only shell rules exist in the backend today` | WP4.7 | `removeRule` → `rules.remove` for any tool |
| `ui/AIAgentUI/Services/Permissions/PermissionBackend.swift:93` | `STUB(T01): the allow store has no expiry` | WP4.7 | `setRemoveIfUnused` → `rules.update` |
| `ui/AIAgentUI/Views/Settings/SettingsWindowView.swift:28` | `STUB(T11): no rules.update … or folders.* … IPC yet` | WP4.7 | `SettingsCapabilities.live(features:)`; P3 owns `canAddFolders`, and P4 removes the marker |
| `ui/AIAgentUI/Views/Settings/WithoutAskingPane.swift:34` | `STUB(T11): the allow store has no use count or last use` | WP4.7 | real `uses` and `last_used_ms`; a never-used rule reads "Not used yet" |
| `ui/AIAgentUI/Views/Settings/WithoutAskingPane.swift:208` | `STUB(T11): no rules.update IPC` | WP4.7 | editor enabled by `canEditRuleExpiry`; the old-backend line stays without a marker |

`PermissionBackend.swift:12` (the header's `STUB(T01)` text) is an **R10** row, owned by P3. P4
only rewrites the header's R2 and R3 wording.

### 10.2 `IPCClient` and decodables (WP4.5 for permissions, WP4.7 for rules)

`ui/AIAgentUI/IPC/IPCClient.swift` gains these methods. Each sends `owner_authenticated` only when
true and `expected_version` only when non-nil.

```swift
func permissionsList() async throws -> IPCPermissionsList
func permissionsSet(actionId: String, level: String, ownerAuthenticated: Bool,
                    expectedVersion: Int?) async throws -> IPCPermissionSetResult
func permissionsReset(toolId: String, ownerAuthenticated: Bool,
                      expectedVersion: Int?) async throws -> IPCPermissionResetResult
func rulesList() async throws -> IPCRulesList
func rulesUpdate(ruleId: String, removeIfUnused: String, ownerAuthenticated: Bool,
                 expectedVersion: Int?) async throws -> IPCRuleChangeResult
func rulesRemove(ruleId: String, expectedVersion: Int?) async throws -> IPCRuleRemoveResult
func rulesRestore(restoreToken: String, ownerAuthenticated: Bool) async throws -> IPCRuleChangeResult
```

`ui/AIAgentUI/Services/Permissions/PermissionIPC.swift` (new) declares
`@MainActor protocol PermissionIPC: AnyObject` with exactly those seven methods, plus
`extension IPCClient: PermissionIPC {}`.

Decodables (in `PermissionIPC.swift`; `CodingKeys` map snake_case):

| Struct | Fields (Swift ← wire) |
|---|---|
| `IPCActionPolicy` | `id`, `tool`, `label`, `detail`, `defaultLevel ← default_level`, `level`, `maxLevel ← max_level`, `highRisk ← high_risk`, `locked`, `available`. Levels are `PermissionLevel` (raw values match). |
| `IPCPermissionTool` | `id`, `name`, `detail`, `actions: [IPCActionPolicy]` |
| `IPCPermissionsList` | `version`, `storeState ← store_state`, `tools` |
| `IPCPermissionSetResult` | `action: IPCActionPolicy`, `version` |
| `IPCPermissionResetResult` | `tool: IPCPermissionTool`, `version` |
| `IPCRule` | `ruleId`, `tool`, `verb`, `verbLabel`, `target`, `scope`, `scopeLabel`, `origin`, `originTaskId?`, `originTitle?`, `createdAtMs`, `uses`, `lastUsedMs?`, `removeIfUnused`, `expiresAtMs?`, `stale` |
| `IPCRulesList` | `version`, `storeState`, `recoveredAtMs?`, `rules` |
| `IPCRuleChangeResult` | `rule: IPCRule`, `version` |
| `IPCRuleRemoveResult` | `removed`, `ruleId`, `restoreToken`, `restoreUntilMs`, `version` |

### 10.3 `PermissionBackend` / `LivePermissionBackend` / `PermissionStore`

```swift
/// Backend metadata for one action (`permissions.list`).
struct ActionPolicy: Equatable, Sendable {
    let id: ToolAction.ID; let tool: Tool; let defaultLevel: PermissionLevel
    let level: PermissionLevel; let maxLevel: PermissionLevel
    let highRisk: Bool; let locked: Bool; let available: Bool
    var settable: Bool { available && !locked }
}
struct PermissionLevelsSnapshot: Equatable, Sendable {
    let version: Int; let storeState: String; let policies: [ToolAction.ID: ActionPolicy]
}
struct RulesSnapshot: Equatable, Sendable {
    let version: Int?; let storeState: String; let recoveredAt: Date?; let rules: [AlwaysAllowRule]
}
struct RuleRemoval: Equatable, Sendable {
    let rule: AlwaysAllowRule; let restoreToken: String; let restoreUntil: Date
}

@MainActor protocol PermissionBackend: AnyObject {
    func loadLevels() async throws -> PermissionLevelsSnapshot
    func setLevel(_ level: PermissionLevel, for action: ToolAction.ID, ownerAuthenticated: Bool,
                  expectedVersion: Int?) async throws
    func reset(_ tool: Tool, ownerAuthenticated: Bool, expectedVersion: Int?) async throws
    func loadRules() async throws -> RulesSnapshot
    /// nil: the backend can't put the rule back (no `rules.restore`): no Undo.
    func removeRule(_ rule: AlwaysAllowRule, expectedVersion: Int?) async throws -> RuleRemoval?
    func restoreRule(_ removal: RuleRemoval, ownerAuthenticated: Bool) async throws
    func setRemoveIfUnused(_ expiry: UnusedExpiry, for rule: AlwaysAllowRule,
                           ownerAuthenticated: Bool, expectedVersion: Int?) async throws
    // folder methods: unchanged by P4 (P3)
}
```

**`LivePermissionBackend`**
- `init(shell: any ShellAllowListing, permissions: (any PermissionIPC)? = nil, features: @escaping @MainActor () -> Set<String> = { [] })`.
- `AppState.ipcClient` is private (`AppState.swift:667`), so `AppState` gains two accessors next to
  `shellAllowListService` (line 2708): `var permissionIPC: any PermissionIPC { ipcClient }` and
  `var backendFeatures: Set<String> { ipcClient.backendFeatures }`.
- `static func live(appState: AppState) -> LivePermissionBackend` passes
  `permissions: appState.permissionIPC` and `features: { [weak appState] in appState?.backendFeatures ?? [] }`.
- The three construction sites use `.live(appState:)`: `AIAgentUIApp.swift:165`,
  `OnboardingServices.swift:137` and `SettingsWindowView.swift:98`. Update
  `SettingsSurfaceTests.swift:206` to expect `LivePermissionBackend.live(appState: appState)`.

Gating:
- `loadLevels`: without `"permissions.list"` in features, throw `.unavailable`.
- `setLevel` / `reset`: require `"permissions.set"` / `"permissions.reset"`.
- `loadRules`: with `"rules.list"`, use `rulesList()` and map; otherwise the legacy `shell.allow_list`
  path (unchanged) with `version: nil`.
- `removeRule`: with `"rules.remove"`, use `rulesRemove` and return
  `RuleRemoval(restoreToken:, restoreUntil:)` only if `"rules.restore"` is also present; otherwise
  `shellAllowRemove` and return `nil`.
- `setRemoveIfUnused`: requires `"rules.update"`.

Rule mapping (`static func rule(from: IPCRule) -> AlwaysAllowRule?`):
- `id = uuid(forRuleID:)`. An invalid id gives `nil`: the record is skipped and logged.
- `verb = verbLabel`, `scope = scopeLabel`.
- `origin`:
  - `"card"` → `"Approved \(createdAt.formatted(.dateTime.month(.abbreviated).day()))"` plus
    `" · \(originTitle)"` when present;
  - `"migrated"` → `"Saved by an earlier version"`.
- `lastUsed`, `createdAt` and `expiresAt` come from the ms fields.

New helpers: `nonisolated static func uuid(forRuleID: String) -> UUID?` (strips `rule-`) and
`nonisolated static func ruleID(for: UUID) -> String`.

`AlwaysAllowRule` (`Models/Redesign/PermissionModels.swift`) gains `var createdAt: Date? = nil`
and `var expiresAt: Date? = nil`. The defaults keep the memberwise init source-compatible.
`UnusedExpiry` gains `func isLooser(than: UnusedExpiry) -> Bool` (`days30 < days90 < never`).

`PermissionError` gains `case refused(reason: String, message: String)`. `permissionError(for:)`
maps P0's `IPCRequestError.refused(reason:message:data:)` (WP0.6) to it, and still maps "method
not found" to `.unavailable`. Every owner-auth request's params are built only by
`nonisolated static func IPCClient.permissionsSetParams(actionId:level:expectedVersion:)`,
`permissionsResetParams(toolId:expectedVersion:)`, `rulesUpdateParams(ruleId:removeIfUnused:
expectedVersion:)` and `rulesRestoreParams(restoreToken:)` (each `-> [String: AnyCodable]`):
P8 WP8.6 signs exactly these dictionaries. A reply's `"audit": "store_unavailable"` (A-6) shows
the toast "Changed, but it couldn't be saved. It will be stricter after a restart."

**`PermissionStore`** additions:
- `policies: [ToolAction.ID: ActionPolicy]`, `levelsVersion: Int?`, `levelsStoreState: String?`,
  `rulesVersion: Int?`, `rulesStoreState: String?`, `rulesRecoveredAt: Date?`.
- `func policy(for: ToolAction.ID) -> ActionPolicy?`.
- `reloadLevels()` sets `levels = snapshot.policies.mapValues(\.level)` (the existing property
  the views read), `policies`, `levelsVersion` and `levelsStoreState`.
- `sectionState(for:)` maps `.refused(_, message)` to `.failed(message)`.
- `isChanged` compares with `policies[id]?.defaultLevel ?? action.defaultLevel`.
- `validate` adds:
  - not settable → `.refused(reason: "locked", …)`;
  - looser than `maxLevel` → `.refused(reason: "above_floor", …)`.
- `setLevel` passes `expectedVersion: levelsVersion`, then on success calls `reloadLevels()`.
- `reset(_:ownerAuthenticated:)` makes one `backend.reset` call, then `reloadLevels()`.
- `removeRule` returns `RuleRemoval?`.
- `restoreRule(_:ownerAuthenticated:)`.
- `setRemoveIfUnused(_:for:ownerAuthenticated:)`.
- `handleBroadcast(domain:)` reloads levels for `"permissions"` and rules for `"rules"`.
- On `.refused(reason: "version_conflict")`, any mutating call reloads before rethrowing.

`InMemoryPermissionBackend` (DEBUG) implements the new protocol. Its floor data moves from the
deleted `ToolPermissionsModel.backendFloor` into `RedesignFixtures.actionPolicies` (fixture data,
DEBUG only).

**Broadcast wiring**
- `AppState.handleSystemEvent` (after `case "memory":`) adds
  `case "permissions", "rules": permissionBroadcasts.send(event.domain)`, with
  `let permissionBroadcasts = PassthroughSubject<String, Never>()` on `AppState`.
- `AppSettingsStores` subscribes `permissions.handleBroadcast`.
- `SettingsRootView` subscribes its own store with `.onReceive(appState.permissionBroadcasts)`.

### 10.4 Tool Permissions pane (WP4.5)

`ToolPermissionsModel`:
- Delete `backendFloor` and the static `maxLevel(for:)`.
- Add `func maxLevel(for action: ToolAction) -> PermissionLevel?`, which returns
  `store.policy(for: action.id)?.maxLevel`.
- `isOffered(level, for:)` is false when there is no policy, when the policy isn't settable (except
  for the current level), when high-risk would be `allow`, or when the level is looser than max.
- `disabledReason` adds:
  - locked → "AI Agent never does this. It can’t be changed.";
  - unavailable → "Not available in this version.".
- `resetLoosens` uses the backend defaults.
- `message(for:)` maps `.refused(reason:)`:

| Reason | Copy |
|---|---|
| `owner_auth_required` / `owner_auth_invalid` | "This change needs Touch ID." |
| `above_floor` | `floorTip` |
| `locked` | the locked copy above |
| `version_conflict` | "Settings changed in another window. Showing the latest." |
| `store_unavailable` | "Settings couldn’t be saved. Nothing changed." |
| anything else | the backend `message` |

- `authenticateOwner()` moves to `extension TouchIDGateModel { func authenticateOwner(reason: String) async -> Bool }`
  in `Views/Settings/TouchIDGateModel+Owner.swift`, with the same body. `WithoutAskingModel`
  uses it too.
- `unavailableMessage` additionally returns, for `levelsStoreState == "damaged"`: "Tool
  Permissions couldn’t be read, so AI Agent asks first for everything. Change any setting to save
  a fresh copy."

`ToolPermissionsPane`: segments use `model.isOffered`. The notice block's comment drops the stub
marker.

### 10.5 Without Asking, Undo and Edit in Settings (WP4.7)

- **New `ui/AIAgentUI/Views/Settings/WithoutAskingModel.swift`**:

  ```swift
  @MainActor @Observable final class WithoutAskingModel {
      enum Outcome: Equatable { case applied, removed(RuleRemoval?), restored, unchanged,
                                     notAuthenticated, failed(String) }
      static let restoreAuthReason = "Put back an Always Allow rule"
      static let expiryAuthReason = "Keep an Always Allow rule longer"
      let store: PermissionStore; let gate: TouchIDGateModel
      init(store: PermissionStore, gate: TouchIDGateModel)
      func remove(_ rule: AlwaysAllowRule) async -> Outcome
      func undo(_ removal: RuleRemoval, now: Date = Date()) async -> Outcome  // past restoreUntil → .failed(expired copy) without auth
      func setExpiry(_ expiry: UnusedExpiry, for rule: AlwaysAllowRule) async -> Outcome  // Touch ID only when looser
  }
  ```
- **`SettingsCapabilities`**:
  - fields `canEditRuleExpiry`, `canUndoRuleRemoval` and `canAddFolders`;
  - `static func live(features: Set<String>) -> SettingsCapabilities`, where
    `canEditRuleExpiry = features.contains("rules.update")`,
    `canUndoRuleRemoval = features.contains("rules.restore")` and `canAddFolders` is as defined by
    P3 (`features.contains("folders.list")`);
  - `SettingsRootView` passes `.live(features: appState.backendFeatures)`.
- **`SettingsActions`** gains
  `let toastWithUndo: @MainActor (String, @escaping @MainActor () -> Void) -> Void`. In
  `SettingsWindowView` it sets `toast = ToastItem(text:, undo:)`; the preview is `{ _, _ in }`.
- **`WithoutAskingPane`** takes `model: WithoutAskingModel`. Remove Rule:
  - with `canUndoRuleRemoval`: removes at once, then
    `actions.toastWithUndo("Rule removed. \(verb) \(target) will ask again.") { … model.undo(removal) … }`.
    On `.failed`, toast the message.
  - without: today's confirm sheet, unchanged.
- **The expiry editor** uses `model.setExpiry`.
- **`RuleUsage.text`**: `lastUsed == nil` gives `uses > 0 ? "Used \(times)" : "Not used yet"`.
  `isStale` uses `rule.lastUsed ?? rule.createdAt`.
- **The intro** keeps its copy. A `rulesRecoveredAt` notice reads: "Rules couldn’t be read on
  \(date) and were cleared. Choose Always Allow on a card to add one again."
- **Edit in Settings**:
  - `RunEvent` gains `case ruleSaved(approvalID: String, ruleID: String)`.
  - Where P1 maps `approval.resolved`, also emit `.ruleSaved` when `rule_id` is present and
    `uuid(forRuleID:)` accepts it.
  - `RunEventRouter.handle` adds `case .ruleSaved(let a, let r): registry.ruleSaved(a, r)`.
  - `ApprovalCardRegistry.ruleSaved(_:_:)` sets `model.ruleSaved(r)` whatever the phase.
- **`ApprovalCardModel`** gains `@Published private(set) var savedRuleID: String?`,
  `func ruleSaved(_:)` and `var rulesV2 = false`. `ApprovalCardRegistry` gains
  `var rulesV2Available: @MainActor () -> Bool = { false }` and sets `model.rulesV2` when it builds
  a model. `RunEventRouter.attach(to:)` sets it to
  `{ [weak appState] in appState?.backendFeatures.contains("rules.list") ?? false }`.
- **`ApprovalCardPresentation`** gains `savedRuleID` and `rulesV2`, copied in `init(model:)`, and
  `settingsRuleID` becomes:
  ```swift
  guard decision == .alwaysAllow else { return nil }
  if let savedRuleID { return savedRuleID }
  guard !rulesV2, hasVerbatim, request.tool.lowercased().hasPrefix("shell") else { return nil }
  return LivePermissionBackend.rule(forShellCommand: request.verbatim).id.uuidString
  ```
- **`AppNavigation.deepLink(forRuleID:)`** accepts both forms:
  `(LivePermissionBackend.uuid(forRuleID: ruleID) ?? UUID(uuidString: ruleID)).map { .rule($0) }`.

### 10.6 Computer-use overlay: `owner_policy` (WP4.4, a minimal T07 change)

In `LiveOverlayModel.swift` (`GuardCard`):
- `lowRiskCategories` gains `"owner_policy"`. Owner auth follows the host flag, as for
  `send_submit`. The union rule is untouched.
- `title(forCategory:)`: `"owner_policy"` → `"Allow clicking and typing here?"`.
- `iconKey`: `"owner_policy"` → `"pointer"`.
- `deniedPhrase`: → `"clicking and typing here"`.
- `authReason`: verb `"click and type"`.

In `GuardNotifier.swift`, `titledCategories` gains `"owner_policy"`.

No change to `GuardCardView`, the real-click provenance, Esc = Deny, the AX-hidden overlay or
⌘⌥Esc.

### 10.7 Swift tests

- `ui/Tests/AIAgentUITests/Redesign/T01/PermissionStoreTests.swift`:
  - replace `liveLevelsAndFoldersAreUnavailableNotDefaults` with
    `liveLevelsUnavailableWithoutFeature` (folders stay P3's);
  - add `liveLevelsLoadPoliciesFromPermissionsList`;
  - add `liveSetLevelSendsOwnerAuthOnlyWhenLoosening` (a `FakePermissionIPC` records params);
  - add `liveResetIsOneCall`;
  - add `versionConflictReloadsLevels`;
  - add `liveRulesV2MapRecordsAndRuleIDs`;
  - keep `liveRulesMapShellCommandsWithHonestDefaults` (feature absent);
  - add `removeRuleReturnsRestoreTokenOnlyWithRestoreFeature`;
  - add `refusedReasonMapsFromIPCError`.
- `ui/Tests/AIAgentUITests/Redesign/T11/ToolPermissionsModelTests.swift`:
  `maxLevelComesFromBackendPolicy`, `lockedAndUnavailableOfferOnlyCurrent`,
  `noFloorTableInSource` (source scan: `backendFloor` is absent), `damagedStoreShowsSafeModeNotice`.
- `ui/Tests/AIAgentUITests/Redesign/T11/WithoutAskingModelTests.swift` (new):
  - `removeWithRestoreFeatureOffersUndoToast`;
  - `undoRunsTouchIDThenRestores`;
  - `undoWithoutTouchIDSendsNothing`;
  - `undoAfterDeadlineFailsWithoutAuth`;
  - `shorterExpiryNoTouchID`;
  - `longerExpiryNeedsTouchID`;
  - `withoutRestoreFeatureKeepsConfirmSheet`;
  - `neverUsedRuleReadsNotUsedYet`;
  - `staleUsesCreatedAtWhenNeverUsed`.
- `ui/Tests/AIAgentUITests/Redesign/T11/PermissionsWireTests.swift` (new):
  `permissionsListDocExampleDecodes`, `rulesListDocExampleDecodes`, `ruleRemoveDocExampleDecodes`.
  These read `docs/redesign-protocol.md` examples, as `protocolDocShellExampleLatchesExactCommand`
  does.
- `ui/Tests/AIAgentUITests/Redesign/T05/ApprovalCardTests.swift`:
  `editInSettingsUsesRuleIDFromResolvedEvent`, `legacyRuleIDOnlyWithoutRulesV2`,
  `deepLinkAcceptsRulePrefixedIDs`.
- `ui/Tests/AIAgentUITests/Redesign/T07/ComputerUseRedesignTests.swift` (`T07OwnerAuth`):
  - `ownerPolicyCardIsMediumRiskWithoutTouchID`;
  - `ownerPolicyCardFollowsTheHostOwnerAuthFlag` (add `owner_policy` to the
    `lowerRiskCategoriesFollowTheHostFlag` list);
  - `ownerPolicyAllowNeedsARealClick`;
  - `ownerPolicyProtocolExampleRenders`.

  `unknownCategoriesFailClosed` stays unchanged.
- `ui/Tests/AIAgentUITests/Redesign/T11/SettingsSurfaceTests.swift:206`: the expected source
  string is updated.
- `everyRemainingStubIsBackendBlocked` stays green.
- No Swift security test is weakened. The only edited assertion lists add a case.

## 11. Rollout and compatibility

- **Migration order (first start of a P4 backend):**
  1. load `permissions.bin` (missing means defaults);
  2. `rules.bin.open()`: recover a damaged file, migrate v1, verify, unlink v1;
  3. the startup expiry sweep;
  4. serve.

  Every step is audited.
- **Behaviour change at WP4.2 for every app:**
  - `files.change` (direct create, rename, copy, undo) and `notes.del` default to Ask First, so
    the owner sees one host card per task for them. This is the owner's D-08 catalogue.
  - `request_permission` no longer shows its soft card for `files`, `manage_notes` and
    `browse_web`.

  Call both out in the PR description.
- **New app with an old backend:** every new surface stays in its honest unavailable state. Rules
  use the legacy list (no metadata, no Undo; removal asks first). Edit in Settings uses the
  legacy id.
- **Old app with a new backend:** gate cards are ordinary T0 cards. The legacy allow list works
  on v2. `owner_policy` cards (only if a new app set the level) fail closed to Touch ID with a raw
  title.
- **Downgrade to a pre-P4 backend:**
  - **Levels:** not enforced (an older backend has no gate); `permissions.bin` is ignored and left
    intact.
  - **Rules:** `shell/allow.bin` is gone (P4-D12), so every non-read-only command asks again,
    which is fail closed. "Always" answers given during the downgrade recreate `allow.bin`.
  - **Re-upgrade:** commands never imported before are merged as `migrated`; previously imported
    ones are not (a rule removed before the downgrade stays removed).
  - Put this in the release notes.
- **Downgrade within P4 versions:** a `permissions.bin` with `schema_version > 1` means safe mode.
  A `rules.bin` with an unknown `schema_version` is damaged, moved aside, and the store restarts
  empty. Both are fail closed.
- **Old fixtures and tests:** `allow_store.py` stays as the v1 reference used by
  `test_migrates_a_file_written_by_the_v1_store`.

## 12. Definition of done

On top of `00-architecture.md` §8:

1. All seven WPs are merged in order, and each WP's named tests exist and fail when their
   mitigation is removed (verified by reverting the guard line locally once per security test).
2. None of the nine §10.1 markers remains (the WP4.7 acceptance grep). `handoff/status/STUBS.md`
   shows R2 = 0 and R3 = 0, and its totals table is updated.
3. `docs/redesign-protocol.md` has every §7 example. `docs/computer-use-live-protocol.md` has
   `owner_policy` (category row, buttons row, C20, example) and its fixture.
   `docs/shell-protocol.md` §3.5, §5, §6 and §7 are updated. All doc tests are green.
4. `tests/regression/test_ui_only_methods_unreachable.py` lists all seven new methods.
5. `CLAUDE.md` and `AGENTS.md` carry the policy-gate invariant and the `owner_policy` note.
6. `main.py` stays under 1,500 lines. `test_architecture_rules.py` is green, including
   `test_computer_use_imports_nothing_outward` and `test_no_cross_adapter_imports`.
7. A manual check on a dev Mac, only when the owner asks (never during an unattended run):
   - Settings: set `shell.net` to Never; the model's `curl` is refused with no card.
   - Loosen it back with Touch ID.
   - Remove a rule and Undo within 5 s.
   - Set "Click and type" to Ask First; the next computer-use click shows the `owner_policy` card.

## 13. Open questions

None. The former Q1 (Undo asks for Touch ID) is decided by **A-11**: `rules.restore` needs owner
auth and its token is bound to the connection that removed the rule (P4-D10).

## Proposed amendments

None.
