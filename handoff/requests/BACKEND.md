# Backend data the redesign needs (not built in the UI waves)

The redesign tasks are UI-only (`ui/`). Each item below is missing or partial on the backend
(inventory 2026-10-23, `agent_host` at `c4dc0b3`). Each surface wires to the existing IPC where
it can and otherwise ships a marked `// STUB(<TaskID>)` that renders an honest empty or
unavailable state. Production views never show fake data; fixtures are for Previews and tests only.

This file is the backend design handoff. Whoever builds the backend should be able to work from it
alone. `CLAUDE.md` (Security Invariants, rings, computer-use rules, Gotchas) and the rulings
C1–C18 in `handoff/status/CONFLICTS.md` bind every design here. Where this file and `CLAUDE.md`
disagree, `CLAUDE.md` wins; log the conflict, don't resolve it silently. Line references are
against `c4dc0b3` and were checked on 2026-10-23.

| # | Needed by | What | Exists today | Ask (detail in §R1–§R12) | Size |
|---|---|---|---|---|---|
| R1 | T05, T13 | Approval deadline for the countdown | Host 60 s timeout (`main.py:438`, `ipc_approval.py:35,74`), not sent | `expires_at_ms` + `timeout_ms` on every host-timed card; `approval.resolved` event. Host stays authoritative. | S |
| R2 | T11, T01 | Per-action permission levels (Allow / Ask First / Never), persisted | None; session-only `request_permission` grants that gate nothing at execution | Backend catalogue + `permissions.list` / `permissions.set` / `permissions.reset`; an execution-time policy gate. Levels only tighten below the host floor; loosening needs owner auth. | L |
| R3 | T11, T05 | Always Allow rules with origin / uses / last used / expiry | `shell.allow_list` / `shell.allow_remove` (command strings only) | Allow store v2 records; `rules.list` / `rules.update` (expiry only) / `rules.remove` / `rules.restore`. Still no add from the UI. | M |
| R4 | T04 | Plan review: per-op reasons, include/exclude, revise | `files propose` result in the tool result text only | `plan.ready` lifecycle event with ops + per-op `why`; `files.plan_update` (exclude only, new digest); `prompt.plan_ref` for approve/revise through the Plan state machine. | M |
| R5 | T10, T01 | Per-task journal, receipt and undo | Global plaintext `operation_journal.jsonl`; in-memory 1 h undo tokens, direct changes only | `task_id`; encrypted per-task journal; `task.list` / `task.receipt`; `files.undo` through the same engine and `UndoStore` window. | L |
| R6 | T10, T02 | Token usage / steps per task | None | `usage` on the final `result` and on `task.finished`. | S |
| R7 | T02 | Step index/total and corrections for normal prompts | `status` + `tool_call` only; steering only for computer use | `step.*` lifecycle events; `prompt.steer` applied at the next turn boundary. | M |
| R8 | T06 | Terminal re-run and persisted command history | Runs live only in `ShellState` (app) and `_runs` until done (`session_client.py:355`) | `shell.rerun {run_id}` = full plugin pipeline + forced fresh card (C8); `shell.history` from the R5 journal. | M |
| R9 | T09 | Document Q&A with page citations; edits saved as a copy | `prompt` with `input_paths`; no citations | `prompt.doc_context`; host-verified citations on `result.doc`; model action `files edit_copy` behind a T0 card writing `<name> (edited).<ext>` (C12). | L |
| R10 | T11, T12 | Folder access list (Read Only / Read and Change) | `allowed_roots` from env at startup, captured by value in ~10 places | `RootsProvider` port; encrypted folder store; `folders.list` / `add` / `set_mode` / `remove`; backend always-blocked list. | L |
| R11 | T08 | Note tags, groups, ordering, source task link | `notes.*` with `is_pinned`, `tab_order`; tags only as an embedded comment | `tags`, `group`, `kind`, `from_task_id` on `notes.list`/`update`; `notes.reorder`; `notes.list_all`. | S |
| R12 | T11 | Privacy: keep receipts, delete history, audit status | No receipts | `privacy.get` / `privacy.set`; `history.delete_all` (never the audit log, C11); `audit.status`. | S |

Per-task requests for changes in another UI lane are in `handoff/requests/<TaskID>.md`.

---

## 0. Conventions shared by every item

**0.1 Envelope.** JSON-RPC 2.0 over the existing WebSocket. App → backend: requests whose `params`
are the tables below (`IPCClient.sendRPC` adds `correlation_id`; handlers ignore unknown keys).
Backend → app replies use the existing `ResultMessage.create(request.id, json.dumps(payload))`
shape, so the payload is a **JSON-encoded string** in `result.content`, decoded in Swift with
`decodeJSONPayload` (same as `shell.allow_list`, `notes.*`).

**0.2 Errors.** `ErrorMessage.create(id, code, message, data={"reason": <string>})`
(`ipc_messages.py:358`). Codes: `-32602` malformed params; `-32600` a well-formed request the
backend refuses; `-32603` internal. The UI branches on `data.reason` only; `message` is display
text. Reasons used below: `invalid_params`, `not_found`, `owner_auth_required`,
`above_floor`, `locked`, `version_conflict`, `store_unavailable`, `not_owner`, `not_in_flight`,
`busy`, `expired`, `superseded`, `capability_missing`, `blocked_path`.

**0.3 Enum spellings.** Enum values on the wire are the Swift raw values from
`contracts/models.md` so `Codable` decodes them directly: levels `allow | askFirst | never`;
folder modes `readOnly | readWrite`; expiry `never | days30 | days90`; tools
`files | shell | computerUse | notes | web | system`; outcomes `succeeded | partlySucceeded |
failed | stoppedByYou | undone`. Action ids are the design's `static T` ids
(`reference/Settings.logic.md`), e.g. `files.trash`, `computer.app`. Times are unix epoch
milliseconds (`*_ms`, integers).

**0.4 Lifecycle events.** `SystemMessage.lifecycle_event(id, domain, action, payload)`
(`ipc_messages.py:516`).
- *Broadcast* events (Settings changes visible to every window) go through `IPCBridge` and carry
  the global `seq` (`core/services/ipc_bridge.py:283`). Add one helper,
  `broadcast_lifecycle(domain, action, payload)`, beside `broadcast_notes_event`.
- *Request-scoped* events (steps, plans, approvals, tasks, docs) use the prompt's request id as
  the envelope `id`, are sent with `send_request_message`, and carry **no** global `seq`, because
  the app's guard (`AppState.swift:3105-3108`) would drop interleaved request events. They carry
  `task_seq` (per task, strictly increasing from 1) in the payload instead.
- Old apps ignore unknown domains (`AppState.swift:3110-3136`, `default: break`).

**0.5 Feature detection.** `auth.hello` advertises every registered handler
(`ipc/server.py:288-298`). The new UI enables a surface only when its method is in `features`
and otherwise keeps its `STUB(Txx)`. None of the new methods may be added to Swift's
`requiredBackendFeatures` (`IPCClient.swift:350-375`); the new app must still run against an
older backend.

**0.6 UI-only methods and the model.** Every new `permissions.*`, `rules.*`, `folders.*`,
`files.plan_update`, `files.undo`, `task.*`, `prompt.steer`, `shell.rerun`, `shell.history`,
`privacy.*`, `history.*`, `audit.status` method is an IPC handler only:
- it has no JSON schema in `schemas/`, no entry in the model's tool list or `system_prompt.py`,
  and is not reachable through `tool.execute_response` / the device tool proxy;
- the LLM is an untrusted principal and can only emit function calls validated against
  `schemas/*.json` by `tools/executor.py`; those never reach the IPC handler table;
- a regression test (`tests/regression/test_ui_only_methods_unreachable.py`) asserts that no
  model function declaration, schema `$id` or `request_permission.tool` enum value names any of
  these methods, and that `tool_parser` rejects them as function names.
The only model-facing additions in this file are the `files` actions `edit_copy` (R9) and the
optional per-op `why` (R4), both schema-validated, both behind T0 cards.

**0.7 Owner authentication.** Same pattern as T0 (`core/handlers/infrastructure.py:735-748`):
the app runs LocalAuthentication (Touch ID or the login password) and sends
`owner_authenticated: true` with the request. The backend accepts it only when the value is the
JSON literal `true` (`is True`), the request came over the authenticated IPC connection
(`auth.hello` when `require_auth`), and for answers to a card, from the same client address that
owns the card. The backend **cannot** verify biometrics itself; this is the same trust the T0
`tool.confirm` path already has. Every loosening is audited with `owner_authenticated`. A
stronger, verifiable assertion is an open question (§0.10 Q1).

**0.8 Audit.** Every state change below writes one `audit_logger.log_event(<event>, data)` record
(append-only, HMAC-chained, AES-256-GCM when enabled; `audit_logger.py:153-216`) **before** the
change is acknowledged, and the change fails closed if the record can't be written (the shell
decision record's rule, `docs/shell-protocol.md` §7). Records never contain typed text, correction
text, command text, edit text or credentials: lengths and `sha256` digests only.

**0.9 Sealed settings files.** R2, R3, R5, R10 and R12 persist owner data. Factor the
private-file + AES-GCM logic of `adapters/tools/shell/allow_store.py` (O_NOFOLLOW read, owner/mode
checks, size cap, atomic `os.replace` in a 0o700 dir, fail-closed load) into
`agent_host/memory/sealed_file.py` (`SealedDocument(path, key, aad, max_bytes)`). It lives beside
`memory/crypto.py` because adapters in *different* sub-packages must share it and
`test_no_cross_adapter_imports` forbids `adapters/tools/*` importing `adapters/storage/*`
(`tests/unit/test_architecture_rules.py:300-320`); `core` never imports it
(`test_core_no_infrastructure_imports`, line 194). Keys are purpose keys derived like
`shell_allow_key` (`memory/store.py:491-496`): `hmac(master, b"<purpose>-key:v1")` for
`permissions`, `folders`, `receipts`. Files live under `config.memory_root.parent`
(`~/Library/Application Support/AIAgent/`), which the shell sandbox denies (`~/Library`) and R10
adds to the backend's always-blocked list.

**0.10 Cross-cutting owner questions.**
- Q1. Keep `owner_authenticated` as an app-asserted boolean (today's T0 trust), or add a Secure
  Enclave key whose access control requires biometry/password, registered at first run, with which
  the app signs `{method, sha256(params), nonce}` and the backend verifies? Recommended for every
  loosening once R2/R3/R10 ship; not required to start.
- Q2. Should the redesign's new wire contract get its own doc (`docs/redesign-protocol.md`)
  with `<!-- example: -->` blocks and a doc test, like `docs/shell-protocol.md`? Recommended; the
  tests below assume it.

---

## R1. Approval deadline (`expires_at_ms`) and resolution event

**UI need.** T05 Approval card (all three styles) and T13 QA. The tinted band shows the countdown
from the host's deadline. It replaces `STUB(T05)`/`STUB(T01)` on `ApprovalRequest.deadline: Date?`
and feeds `RunEvent.approvalResolved(String, ApprovalDecision)` (including `.timedOut`, which
"is only ever reported by the host"). C3/C16: the UI never runs its own timer to deny and never
sends Allow on expiry.

**Today.**
- T0 cards: `IPCApprovalPort._ask` (`adapters/ipc_approval.py:48-81`) sends the card
  (`ToolCallNotification.approval_request`, `ipc_messages.py:263`) with `approval_id, title,
  detail, reasons, risk, offers_always, requires_owner_auth`, then `wait_for(future, 60 s)`
  (`ipc_approval.py:74`, wired from `main.py:438,516-518`). Timeout → `"deny"`, but nothing tells
  the app.
- `request_permission` cards (`core/orchestrator.py:364-392`) and the computer-use task approval
  (`orchestrator.py:1620-1690`, payload `timeout_seconds` only) use the same 60 s.
- Computer-use guard cards send `timeout_s` (`computer_use/live_ipc.py:52,404`).
- The T0 wait is **not** exempt from the prompt timeout (only the shell's card is,
  `adapters/tools/shell/plugin.py:532`), so a prompt timeout can end a files-apply card earlier than
  60 s. A deadline sent today would sometimes be wrong.

**Wire contract.**

Added to the T0 card's `tool_call.arguments` (and to the `request_permission` PENDING card, and to
the `computer.approval_request` and `ui.guard` payloads):

| Field | Type | Meaning |
|---|---|---|
| `expires_at_ms` | int | When the host will deny by itself. Computed **before** the card is sent; the wait is `max(0, expires_at_ms - now)`. |
| `timeout_ms` | int | The full window (for display if the app's clock is odd). |
| `task_id` | string | R5 task this card belongs to (absent until R5 ships). |
| `action_id` | string? | R2 catalogue action this card is about (e.g. `files.trash`), for "Edit in Settings". |

```json
{"approval_id": "approval-6f1c…", "title": "Run command", "detail": "git push origin main",
 "reasons": ["network"], "risk": "medium", "offers_always": true, "requires_owner_auth": false,
 "expires_at_ms": 1761223325000, "timeout_ms": 60000, "task_id": "task-9b2e…", "action_id": "shell.net"}
```

New request-scoped event `approval.resolved`, sent with `require_in_flight=False` so it also
arrives after Stop or a prompt timeout:

| Field | Type | Meaning |
|---|---|---|
| `approval_id` | string | `approval-<uuid>`, the prompt request id (request_permission / computer-use task), or the guard id. |
| `decision` | `once \| always \| task \| deny \| timeout \| cancelled \| steered` | `cancelled` = Stop, disconnect or ⌘⌥Esc; `steered` = R7. |
| `owner_authenticated` | bool | As recorded by the host. |
| `rule_id` | string? | R3 rule created by an `always` answer. |
| `at_ms` | int | |

- **Ordering.** The card is sent, then exactly one `approval.resolved` per `approval_id`. A
  `tool.confirm` after resolution gets the existing "No pending confirmation" error
  (`infrastructure.py:697-704`) and changes nothing.
- **Idempotency.** First answer wins (`pending_future.done()` checks stay).
- **Compatibility.** Old apps ignore the new argument keys (`Message.swift:105-136` reads keys by
  name) and the unknown `approval` domain.

**Backend design.**
- Contracts: `ApprovalRequest` unchanged; add `ApprovalOutcome` (frozen: `approval_id, decision,
  owner_authenticated, rule_id, at_ms`) in `contracts/types/approval.py`.
- Adapter: `IPCApprovalPort._ask` computes `deadline = time.time() + timeout`, adds the fields,
  waits for the remaining time inside the prompt-timeout exemption (pass
  `exempt_from_prompt_timeout` in at composition; the port must not import `core`), and emits
  `approval.resolved` in `finally`. `_decide` (`ipc_approval.py:83-96`) is unchanged.
- Core: the `request_permission` and computer-use task paths in `orchestrator.py` add the same
  fields and the event. The CU guard adds `expires_at_ms` next to `timeout_s`.
- **Host-key stripping.** Generalise `_without_approval_id` (`ipc_messages.py:228-233`) to
  `_without_host_keys`, dropping `approval_id`, `expires_at_ms`, `timeout_ms`, `task_id` and
  `action_id` from model-authored arguments, so a model can never forge a deadline on a
  `request_permission` card (Ruling 21's pattern).
- One constant: `confirmation_timeout_seconds` (`main.py:438`) and `GUARD_TIMEOUT_S`
  (`live_ipc.py:52`) read one value, `AI_AGENT_APPROVAL_TIMEOUT_SECONDS` (default 60, clamped
  15–300), so all cards agree.

**Security.** The host keeps default-deny; the UI only displays. Expiry is computed and enforced
on the host. Nothing in this item lets the app answer after expiry or extend a card. Audit: the
existing `permission_decision` / `shell` / `computer_action` records gain `decision: "timeout"`
where they lacked it; nothing new is stored.

**Tests.**
- `tests/unit/test_approval_expiry.py`: the field is present and equals sent time + timeout
  (±50 ms); a card denies at the deadline even when the prompt timeout is shorter; a
  `tool.confirm` after expiry is refused; one `approval.resolved` per card for each of
  `once/always/deny/timeout/cancelled`; the event is delivered after a cancel.
- Extend `tests/unit/test_tool_call_approval_id.py`: a model-authored `expires_at_ms`,
  `task_id` or `action_id` is stripped from `create/pending/executing/success/failed`.
- `tests/regression/test_approval_default_deny.py`: no code path turns a timeout into an approval.
- Keep the T0 fixtures in `tests/unit/test_approval_contract.py` and Swift's
  `ToolCallApprovalTests.swift` in sync (add `expires_at_ms`).

**Owner decision.** Keep the 60 s window or move to 120 s to match the design's 2:00? 60 s shortens
the time an unattended Mac holds a pending action; 120 s matches the design and reduces "it timed
out while I was reading" denials. Either way the host value is what the card shows. (Not chosen
here.)

---

## R2. Per-action permission levels

**UI need.** T11 Settings › Tool Permissions (every tool on one page, Allow / Ask First / Never
per action, Reset per tool, Touch ID sheet to loosen) and T01 `PermissionStore`, which per C4 is a
view model over IPC with no client persistence. Replaces `STUB(T01)`/`STUB(T11)` for
`[ToolAction]` and the current `PermissionLevel` per action.

**Today.** No levels. `request_permission` (`orchestrator.py:295-436`) shows a card and stores a
session grant, but **nothing checks grants at execution**: the dispatcher only consults them to
answer the next `request_permission` (`orchestrator.py:359-362,1541-1562`). The real gates are each
tool's own cards (shell `_approve`, files `apply`, computer-use task + guard). So a level must be
enforced at execution time, not through `request_permission`.

**Catalogue (backend-owned, sent to the UI).** C14: levels can only *tighten* relative to the
host floor. `max_level` is the loosest level the backend will accept. Actions whose today's path
has a mandatory host card have `max_level: askFirst`; high-risk actions are always
`max_level: askFirst` and loosening them needs owner auth.

| Action id | Label (design) | Default | Max | High | Enforced at |
|---|---|---|---|---|---|
| `files.read` | Read and search files | allow | allow | – | `files` find/read/info, R9 doc reads |
| `files.change` | Move, rename and copy | askFirst | askFirst | – | `files` create_folder/rename/copy/undo (direct) and apply of plans with only move/rename/copy; apply always keeps its T0 card |
| `files.trash` | Move to Trash | askFirst | askFirst | yes | apply of plans with `delete` or `overwrite_policy: overwrite` |
| `files.perm` | Delete permanently | never | never | yes | `locked: true`: no hard-delete path exists (trash-only invariant) |
| `shell.in` | Commands in allowed folders | askFirst | askFirst | – | `shell run`, no outside writes/network/sudo |
| `shell.out` | Commands outside allowed folders | askFirst | askFirst | yes | assessment has outside writes |
| `shell.net` | Commands that use the network | askFirst | askFirst | – | assessment `network` |
| `shell.sudo` | Commands with sudo | askFirst | askFirst | yes | assessment `sudo` |
| `computer.app` | Start using an app | askFirst | askFirst | – | `computer_use` task approval |
| `computer.type` | Click and type in that app | allow | allow | – | CU acts with no guard category |
| `computer.buy` | Purchases and payments | askFirst | askFirst | yes | CU guard `purchase` |
| `notes.make` | Create and edit notes | allow | allow | – | `manage_notes` create/update/reorder |
| `notes.del` | Delete notes | askFirst | allow | – | `manage_notes` delete |
| `web.search` | Search the web | allow | allow | – | `browse_web` with `search_query` |
| `web.open` | Open web pages | allow | allow | – | `browse_web` with `url`/`urls` |
| `web.dl` | Download files | never | never | – | `available: false`: `browse_web` has no download action |
| `system.set` | Change System Settings | askFirst | askFirst | yes | CU guard `settings`, `permission` |
| `system.kc` | Read passwords and tokens | askFirst | askFirst | yes | CU guard `credential` |

A command or act that matches several actions uses the **most restrictive** level among them
(e.g. `sudo curl …` = min(`shell.sudo`, `shell.net`)).

Meaning of each level at the gate:
- `never`: refuse before any card or side effect. The model gets
  `{"ok": false, "error": "The owner turned off “<label>” in Settings › Tool Permissions."}`.
- `askFirst`: today's behaviour where the tool already cards the action. Where it doesn't
  (`files.read`, direct `files.change` actions, `notes.*`, `web.*`, `computer.type` set to Ask
  First), the gate raises a T0 card
  (`ApprovalRequest(tool, title=<label>, detail=<host-templated target>, risk="low",
  offers_always=False, requires_owner_auth=False)`); `once` covers that action for the rest of
  the same task (R5 `task_id`), never longer. For `computer.type` the session raises a guard card
  of a new category `owner_policy` (owner_auth false, buttons once/task); this is a protocol change
  to `docs/computer-use-live-protocol.md`.
- `allow`: today's behaviour with no extra card. Host-mandatory cards still appear.

**Wire contract.**

`permissions.list {}` →

```json
{"version": 7, "store_state": "ok",
 "tools": [{"id": "files", "name": "Files", "detail": "Finds, reads, moves, renames and deletes files",
   "actions": [{"id": "files.trash", "tool": "files", "label": "Move to Trash",
     "detail": "Put Back from the receipt or the Trash", "default_level": "askFirst",
     "level": "askFirst", "max_level": "askFirst", "high_risk": true, "locked": false,
     "available": true}]}]}
```

`store_state`: `defaults` (no file yet), `ok`, `damaged` (unreadable; see below).
`label`/`detail` are the exact `static T` strings so the catalogue has one source.

`permissions.set {action_id, level, owner_authenticated?, expected_version?}` →
`{"action": {…}, "version": 8}`.
- Tightening (`never < askFirst < allow`) needs nothing. Loosening (any move to a looser level,
  for any action, per C14) needs `owner_authenticated: true` → else `owner_auth_required`.
- `level` looser than `max_level` → `above_floor`. `locked` or `available: false` → `locked`.
- `expected_version` mismatch → `version_conflict` (two windows).
- Setting the current level is a no-op that still returns the record (idempotent).

`permissions.reset {tool_id, owner_authenticated?}`: back to defaults; needs
`owner_authenticated` when any action would loosen.

Broadcast `permissions.changed {version, action_ids}`.

**Backend design.**
- Contracts (`contracts/types/permissions.py`): `PermissionLevel` (`Literal`), frozen
  `ActionPolicy(action_id, tool, label, detail, default_level, max_level, high_risk, locked,
  available)`, `CATALOGUE: tuple[ActionPolicy, ...]` (pure data, Ring 0),
  `PolicyDecision(level, action_ids)`. Ports (`contracts/ports/permissions.py`):
  `PermissionLevelStore` (`load() -> (levels, version, state)`, `save(levels, expected_version)`)
  and `ActionClassifier` (`classify(tool, arguments, assessment=None) -> tuple[str, ...]` action
  ids).
- Core: `core/use_cases/manage_permissions.py` (IPC handlers, floor and auth checks, audit,
  broadcast) and `core/services/policy_gate.py` (`PolicyGate.check(tool, arguments, task_id)` →
  `PolicyDecision`). The orchestrator calls the gate right after schema validation and before the
  Plan Mode discovery check (`orchestrator.py:~1539`); `request_permission` itself is not gated
  (it is attestation only and executes nothing). The shell plugin calls it after
  classification (it alone knows network/outside/sudo) through a `policy` callable on
  `ShellToolContext`. The computer-use session receives a `policy_level(action_id)` callable
  (contracts type) at start; `computer_use/` keeps importing only stdlib + contracts
  (`test_computer_use_imports_nothing_outward`).
- Adapter: `adapters/storage/permission_store.py` (`SealedDocument`, AAD `permissions:v1`,
  `{"version": n, "levels": {action_id: level}}`, only non-default entries stored). Per-tool
  classifiers register at composition like `PluginPermissionClassifier`
  (`ipc_approval.py:98-116`; `composition.py:121-122,192`).
- Composition: `build_permission_wiring(config, memory_manager, audit_logger, ipc_bridge)` in
  `composition.py`, handlers registered in `main.py` next to `notes.*` (`main.py:827-831`).
- Fail-closed load: missing → defaults; damaged (undecryptable, wrong owner/mode, malformed) →
  every action uses `min(default, askFirst)` ("safe mode"), `store_state: "damaged"`, and the next
  successful `set` with `owner_authenticated` rewrites the file. Deleting the file can only return
  to defaults, which are the floor.
- Concurrency: one `threading.Lock` around load/save; the gate reads a cached snapshot replaced
  atomically after each save, so tightening applies to the next tool call of every running task
  instantly. A tool call already past the gate finishes.

**Security.**
- The model can't call `permissions.*` (§0.6). `request_permission` can't loosen a level: it stays
  attestation only and the gate runs regardless of its grants.
- Floors: `max_level` is enforced on the host; the UI disabling Allow is display only (C14).
- Owner auth for every loosening (§0.7). Tightening needs none, so a compromised UI or a computer-use
  click can only make the agent stricter. (Computer use also refuses to launch the app's own bundle,
  `LiveActionExecutor.swift:1433-1437`.)
- `_path_security`, schema validation and every existing card are unchanged; the gate only adds
  refusals and cards.
- Audit `permission_level_changed {action_id, from, to, owner_authenticated, version}`;
  `policy_decision {request_id, task_id, tool, action_ids, level}` on every `never` refusal and
  gate card.
- The UI must NOT: store levels locally (C4), offer Allow above `max_level`, skip owner auth on
  loosening, or treat its own copy of levels as authoritative.

**Tests.**
- `tests/unit/test_permission_catalogue.py`: ids equal `static T`; every `high_risk` has
  `max_level != allow`; `files.perm` locked `never`; JSON matches the doc example.
- `tests/unit/test_permissions_ipc.py`: tighten without auth; loosen without auth refused;
  loosen with auth; above-floor refused; locked refused; version conflict; reset needs auth only
  when loosening; broadcast sent; audit written first and failure blocks the change.
- `tests/unit/test_policy_gate.py`: each action id maps from real arguments (files actions,
  `browse_web` url vs search_query, shell assessments, CU categories); most-restrictive wins;
  `askFirst` gate card is task-scoped.
- `tests/regression/test_policy_never_blocks_execution.py`: with `never`, the tool's executor is
  never called, no `shell.run`/act is sent, even after a granted `request_permission`.
- `tests/unit/test_permission_store.py`: tamper → safe mode; symlink/0644 file refused; missing →
  defaults. Architecture tests still pass.

**Owner decisions.**
- `shell.in` at Ask First: today's behaviour (read-only commands run without a card) or card every
  command? The design detail says "Read-only commands like ls and git status included". This
  file assumes today's behaviour.
- `files.change`: keep `max_level: askFirst` (apply always cards; recommended), or allow Allow for
  direct single-file create/rename/copy only?
- `notes.del` max Allow (no host card today) or cap at Ask First?
- Show `web.dl` as unavailable, or hide it until a download action exists?

---

## R3. Always Allow rules with origin, uses and expiry

**UI need.** T11 Settings › Allowed Without Asking (exact action + place, came from, usage, inline
edit of "remove if unused", Remove with Undo toast, unused split out) and T05 "Edit in Settings"
landing on and pulsing the rule. Replaces `STUB(T11)` for `[AlwaysAllowRule]`.

**Today.** `ExactCommandAllowStore` (`adapters/tools/shell/allow_store.py`) keeps exact command
strings only (v1 `{"version":1,"commands":[…]}`, AAD `shell-allow:v1`). `shell.allow_list` /
`shell.allow_remove` (`adapters/tools/shell/ipc_handlers.py:60-85`, `composition.py:200-201`).
Only shell offers "always" (`plugin.py:529`); files apply never does (`changes.py:128`); computer
use has only task scope (`computer_use/guard.py:75-77`). Matching ignores the cwd. Nothing records
origin, uses or last use.

**Wire contract.**

`rules.list {}` → `{"rules": [Rule], "version": n}` where Rule is:

| Field | Type | Meaning |
|---|---|---|
| `id` | string | `rule-<uuid4>` |
| `tool` | `shell` | Only shell rules exist; others appear only if a tool later sets `offers_always`. |
| `verb` / `target` | string | `"Run"` / the exact command. |
| `scope` | string | `"in any folder"` today (matching ignores the cwd). |
| `approved_cwd` | string? | cwd at approval, display only. |
| `origin` | `{task_id?, title?, approved_at_ms}` | `title` is the owner's prompt for that task (R5), never model text. Migrated v1 rules: `{approved_at_ms: null}`. |
| `uses` / `last_used_ms` | int / int? | Counted on each allow-store match. |
| `remove_if_unused` | `never \| days30 \| days90` | |
| `stale` | bool | Unused for ≥ 30 days (the "Not used in 31 days" split). |

`rules.update {id, remove_if_unused}` → Rule. Only expiry can change: no target or scope
editing, because every scope edit in the design ("in any folder under ~/Code") widens a rule.
`rules.remove {id}` → `{"removed": true, "restore_token": "…", "restore_until_ms": …}`; removal
is immediate (a tightening). `rules.restore {restore_token}` → Rule: re-instates exactly the
removed record. Token: single use, 10 s, in memory, bound to the client address.
`shell.allow_list` / `shell.allow_remove` keep working on the same store.
Broadcast `rules.changed {version}`. `approval.resolved.rule_id` (R1) names a rule just created.
Errors: `not_found`, `expired` (token), `invalid_params`, `store_unavailable`.

**Backend design.**
- Store v2: `{"version":2,"rules":[{id, command, approved_cwd, origin, uses, last_used_ms,
  remove_if_unused, created_at_ms}]}`, AAD `shell-allow:v2`. The loader accepts v1 (AAD v1) and
  writes v2 on the next save; `is_allowed`, `add`, `remove`, `list` keep their signatures
  (`add(command, *, origin, cwd)` gains keywords).
- `is_allowed` treats a rule past its unused window as absent (fail closed) and drops it on the
  next save; audit `rule_expired`.
- Use counting: `record_use(command)` increments in memory and flushes at most every 30 s and at
  shutdown. Lost counts only make a rule look older, which can only expire it earlier.
- Contracts: `AlwaysAllowRule` frozen dataclass and a `RuleStore` port; core
  `core/use_cases/manage_rules.py` owns the handlers; the shell store remains the adapter. Wire
  in `register_shell` (`composition.py:126-213`).

**Security.** Nothing over IPC adds a rule or widens one (only an owner "Always" answer on a card
adds; `ipc_handlers.py` rule kept). Restore re-instates only the exact record the owner removed
seconds ago from the same connection. Owner decision below on whether restore needs owner auth.
Audit `rule_changed {id, field, from, to}`, `rule_removed {id, command_sha256}`,
`rule_restored {id}`, never the command text. The UI must NOT add, rename or re-scope rules, keep a
local rule list (C4), or offer Always Allow when `offers_always` is false (C17).

**Tests.** Extend `tests/unit/test_shell_allow_store.py` (v1→v2 migration, AAD mismatch → empty,
expiry, use flush, tamper). New `tests/unit/test_rules_ipc.py` (list/update/remove/restore,
token single-use, TTL, other client refused). `tests/regression/test_rules_no_ui_add.py`: no
method adds or widens; `rules.update` with `target`/`scope` keys ignored or refused.

**Owner decisions.** (a) Bind shell rules to `approved_cwd` (narrower than today) so the scope
column can say "in ~/Code/…"? (b) `rules.restore` without owner auth (design: plain Undo toast) or
with it?

---

## R4. Plan review: per-op reasons, include/exclude, revise, approve

**UI need.** T04 Plan Review 1b (folders sidebar with tri-state checkboxes, two-line change
list, inspector with "why", Trash → high risk + Touch ID, Cancel/Approve, revise in words). Feeds
`RunEvent.planReady(planID:changeCount:)` and replaces `STUB(T04)` (C18).

**Today.** `files propose` builds and stores a plan (`changes.py:54-96`, `plan.py`; in-memory
store, TTL 600 s, max 50, `adapters/storage/in_memory_plan_store.py:27-40`) and returns
`{plan_id, summary, diff_lines, ops}` only inside the tool result. In Plan Mode the orchestrator
sends `StatusUpdate.plan_ready` with text `"Plan ready: <id>"` (`orchestrator.py:2414-2440`). A
follow-up prompt that matches `_PLAN_MODE_APPROVAL_PATTERN` (`state_machine.py:542-552`) switches
the turn to Direct (`orchestrator.py:645-663`); the model then calls `files apply`, which raises the
digest-pinned T0 card (`changes.py:111-131`, `plugin.py:189-215`, `requires_owner_auth=False`
at `changes.py:129` even for deletes). There is no per-op reason, no exclusion and no structured event.

**Wire contract.**

Request-scoped `plan.ready` (also `plan.updated` after an exclusion):

| Field | Type | Meaning |
|---|---|---|
| `plan_id`, `digest` | string | `digest` = the same sha256 `review()` computes. |
| `task_id`, `session_id` | string | |
| `ops[]` | `{op_id, op, src, dest, overwrite_policy, why, why_source}` | `op_id` = `"op-<source_index>"`, stable across updates. `why` ≤ 300 chars, `why_source: "model"`. |
| `counts` | `{move, rename, copy, delete, overwrite}` | |
| `risk`, `requires_owner_auth` | string, bool | As the apply card will have them. |
| `expires_at_ms` | int | Plan store TTL. |

`files.plan_update {session_id, plan_id, digest, excluded_op_ids: [string]}` →
`{"plan_id": "plan-…", "digest": "…", "superseded": "plan-old", "ops": […], "counts": {…}}`.
- Only removes ops. It never adds, edits or reorders. Excluding every op → `invalid_params`
  (the UI cancels instead).
- `digest` must match the current plan → else `version_conflict`. Unknown/expired → `not_found`.
  A plan of another session → `not_owner`.
- The old plan is deleted and recorded as superseded; `files apply` on it fails with
  "This plan was revised by the owner; use plan_id=<new>".

`prompt` gains optional `plan_ref {plan_id, digest, intent: "approve" | "revise"}`:
- `approve`: prompt text is host-fixed (`"Approve the plan."`). The host sets the state machine's
  auto-execute flag only if `plan_id` is the session's live plan and `digest` matches; the regex
  is not consulted. The turn then follows the existing approval → apply path and the model's
  `files apply` raises the T0 card as today.
- `revise`: the owner's words are the prompt; the turn is forced to Plan Mode as a follow-up, the
  host adds `[PLAN_REVISION] plan_id=<id>, <n> changes` as context, and auto-execute is forced
  **off** even if the words match the approval regex.
- Missing `plan_ref` = today's behaviour.

**Backend design.**
- Schema: add optional `why` (string, maxLength 300) to `schemas/files.json` `ops.items`
  (`additionalProperties: false` today, so it must be declared). `FilePlanBuilder` carries it.
  Sanitise for display with `changes._display` rules (escape `Cf` characters, control chars).
- `FileChanges.subset(plan_id, digest, excluded)` (adapter): re-runs `FilePlanBuilder` on the kept
  ops (re-validates every path against the current roots, R10), copies the **original** snapshot
  entries for kept paths (so a file changed since the first proposal is still caught at apply,
  `changes.py:139-142`), stores the new plan, deletes the old. Owner `session_id` is stored with
  the plan at propose time.
- Core: the plan-ready branch (`orchestrator.py:2414-2440`) also emits `plan.ready` from the
  structured `execution["output"]`; `plan_ref` handling sits where `plan_mode_auto_execute` is
  computed (`orchestrator.py:645-648`). `files.plan_update` is a core use case calling a
  `FilePlanPort` (contracts) implemented by the files plugin and wired in `composition.py`.
- Trash → Touch ID: `FileChanges.review` sets `requires_owner_auth=True` whenever the plan has a
  `delete` or `overwrite` op (a tightening that matches C1's delete category).

**Security.** The state machine is not short-circuited (C18): approve still runs approval → apply,
and the T0 card is still digest-pinned and the only thing that applies. `plan_update` can only
shrink a plan, re-validates paths and keeps the original change-detection snapshot. `why` is
model text, display only, never in the card's `detail`. `revise` text is owner text treated like
any prompt and can never auto-execute. Audit `plan_updated {old, new, excluded, digest_prefix}`
and `plan_ref {request_id, plan_id, intent}`. The UI must NOT call `files apply`, edit op fields,
or send `approve` for a plan whose digest it hasn't shown.

**Tests.** `tests/unit/test_files_plan_update.py` (exclude only, new digest, superseded apply
refused, original snapshot kept, path re-validation, other session refused, empty refused).
`tests/unit/test_plan_events.py` (`plan.ready` fields, `why` sanitised and schema-limited).
`tests/regression/test_plan_ref_state_machine.py` (approve with stale digest does not execute;
revise matching "yes" does not execute; apply still needs the T0 card; delete plans require owner
auth). Update `tests/unit/test_files_approval_card.py`.

**Owner decision.** One click or two? Strict (default here): Plan Review Approve sends
`plan_ref approve`, then the T0 card appears and must be answered. Alternative: a digest-bound
pre-approval — Approve sends `owner_authenticated` with the digest, the host keeps it for ≤ 120 s
and consumes it as the answer to the next apply card with the identical digest (audited
`plan_review_preapproved`). Safer to start strict.

---

## R5. Per-task journal, receipt and undo

**UI need.** T10 Receipt in three places (end of timeline, notification card, window with Task
History), tabs Changes / Commands / Approvals / Created / Usage, undo per file / folder / all,
"Can't undo" with the reason (C9). T01 `Journal` (a read model only, C9) and `ReceiptBuilder`
(builds the sentence from counts only). Replaces `STUB(T10)`/`STUB(T01)` for `TaskReceipt`,
`FileOperation`, `CommandRecord`, `ApprovalRecord`, `CreatedItem`, `Problem` and
`RunEvent.finished(TaskReceipt)`.

**Today.** `OperationJournal` (`core/reliability.py:621-632`) appends plaintext JSONL of
before/after events for every files mutation to `memory_root/reliability/operation_journal.jsonl`
(`main.py:307`), with no task id. `UndoStore` (`adapters/tools/files/undo.py:68-92`) keeps up to
200 in-memory records for 1 h (monotonic clock), bound to a fingerprint, and only direct changes
create them (`changes.py:198-236`); plan applies return per-op `results` (src, dest, `trash_path`)
with no undo record (`operation_engine.py:560-640`). `reverse()` (`changes.py:238-268`) validates
the current path against the allowed roots, so a trashed item (in `~/.Trash`) can't be put back.

**Task identity.**
- `task_id = "task-<uuid4 hex>"`, minted by the backend when a `prompt` (or `shell.rerun`, R8)
  starts. One task per request. Neither the model nor the UI chooses it.
- Relation: `request_id` = the JSON-RPC `id` of that prompt (client-chosen, unique while in
  flight, reused ids allowed later); `session_id` = the chat. A Plan Mode approval turn is its own
  task with `parent_task_id` = the planning task and `plan_id`; its receipt title is inherited.
- `title` = the owner's root prompt, first line, ≤ 80 chars (owner text, stored encrypted).

**Wire contract.**

Request-scoped `task.started {task_id, parent_task_id?, request_id, session_id, title, mode,
deep_think, started_at_ms}`; `task.updated {task_id, task_seq, counts}`;
`task.finished {task_id, outcome, counts, usage}`. The final `result` gains `task_id`.

`task.list {session_id?, before_ms?, limit≤100}` → `{"tasks": [{task_id, title, outcome,
started_at_ms, ended_at_ms, counts}]}`.

`task.receipt {task_id, check_undo?: bool}` →

| Field | Type | Meaning |
|---|---|---|
| `task_id`, `title`, `outcome`, `started_at_ms`, `ended_at_ms` | | Outcome is computed by the host (below). |
| `counts` | `{moved, renamed, copied, trashed, created, skipped, failed, kept, folders, undone, undo_eligible, steps_run}` | The **only** input to `ReceiptBuilder`'s sentence. |
| `problems[]` | `{id, kind, step, code, text}` | `text` from host templates keyed by `code` (`locked`, `not_found`, `permission`, `lost_access`, `trash_failed`, `changed_since_plan`, …) plus the path. |
| `operations[]` | `{op_id, kind: move\|rename\|copy\|trash\|create, source, destination, status: done\|skipped\|locked\|kept\|undone\|cantUndo, note, undo: {state, until_ms, reason}}` | `undo.state`: `available \| expired \| changed \| occupied \| restarted \| not_undoable \| unknown`. |
| `commands[]` | `{run_id, command, cwd, exit_code, duration_ms, status, note}` | |
| `approvals[]` | `{approval_id, risk, what, decision, via_owner_auth, at_ms}` | `what` = the card `title`. |
| `created[]` | `{name, location, detail, kind: note\|folder\|file, ref}` | Note names are the note's stored title. |
| `usage` | R6 | |

`check_undo: true` re-fingerprints undoable ops (bounded to 2 s, then `unknown`).

`files.undo {task_id, op_ids: [string] | "all"}` →
`{"results": [{op_id, status: "undone" | "cant_undo", reason}], "outcome": "undone" | …}`.
Ops are undone newest first, sequentially, each through `FileChanges.reverse` under
`changes.lock`. Errors: `not_found`, `busy` (task still running), `invalid_params`.

Outcome rules (host): `stoppedByYou` if the owner cancelled; `failed` if the task ended on an
error or a tool failure with nothing done after it; `partlySucceeded` if any op is skipped or
failed and some succeeded; `undone` once every undo-eligible op is undone; else `succeeded`. A task
with no `finished` record at startup becomes `failed` with problem `interrupted`.

**Backend design.**
- Contracts: `contracts/types/task_journal.py` (frozen `TaskRecord`, `FileOpEntry`,
  `CommandEntry`, `ApprovalEntry`, `CreatedEntry`, `TaskCounts`); port
  `contracts/ports/task_journal.py` `TaskJournalPort` (`start`, `append`, `finish`, `get`,
  `list`, `purge_before`, `delete_all`). Counts and outcome are computed in
  `core/services/receipt_builder.py` (pure, Ring 1).
- Adapter: `adapters/storage/receipt_store.py` on `SealedDocument`: one file per task
  (`AIAgent/receipts/<task_id>.bin`, AAD `receipt:v1:<task_id>`) plus `index.bin`; per-task lock;
  appends batched (flush every 20 entries, on approval/finish, and at shutdown); caps 2,000 ops,
  500 commands, 500 approvals per task (overflow counted, `truncated: true`).
- Recording points (all host data, never model text):
  - orchestrator: `start` at prompt start, `finish` in the final/timeout/cancel paths
    (`orchestrator.py:2480-2580`, `infrastructure.py` prompt timeout);
  - files: the orchestrator journals the engine's structured `results` after each files call;
  - undo refs: `FileChanges.apply` registers an `UndoStore` record per successful op
    (move/rename → original = src; copy → trash the copy; delete → `trash` record, original = src,
    path = `trash_path`) and returns them in a host-only `_host.undo_refs` field that the
    orchestrator strips before `_format_tool_execution_output` builds the model's text;
  - shell: `ShellToolContext.journal` callback from the plugin's decision/done points
    (`plugin.py:360-385`);
  - approvals: `IPCApprovalPort` gets a `journal` callable (request_id → task_id map) at
    composition;
  - notes created by `manage_notes`, folders by `create_folder`, copies by R9.
- `UndoStore`: same semantics and window (1 h, fingerprint-bound). Add `trash` put-back to
  `reverse`: the source must be inside one of the engine's trash candidates
  (`operation_engine.py:151-163`), the destination is validated with `self.path(...,
  exists=False)` against the current roots and must be empty. Raise the 200-record cap (owner
  decision). Records die with the process: after a restart `undo.state` is `restarted`.
- Keep `OperationJournal` as the low-level crash record; add `task_id` to its events via a
  `ContextVar` set by the orchestrator (no signature change).
- Composition: build the store in `main.py` beside `operation_journal` (`main.py:301-313`); pass
  the port to the orchestrator, approval wiring, shell wiring and a new
  `core/use_cases/manage_tasks.py` (handlers `task.list`, `task.receipt`, `files.undo`).

**Security.** Undo goes through the same sandboxed engine: `_path_security` on every path, the
fingerprint check, `overwrite_policy="fail"`, trash-only deletion (undoing a copy or create moves
it to the Trash, never unlinks), and the expiring window (C9: no "no-expiry" promise). The
receipt's sentence comes from counts only. Receipts are encrypted at rest and separate from the
audit log, which is unchanged. Undo is owner-initiated over the authenticated connection; it gets
no T0 card (C9 makes it a backend IPC call), and "Undo All" confirmation is the UI's. Audit
`files_undo {task_id, requested, undone, refused}`. The UI must NOT move files, compute undo
eligibility itself (`Journal.canUndo` reads `undo.state`), or build receipts from model text.

**Tests.** `tests/unit/test_receipt_store.py` (seal, tamper → task unreadable not crash, caps,
batching, interrupted task), `tests/unit/test_receipt_builder.py` (all five outcomes; counts match
the `Receipt.copy.md` sentences' inputs), `tests/unit/test_files_undo_ipc.py` (per-op, all, newest
first, expired, changed, occupied, restarted, trash put-back), `tests/unit/test_task_events.py`.
`tests/regression/test_undo_sandbox.py` (an undo whose original is now outside the roots is
refused; put-back from a path outside the trash candidates is refused; never unlinks),
`tests/regression/test_receipt_no_model_text.py` (a model reply containing "Moved 900 files" never
changes counts or problems). Keep `tests/unit/test_files_changes.py` passing.

**Owner decisions.** Undo window and persistence: keep 1 h in memory (today) or persist undo
records with the receipt so undo survives a restart within the window? Raise the 200 cap to
e.g. 2,000? Store command text in receipts (needed for the Commands tab and R8; it is never in the
audit log)?

---

## R6. Token usage and steps per task

**UI need.** T10 Usage tab (`Usage {model, tokensIn, tokensOut, duration, stepsRun, stepsTotal,
mode, deepThink}`) and T02 timeline footer. Replaces `STUB(T10)`/`STUB(T02)`.

**Today.** No usage anywhere. `GeminiClient._parse_response` (`gemini_client.py:961-1029`) keeps
`raw_response`, which has the SDK's `usage_metadata`, but nothing reads it. Computer use calls
`agent_step_generate` (`gemini_client.py:565-618`) and gets the raw response too.

**Wire contract.** Final `result` (and `task.finished`) gains:

```json
"usage": {"model": "gemini-2.5-pro", "tokens_in": 18342, "tokens_out": 1270, "tokens_thinking": 3100,
          "model_calls": 7, "duration_ms": 41200, "steps_run": 6, "steps_total": null,
          "mode": "direct", "deep_think": false}
```

`tokens_in` = sum of `prompt_token_count`, `tokens_out` = sum of `candidates_token_count`,
`tokens_thinking` = sum of `thoughts_token_count` (0 when absent). `steps_total` is null unless
known (R7). `ResultMessage.create` gets an optional `extra` mapping; old apps decode only `content`
and `tool_calls`.

**Backend design.** `_parse_response` adds `usage` (plain ints). Core
`core/services/usage_meter.py` (`UsageMeter` per task) sums every model call in
`orchestrator.py:1022-1056` and the continuation retries; the computer-use session reports per-call
usage through a `usage_sink` callable (contracts type) passed at launch, so the package stays
inward-only. Stored in the R5 receipt.

**Security.** Counts only, no text. Nothing new is sent to Google.

**Tests.** `tests/unit/test_usage_meter.py` (sums across turns, missing metadata → 0, CU calls
included, result shape). Golden tests in `tests/golden/` that snapshot `result` need regenerating
only if they include the new key.

**Owner decision.** None.

---

## R7. Steps and corrections for normal prompts

**UI need.** T02 Timeline v2 + Composer: "Step 3 of 6", step rows (`StepNode`), blue "You" nodes
for corrections while running, "tell it what to change" while waiting. Replaces `STUB(T02)` for
`RunEvent.stepStarted/stepUpdated` and the composer's send-while-running.

**Today.** Only `status` updates and `tool_call` cards. Steering exists only for computer use
(`computer.steer`/`computer.feedback`, `infrastructure.py:954-1003`, `live_session.py:651-690`,
bounded 1–4,000 chars, idempotent by `feedback_id`).

**Wire contract.**

Request-scoped `step.started` / `step.updated`:

| Field | Type | Meaning |
|---|---|---|
| `task_id`, `task_seq` | | |
| `step_id` | string | `"<task_id>-s<n>"` |
| `index` | int ≥ 1 | One step per executed tool call; model-only turns aren't steps. |
| `total` | int? | Null unless known (a plan apply knows its op count; computer use reports its own). |
| `title` | string | Host-templated from the tool and validated arguments, e.g. `Read “Syllabus.pdf”`, `Move 48 files`; argument values escaped like `_display` and cut to 80 chars. |
| `tool`, `name` | string | e.g. `files`, `read`. |
| `status` | `running \| waiting \| ok \| warn \| fail \| stopped \| denied \| notRun` | `waiting` while a card is pending. |
| `meta` | string | Host counts, e.g. `48 files · 0.3 s`. |
| `started_at_ms`, `duration_ms?` | int | |

`step.correction {task_id, steer_id, index, status: "queued" | "applied" | "dropped"}` places the
"You" node; the app already has the text it sent, so the backend does not echo it.

`prompt.steer {request_id, steer_id, text}` → `{"status": "queued"}`.
- `text` 1–4,000 chars; at most 8 queued per request; same `steer_id` + same text → same answer;
  same `steer_id` + different text → `invalid_params`.
- Errors: `not_in_flight`, `not_owner` (another client), `busy` with
  `data.use = "computer.feedback"` while a computer-use session runs in this request.

**Backend design.**
- Core: `core/services/steering.py` (`SteeringQueue` per request, created in `process_prompt`,
  dropped in `finally`); `PromptOrchestrator.steer(request_id, client_address, steer_id, text)`
  called by a new `infrastructure.handle_prompt_steer`, registered in `main.py`.
- Application point: at the top of each chain iteration (`orchestrator.py:997`) and right after a
  model response is parsed (`orchestrator.py:1065`). If a correction is queued, **the parsed tool
  call is not executed**: the host appends the model's turn plus a function response
  `{"ok": false, "error": "Not run: the owner sent a correction first."}`, then a user turn
  `[OWNER_CORRECTION] The owner said while you were working: "<text>"`, and asks the model again.
  A tool already executing finishes (never interrupted mid-mutation; Stop remains the way to halt).
- A pending card for this request is resolved as deny with `approval.resolved.decision =
  "steered"`, then the correction is applied.
- Steps: emit from the dispatch path where `ToolCallNotification.executing/success/failed` are sent
  today; `waiting` when the approval port or a confirmation future is pending.

**Security.** A correction is owner text with the same standing as a prompt: it is framed as the
owner's words, never as host instructions, and it can't approve anything: it never answers a card
(it only denies), never matches the Plan Mode approval regex or switches modes mid-prompt, never
changes policy, roots or levels. It goes through the same model safety and every later tool call
still meets every gate. Audit `prompt_steer {request_id, steer_id, chars, status}` (no text). The
UI must NOT send corrections to another client's request or use `prompt.steer` for computer use.

**Tests.** `tests/unit/test_step_events.py` (index monotonic, titles escaped, waiting state, total
null). `tests/unit/test_prompt_steer.py` (queued → applied, parsed call not executed, pending card
denied as `steered`, bounds, idempotency, wrong client, after finish).
`tests/regression/test_steer_cannot_approve.py` (correction "yes, approve" during Plan Mode doesn't
auto-execute; doesn't answer a T0 card with allow).

**Owner decision.** Should `total` be filled by asking the model for an outline up front (an extra
model call; titles would be model text shown as such)? Default here: no, show "Step 3".

---

## R8. Terminal re-run and persisted command history

**UI need.** T06 Terminal 1b: "This Task" and "Earlier" lists, Re-run (asks again with the bare
card), Copy, Open in Terminal. Replaces `STUB(T06)` for `CommandRecord` history and Re-run (C8).

**Today.** The backend forgets a run when it ends (`session_client.py:331,355`); the app's drawer
keeps it in memory. No re-run. The approval port needs an in-flight request
(`send_request_message(require_in_flight=True)`, `ipc_bridge.py:107-119`), and in-flight means
"registered in `active_prompt_tasks` and owned by the current asyncio task" (`ipc_bridge.py:63-74`).

**Wire contract.**

`shell.rerun {session_id, run_id}` → `{"accepted": true, "request_id": "rerun-<uuid>",
"task_id": "task-…"}`, returned **before** anything else is sent for that request id. Everything
after uses envelope `id = request_id`: the T0 card (`tool_call` with `approval_id`),
`approval.resolved`, `shell.run`/`stop`, `task.*`, then a final `result` with a host summary
(`Exit 0 · 1.2 s`, `Denied`, `Refused: …`). `cancel {request_id}` stops it like a prompt.
Errors: `not_found` (run not in retained receipts), `not_owner`, `busy` (a prompt or another rerun
is running in this chat), `capability_missing` (no `shell` capability), `invalid_params`
(background runs can't be re-run).

`shell.history {session_id, before_ms?, limit ≤ 200}` → `{"commands": [CommandRecord]}` from the
R5 journal, newest first, with `task_id`. Output text is not kept.

**Backend design.**
- The re-run executes `ShellPlugin` with `{"action": "run", "command": <stored original
  command>, "timeout_s": <stored>}` and a `ShellToolContext` whose new field
  `origin = "owner_rerun"` makes `_approve` (`plugin.py:509-534`) skip `auto_read_only` and
  `allow_store` and always card. Classifier, plan, Plan-Mode rules, audit-before-act, sandbox
  grants and timeouts are the normal ones. The stored command is the model's original input, not
  the display form (sudo's `shlex.join` is display only, `shell-protocol.md` §2.1).
- It runs in the chat's current shell session and cwd; the card's reasons add
  `runs in <cwd> (first ran in <old cwd>)` when they differ.
- Core: `core/use_cases/shell_rerun.py` starts an `asyncio` task registered in
  `active_prompt_tasks` and `client_prompt_index` (same as `handle_prompt`), with a start gate so
  the RPC result goes out first. Wired in `register_shell`.

**Security.** C8: the UI sends only `run_id`; the command bytes come from the backend's encrypted
journal; every re-run is freshly classified and always carded (never satisfied by the allow
store); sudo and outside writes still require owner auth; `ShellApprovalLatch` semantics are
unchanged because the app still runs only what `shell.run` sends. Audit: `shell` decision record
with `decision: "rerun_once" | "rerun_deny"` plus `rerun_of`. The UI must NOT spawn a process,
prime the latch, edit the command, or paste it into Terminal ("Open in Terminal" only opens a
window at the cwd).

**Tests.** `tests/unit/test_shell_rerun.py` (card even for `ls`; allow-store hit still cards;
deny sends no `shell.run`; RPC result precedes the card; cancel; busy; background refused; audit).
`tests/regression/test_rerun_ui_cannot_supply_command.py` (extra `command` param ignored). Add the
rerun card to `tests/fixtures/shell/protocol/` and `docs/shell-protocol.md` §5.

**Owner decision.** Re-run in the session's current cwd (default) or `cd` back to the recorded cwd
first (a second command the card must show)?

---

## R9. Document Q&A with page citations; edits saved as a copy

**UI need.** T09 Document viewer 1a: chat reads only this file, says which pages it read and when
the answer isn't there; answers carry page links that scroll and highlight; "Ask About This" on a
selection; proposed edits dashed + "Proposed"; Allow saves a copy next to the original, Deny
discards (C12). Replaces `STUB(T09)` for `DocCitation(page, passageID)` and proposed edits.

**Today.** `prompt.input_paths` (validated with `_normalize_path`, `infrastructure.py:469-516`) only
adds a `[USER_SELECTED_PATHS]` hint (`orchestrator.py:891-899`). Readers paginate: PDF = physical
page (`read/pdf.py`), DOCX = 50-block chunks, XLSX = 100-row chunks, PPTX = slides
(`read/office.py`). No citations; no edit path.

**Wire contract.**

`prompt` gains `doc_context {path, selection?: {page, text ≤ 2000}}`. The host validates `path`
like `input_paths` (allowed root, exists, a readable kind) and for this request:
- restricts the toolset to `files` `read`/`info` **on exactly that path** and `files edit_copy`;
  no `find`, `browse_web`, `shell`, `computer_use`;
- adds a system addition asking for citations as `⟦cite p=<page>⟧“<exact quote>”⟦/cite⟧`.

Final `result` gains:

```json
"doc": {"path": "/Users/me/Documents/Syllabus-PHYS210.pdf", "pages_read": [1, 4],
        "citations": [{"n": 1, "page": 4, "passage_id": "p4-3f9a1c0b7d2e", "quote": "Late labs lose 10% per day"}],
        "dropped_citations": 0, "answer_found": true}
```

- A citation is kept only if its normalised quote (whitespace collapsed, case kept) occurs in the
  text the host extracted for that page **during this request**; others are removed from the text
  and counted in `dropped_citations`. Markers become `[n]`.
- `passage_id = "p<page>-" + sha256(normalised quote)[:12]`; the app highlights by searching
  `quote` on `page` (PDFKit).
- `answer_found` is false when no citation survived **and** the model used the host-provided
  phrase for "not in this document" (otherwise true with zero citations).
- For non-PDF kinds `page` is the reader's page (chunk or slide), stated as `page_kind:
  "chunk" | "slide" | "pdf_page"`.

Edits: new model action `files action=edit_copy {path, edits: [{find, replace, page?, why?}]}`
(schema: ≤ 50 edits; `find` 1–2,000 chars; `replace` ≤ 4,000; `why` ≤ 300). The host:
1. validates the path (allowed root, R10 `readWrite` for the destination folder), requires each
   `find` to occur **exactly once** in the document text, fingerprints the original;
2. computes the destination `<stem> (edited).<ext>` beside the original (then ` (edited 2)` …,
   created with `O_EXCL`);
3. emits request-scoped `doc.edit_proposed {edit_id, task_id, path, copy_path, edits: [{n, page,
   find, replace, why}], approval_id}` and raises the T0 card (`title: "Save an edited copy"`,
   `detail`: the destination and each `find → replace` escaped with `_display`, `risk: medium`,
   `offers_always: false`, `requires_owner_auth: false`);
4. on `once`: re-checks the original's fingerprint, writes the copy (journalled as `created`, undo =
   trash the copy); on anything else writes nothing. Emits `doc.edit_resolved {edit_id, status:
   saved | discarded | failed, copy_path?}`.
The summary's "`doc.propose_edit`" is realised as this model action plus the two events rather
than a UI method, because the UI must never originate a write (C12). Deny on the card is the
viewer's "Deny".

**Backend design.**
- Contracts: `DocContext`, `Citation` (frozen) in `contracts/types/documents.py`; `PageTextCache`
  port (per request, ≤ 200 pages, ≤ 2 MB).
- Core: `core/services/citations.py` (marker parsing, verification, renumbering) applied to the
  final answer in the result path (`orchestrator.py:2555-2575`); tool restriction through the
  mode handler's `filter_active_tools` pattern (`adapters/modes/plan/handler.py:49-60`).
- Adapter: `FilesPlugin` gains `edit_copy` (in `changes.py`, under `changes.lock`, using
  `FileChanges.path`), formats in v1: `.txt`, `.md`, `.csv`, `.rtf` text runs, `.docx` paragraph
  runs via python-docx. PDFs: see owner decision. The reader fills the page cache via a
  request-scoped `ContextVar`. Add a `system_prompt.py` routing entry for `edit_copy` (the routing
  convention: new actions need one or the model won't pick them).

**Security.** The model can only *propose*; the write happens only after the owner's T0 answer to
that exact copy, inside allowed roots, never over the original or any existing file, journalled
and undoable through the Trash. Citations are host-verified against text the host itself
extracted, so the model can't fabricate a page link. `doc_context` only narrows the toolset. The
selection text is owner text. Audit: the existing files records plus `doc_edit {path, copy_path,
edits, decision}` (paths only, never edit text). The UI must NOT write files, apply edits locally,
or show unverified citations as links.

**Tests.** `tests/unit/test_doc_citations.py` (verified kept, fabricated dropped, unread page
dropped, renumbering, passage id stable). `tests/unit/test_files_edit_copy.py` (exact-once find,
destination naming, `O_EXCL`, original changed → refused, deny writes nothing, read-only folder
refused, outside roots refused). `tests/regression/test_doc_mode_scope.py` (other paths, `find`,
`browse_web`, `shell` refused in doc mode). Update `tests/unit/test_files_permission_verbs.py` for
the new action.

**Owner decisions.** PDFs: offer no edits, or save the edited text as `<name> (edited).md` beside
the PDF? Limit citations to PDFs and slides in v1?

---

## R10. Folder access (Read Only / Read and Change)

**UI need.** T11 Settings › Folders (list, mode per folder, Add Folder, Always Blocked) and T12
First run "Folders" step (none pre-granted). Replaces `STUB(T11)`/`STUB(T12)` for
`[FolderAccess]` and makes `PermissionStore.isBlocked(url)` display-only (C10).

**Today.** `Config.allowed_roots` comes from `AI_AGENT_ALLOWED_ROOTS` or defaults to `[home]`
(`config.py:53-59,213-218`) and is copied by value at startup into the files plugin, its
`FileChanges`, `FilePlanBuilder`, `FileOperationEngine`, `FileFinder` (`composition.py:30-38`,
`plugin.py:108-121`), the shell client and plugin (`composition.py:165-189`), computer use's
`ComputerShellContext` (`composition.py:203-211`) and the prompt's `input_paths` check
(`infrastructure.py:497-500`). There is no read-only mode, and with the default `[home]` the files
tool can read `~/.ssh` or `~/Library` by path (the scanner only skips them in `find`,
`scan.py:257-260`). `grant_folder_access` is an iOS device tool and must not be reused.

**Wire contract.**

`folders.list {}` →

```json
{"version": 4, "store_state": "ok",
 "folders": [{"path": "/Users/me/Downloads", "display_path": "~/Downloads", "mode": "readWrite",
              "added_at_ms": 1761200000000, "source": "owner"}],
 "blocked": ["~/Library", "~/.ssh", "Keychains"], "ceiling": null}
```

`source`: `owner | env | migrated`. `ceiling`: the env roots when `AI_AGENT_ALLOWED_ROOTS` is set
(owner decision), else null.

| Method | Params | Auth | Notes |
|---|---|---|---|
| `folders.add` | `path, mode, owner_authenticated` | always | absolute, existing directory, resolved; not blocked; inside `ceiling` if set |
| `folders.set_mode` | `path, mode, owner_authenticated?` | only for `readOnly → readWrite` | |
| `folders.remove` | `path` | none | a tightening; takes effect for the next path check |

All return the full list. Broadcast `folders.changed {version}`. Errors: `blocked_path`,
`not_found`, `owner_auth_required`, `invalid_params` (not a directory, a symlink root, `/`, home's
parent), `version_conflict`, `store_unavailable`.

Effective mode of a path = the mode of the longest matching folder (so `~` read-only with
`~/Downloads` read-and-change works).

**Backend design.**
- Contracts: `RootsSnapshot(version, read_roots, write_roots, blocked)` (frozen) and
  `RootsProvider` port (`snapshot()`), plus `FolderStore` port.
- `_path_security.normalize_user_path` gains `blocked` and an `access: "read" | "write"`
  parameter; `path_within_roots` checks the blocked list first. Every consumer takes a
  `RootsProvider` instead of a list and reads a snapshot **per operation**: files read/find/info
  use read roots; propose/apply/direct/undo/edit_copy use write roots (`FileChanges.apply`
  already re-validates each path at apply, `changes.py:139-142`, so a removal stops a pending
  apply). The shell sends write roots as `allowed_roots` per run (`shell-protocol.md` §2.1 already
  recreates a chat's shell when they change); writes into a read-only folder therefore classify
  as outside writes (high risk, owner auth). Computer use's shell context takes the provider.
- Backend always-blocked (enforced, a tightening): `~/Library` (incl. Keychains and the app's own
  data under `~/Library/Application Support/AIAgent`), `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config`,
  the audit log directory (`config.py:44`), `/System`, `/Library`, `/private`.
- Adapter: `adapters/storage/folder_store.py` (`SealedDocument`, AAD `folders:v1`). Migration on
  first start without a file: existing installs (a `memory.db` exists) are seeded from the current
  `allowed_roots` as `readWrite` (`source: migrated`), so nothing changes for them; fresh installs
  start empty and onboarding adds folders.
- Fail closed: a damaged file → no roots (every file tool refuses) and `store_state: damaged`;
  only `folders.add` with owner auth rewrites it.
- Core: `core/use_cases/manage_folders.py`; composition builds the provider once and passes it to
  `_build_strict_tool_executor`, `register_shell`, the infrastructure handlers and computer use.

**Security.** Enforcement stays in `_path_security.py` (C10); the UI's list and `isBlocked` are
display only. Adding or widening needs owner auth; removal and narrowing are instant. Blocked
paths can't be added and are refused at every check, including through symlinks (resolution
happens before the check, as today). The model has no folder method. Audit `folders_changed
{action, path, mode, owner_authenticated, version}`. The UI must NOT write roots to UserDefaults
or files (C4), or pass security-scoped bookmarks to the backend as authority.

**Tests.** `tests/unit/test_folder_store.py` (migration paths, tamper → empty, symlink file
refused). `tests/unit/test_folders_ipc.py` (auth matrix, blocked, ceiling, longest match).
`tests/unit/test_roots_provider_propagation.py` (removal visible to files, shell run payload,
`input_paths`, CU shell without restart). `tests/regression/test_readonly_roots.py` (read-only
folder: read ok, propose/apply/rename/edit_copy refused, shell write classified outside).
`tests/regression/test_always_blocked.py` (`~/.ssh/id_ed25519` read refused even under a home
root). Extend the path-traversal suites in `tests/unit/`.

**Owner decisions.** (a) If `AI_AGENT_ALLOWED_ROOTS` is set, is it a ceiling for UI-added folders
(recommended: secure defaults need explicit env opt-in) or ignored once a store exists?
(b) Seed existing installs with today's `[home]` (no behaviour change) or force them through the
Folders step once?

---

## R11. Note tags, groups, ordering, source task

**UI need.** T08 Notes 1b: list grouped by course/project, tag chips, search, drag reorder and
regroup, reader with type chip, tags and a "From:" task link. Replaces `STUB(T08)` for
`NoteItem.tags/group/kind/fromTaskID` and ordering.

**Today.** `notes` table has `title` (plain), `content_enc`, `workspace_kind`, `tab_order`,
`is_pinned`, `source` (`memory/store.py:306-321`; migration map `414-427`). Tags exist only as a
`<!-- tags:… -->` comment the `manage_notes` handler writes into content
(`adapters/tools/manage_notes/handler.py:28-35`). `notes.list` and `notes.update` are per session
(`core/use_cases/manage_notes.py:63-97,194-277`).

**Wire contract.**
- `notes.list` / note payloads add `tags: [string]`, `group: string | null`, `kind: string | null`
  (`manage_notes` `note_type`), `from_task_id: string | null`.
- `notes.update` accepts `tags` (≤ 20, each 1–40 chars, trimmed, case-insensitively unique) and
  `group` (≤ 60 chars or null). `kind` and `from_task_id` are host-set and ignored on update.
- `notes.reorder {session_id, note_ids: [string]}` → the list with new `tab_order` (pinned and the
  session pad keep their rules).
- `notes.list_all {limit ≤ 500, before_updated_at?}` across sessions, if the panel is global
  (owner decision).
- Existing `notes` broadcast events carry the new fields; old apps ignore them.

**Backend design.** Add `meta_enc TEXT NOT NULL DEFAULT ''` (session DEK, AAD `note_id|meta`)
holding `{tags, group}`, plus plain `kind TEXT` and `from_task_id TEXT` through the existing
column-migration map. On read, an empty `meta_enc` with a leading tags comment yields those tags
(lazy migration; content untouched). `manage_notes` writes its `tags` argument to the column too;
`from_task_id` is set by the host from the R5 task when the agent creates a note. Handlers stay in
`core/use_cases/manage_notes.py`; storage changes in `memory/store.py`.

**Security.** Tags and groups are encrypted at rest like content. The model can set tags only
through the validated `manage_notes` schema; it can't set `from_task_id`. No change to the notes
image retirement or version history.

**Tests.** `tests/unit/test_notes_metadata.py` (round trip, limits, lazy tag migration, host-only
fields ignored, reorder). Keep `tests/unit/test_notes_image_retirement.py` green.

**Owner decision.** Are notes listed per chat (today) or across all chats in the redesign's panel?
Can the agent set `group`, or only the owner?

---

## R12. Privacy: keep receipts, delete history, audit status

**UI need.** T11 Settings › Privacy: "Keep task receipts" (30 Days / 90 Days / Forever), "Delete all
history" (confirm), audit log row (read-only status, C11). Replaces `STUB(T11)` on those rows.

**Today.** No receipts (R5). Audit retention prune exists (`audit_logger.py:427-469`,
`AI_AGENT_AUDIT_RETENTION_DAYS`, default 30). Sessions hard-delete with
`DELETE FROM sessions` (`memory/store.py:~1114`) and notes reference sessions with
`ON DELETE CASCADE` (`memory/store.py:319`).

**Wire contract.**
- `privacy.get {}` → `{"receipts_retention": "forever", "audit": {...}}`.
- `privacy.set {receipts_retention: "days30" | "days90" | "forever"}` → same. Shortening purges
  older receipts immediately (their undo stops).
- `history.delete_all {confirm: "delete"}` → `{"sessions": n, "receipts": m}`: deletes sessions and
  receipts, **never** the audit log and never notes.
- `audit.status {}` → `{"encrypted": true, "integrity_ok": true, "entries": 1234,
  "retention_days": 30}` (runs `verify_integrity_chain`, `audit_logger.py:403`).

**Backend design.** Retention lives in the R5 store's index (`SealedDocument`); a sweep runs at
startup and every 24 h (`TaskJournalPort.purge_before`). `history.delete_all` reuses
`session.delete_many` and `TaskJournalPort.delete_all`; to keep notes it must first re-home them
(see owner decision) because of the cascade.

**Security.** C11: no method disables, deletes or rewrites the audit log; the design copy
"Sessions, receipts and the audit log" must change to "Sessions and receipts" (T11). Audit
`privacy_changed` and `history_deleted {sessions, receipts}` are written before the deletion.
The UI must NOT offer an audit toggle or delete.

**Tests.** `tests/unit/test_receipt_retention.py`; `tests/regression/test_delete_history_keeps_audit.py`
(chain verifies after, entry count grows, notes survive).

**Owner decision.** "Notes are kept": move kept notes into a "Kept notes" chat before deleting
sessions, or switch sessions to soft delete? (Today the cascade would delete them.)

---

## Suggested build order

Dependencies: R1 → R3 (`rule_id` in `approval.resolved`); R5 foundation (`task_id`, journal) →
R4 events, R6 storage, R7 steps, R8 history, R9 created items, R11 `from_task_id`, R12; R10 →
R9 (write roots) and R2's `files.*` mapping; R2 needs R5's `task_id` for task-scoped gate cards.

| Phase | Items | Size | Why this order |
|---|---|---|---|
| 0 | §0 helpers: `SealedDocument`, `broadcast_lifecycle`, error `data.reason`, protocol doc + doc test | S | Everything persists or emits through these. |
| 1 | **R1** deadline + `approval.resolved`; **R6** usage (result only) | S + S | Independent, unblock T05/T10 quickly, no storage. |
| 2 | **R5** task id, journal, receipt, `files.undo` | L | The spine for R4, R7, R8, R9, R11, R12. |
| 3 | **R10** folders + `RootsProvider` + always-blocked | L | Security-critical refactor; land before new write paths. |
| 4 | **R2** levels + policy gate; **R3** rules v2 | L + M | Gate needs task scope (R5) and folder modes (R10). |
| 5 | **R7** steps + steer; **R4** plan events/update/plan_ref | M + M | Orchestrator loop changes; do them together to touch the loop once. |
| 6 | **R8** re-run/history; **R11** note metadata; **R12** privacy | M + S + S | Read from R5; small. |
| 7 | **R9** doc citations + `edit_copy` | L | Needs R5, R10 and the routing entry; most new model-facing surface. |

Each phase: `poetry run pytest`, `ruff check .`, `mypy agent_host` clean, architecture tests green,
the protocol doc examples and fixtures updated in the same change, and the matching UI `STUB(Txx)`
removed only after the method is in `features`.
