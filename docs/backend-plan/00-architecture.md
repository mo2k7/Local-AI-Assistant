# 00 · Architecture and decisions

Status: **accepted**, 2026-10-23. Owner decisions were taken in this design session and are recorded
as D-01…D-24 below. Chief architect: the redesign orchestrator.

This document binds every phase spec (`01-…` to `08-…`). A phase spec may add detail but may not
contradict a decision here. If implementation shows a decision is wrong, stop, write the problem
under "Proposed amendments" at the bottom of this file, and ask the owner. Never quietly diverge.

**Precedence:** `CLAUDE.md` (Security Invariants, rings, computer-use rules) > this file > the phase
spec > `handoff/requests/BACKEND.md` (the earlier design notes; superseded where they differ) >
code comments.

---

## 1. Goal

Make every redesigned surface fully functional by giving the backend the data and operations the
UI already codes against, without weakening any security invariant. At the end of phase 8:

- Every `STUB(Txx)` in `ui/AIAgentUI` (62 today, inventory in `handoff/status/STUBS.md`) is gone,
  replaced by a live path behind feature detection.
- Every new owner-facing loosening is protected by a verifiable owner signature (D-01).
- The audit log, path sandbox, schema validation, host-owned default-deny, trash-only deletion,
  computer-use guard and the shell sandbox work exactly as today or stricter.

Non-goals: new model capabilities beyond those named in D-21/D-22; cloud sync; multi-user; iOS
backend features (iOS UI code must keep compiling, nothing more).

---

## 2. The system as it is (read before designing anything)

- **Rings** (enforced by `tests/unit/test_architecture_rules.py`):
  - `agent_host/contracts` (types and ports; stdlib only)
  - `agent_host/core` (orchestrator, use cases, services; imports contracts only)
  - `agent_host/adapters` (tools, storage, IPC, LLM, modes)
  - the composition root (`agent_host/main.py`, `agent_host/composition.py`)

  Cross-adapter imports are forbidden (`test_no_cross_adapter_imports`). Code shared by adapters
  in different sub-packages lives in `agent_host/memory/` (precedent: `memory/crypto.py`).
- **IPC.** JSON-RPC 2.0 over a local WebSocket, authenticated with `auth.hello`. App requests have
  a `method`; backend messages have a `type` ∈ status / stream / tool_call / result / error /
  system. Lifecycle events are `system` messages `{event: "lifecycle", domain, action, payload,
  seq}` (`contracts/types/ipc_messages.py`). Handlers are registered in `main.py` (~line 788) and
  `composition.py` (shell). The `auth.hello` reply lists the registered handlers as `features`.
- **Approvals (T0).** `IPCApprovalPort` (`adapters/ipc_approval.py`) sends a pending `tool_call`
  carrying `approval_id`, `title`, `detail`, `reasons`, `risk`, `offers_always` and
  `requires_owner_auth`, then waits for `tool.confirm` (`core/handlers/infrastructure.py`). The
  wait is 60 s today (`main.py` `confirmation_timeout_seconds`); timeout, disconnect and failed
  delivery all deny.
- **Computer use** is a separate live protocol (`docs/computer-use-live-protocol.md`) with guard
  cards, real-click provenance and owner auth in the app. This plan changes it only by **adding refusals and checks** — P3 (per-act roots, generation
  pre-check, restart notice, optional `read_only_paths` on `act.shell`), P4 (`owner_policy` guard
  category for `computer.type`) and P8 (signed owner auth on owner-auth guard categories). Real-click
  provenance, the latch, sticky denials and ⌘⌥Esc never change.
- **Shell** (`docs/shell-protocol.md`). Ordinary commands run in `sandbox-exec`; the backend
  classifies them and cards risky runs. A-34 retains separately approved administrator commands
  outside the sandbox, with fresh owner authentication for each exact command. The allow store
  (`adapters/tools/shell/allow_store.py`) is AES-GCM-sealed, exact-command, and never approves sudo.
- **Files.** `adapters/tools/files/` handles propose → digest-pinned plan → apply (a T0 card), with
  trash-only deletion. `UndoStore` holds 1 h, in memory, for direct actions only.
  `OperationJournal` (`core/reliability.py`) is a plaintext crash journal.
- **Baseline.** `poetry run pytest` must be green before you start a phase. Record the pass/skip
  counts in the phase PR. Run `poetry install` first: the lock file now includes `trafilatura`
  and Playwright for `browse_web`.

---

## 3. Decision records

Each decision is final for this plan. "Owner" marks a decision the owner chose in session.

### D-01 · Owner authentication: asserted now, Secure Enclave signatures in phase 8 (Owner)
- **Phases 0–7.** Every new loosening method and every T0 card answer accepts today's trust:
  `owner_authenticated: true` (the JSON literal) on a request that arrives over the authenticated
  socket. For card answers, the request must also come from the connection that received the card.
- **Port from day one.** Every check goes through `contracts/ports/owner_auth.py`
  `OwnerAuthVerifier.verify(method, params, claim) -> OwnerAuthResult`. The first adapter is
  `AssertedOwnerAuth`. No handler reads `owner_authenticated` directly.
- **Phase 8** adds `SignedOwnerAuth`:
  - The app holds a P-256 key in the Secure Enclave with access control `.userPresence` (Touch ID
    or the login password).
  - It signs `{v:1, method, params_sha256, nonce, issued_at_ms}`. The nonce comes from
    `owner_auth.challenge`: single use, 60 s.
  - The backend verifies the signature with `cryptography`.
  - After phase 8, signed mode is the default (`AI_AGENT_OWNER_AUTH_MODE=signed`); `asserted` is an
    explicit env opt-in (secure defaults). Spec: `08-…`.
- **Why.** The UI waves must not stall. Putting every check behind one port turns phase 8 into an
  adapter swap, not a hunt through 15 handlers.

### D-02 · Approval wait 120 s, configurable, deadline on the wire (Owner)
- Default is 120 s. `AI_AGENT_APPROVAL_TIMEOUT_S` accepts 30–600 s; values outside the range
  clamp and log a warning.
- Every host-timed T0 card carries `expires_at_ms` and `timeout_ms`. The host stays the only party
  that times out (C3/C16). The files-apply wait is exempt from the prompt timeout, so a card can
  never outlive its prompt.
- Computer-use guard timeouts are unchanged (their own `timeout_s`).
- *Amendment A-1 (accepted from P1):* `request_permission` cards and the computer-use **task** approval
  share the same configurable window (default 120 s) but keep their current wire format — no deadline
  fields and no `approval.resolved`; only cards raised through the approval port carry them.

### D-03 · Task identity
- The backend mints `task_id = "task-" + uuid4().hex` when a `prompt` starts (also `shell.rerun`,
  D-14). Neither the model nor the UI chooses it.
- One task per request. A Plan Mode approval turn is a new task with `parent_task_id`.
- `task_id` is carried by a `contextvars.ContextVar` in `contracts/types/task_context.py` (stdlib
  only), set by the orchestrator, so deep code (journal, approval port, shell plugin) reads it
  without signature churn.

### D-04 · Receipts: encrypted, per task, built from host data only (Owner: 30 days, command text yes)
- Each task has a sealed receipt store entry (D-09) holding operations, commands (full text,
  encrypted), approvals, created items, problems, counts and usage.
- The receipt sentence is built from counts only, never model text (shared rule 8).
- Retention defaults to 30 days. The owner can choose 7 / 30 / 90 days or forever in Settings ›
  Privacy (R12). Purging runs at startup and every 6 h.
- Receipts are separate from the audit log. The audit log keeps lengths and SHA-256 only, and is
  never edited.

### D-05 · Undo persisted for 24 h, fail-safe fingerprint (Owner: 24 h)
- Undo records are written into the task's receipt entry and survive restarts.
- The window is 24 h of wall-clock time from the change, from an injected `Clock` port, never
  monotonic, because the window spans restarts.
- **Safeguard, mandatory for 24 h.** An undo acts only if the item is exactly as the task left it:
  - same `st_dev`, `st_ino`, `st_size` and `st_mtime_ns`, and same file type;
  - for regular files up to 256 MiB, the same SHA-256 recorded at change time;
  - for folders, the same immediate-child name set and count (capped at 10,000 entries, otherwise
    not undoable);
  - the original location is empty, inside the current **write** roots (D-07) and not blocked.

  Anything else reads `cantUndo` with a reason (`changed`, `occupied`, `expired`,
  `outside_roots`, `blocked`, `too_large`).
- Undo goes through the same sandboxed engine and never unlinks. Undoing a copy or a create moves
  the item to the Trash.
- Trash put-back (new): the source must be inside the engine's trash candidates and match the
  fingerprint.
- The cap is 2,000 undo records per task. Beyond that, ops are recorded but `not_undoable` with
  reason `cap`.

### D-06 · Notes survive history deletion (Owner)
- A migration changes the notes→sessions relationship from `ON DELETE CASCADE` to
  `ON DELETE SET NULL`. It is a SQLite table rebuild in one transaction, guarded by
  `PRAGMA foreign_key_check`. Note versions follow their note.
- Notes with `session_id NULL` live in the library: `notes.list_all` lists every note,
  `notes.list` keeps its per-session meaning.
- Memories still delete with their chat. The UI's confirm copy changes (C20 is resolved).

### D-07 · Folder access: owner-managed list, always-blocked set, env ceiling (Owner)
- A `RootsProvider` port serves a `RootsSnapshot(version, read_roots, write_roots, blocked)`.
  Every path check reads a snapshot **per operation**; nothing captures roots by value any more.
- Each folder's mode is `readOnly` or `readWrite`. The effective mode of a path is that of the
  longest matching folder.
- **Existing installs** (a `memory.db` exists) are seeded once from the current `allowed_roots`
  as `readWrite`, `source: migrated`. There is no behaviour change, except the blocked set below.
  **Fresh installs** start empty; setup adds folders.
- **`AI_AGENT_ALLOWED_ROOTS`, when set, is a ceiling.** A folder added in the app must be inside
  it, and the env can only narrow access.
- **Always blocked** (backend-enforced on every read and write, including through symlinks, since
  resolution happens first):
  - `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config`, `~/.kube`, `~/.docker`, `~/.netrc`,
    `~/.git-credentials`
  - `~/Library` (covers Keychains and the app's own data)
  - `~/.local/share/ai-agent` (the audit log)
  - the app's `memory_root` and its parent (if outside `~/Library`)

  `folders.add` refuses `/`, `/System`, `/Library`, `/private/etc`, `/private/var/db`, any
  ancestor of home, and any blocked path.

  Do **not** block `/private` as a whole: `/tmp` and `/var/folders` resolve there, and tests and
  temp workflows depend on it. (The earlier BACKEND.md list was wrong on this point.)
- **Hotfix ahead of R10.** Phase 0 enforces the always-blocked set inside `_path_security.py`
  immediately, before the folder store exists, because the files tool can read `~/.ssh` today.

### D-08 · Per-action permission levels with an execution-time gate
- The catalogue (18 actions, ids from `reference/Settings.logic.md`) is backend-owned data in
  `contracts`. Its floors are as in BACKEND.md §R2, with these resolutions:
  - `files.change`: max `askFirst`. Apply always cards.
  - `notes.del`: default `askFirst`, max `allow`.
  - `web.dl`: listed, `available: false`.
  - `computer.type` at Ask First: a new guard category, `owner_policy`. This is a computer-use
    protocol change, specified in phase 4.
- `PolicyGate` (core service) runs after schema validation and before execution:
  - `never` refuses with no side effects.
  - `askFirst` raises a task-scoped T0 card where the tool has no card of its own.
  - `allow` changes nothing, and host-mandatory cards remain.
  - Several matching actions → the most restrictive level wins.
- Damaged store → safe mode (`min(default, askFirst)`).
- **Shell (Owner): today's behaviour.** Under Ask First, commands the classifier proves read-only
  run without a card. `never` blocks all of them.

### D-09 · One sealed-file primitive
- `agent_host/memory/sealed_file.py` `SealedDocument(path, key, aad, max_bytes)` is extracted
  from `allow_store.py`. It does:
  - `O_NOFOLLOW` reads;
  - an owner / mode-0600 check;
  - a size cap;
  - AES-256-GCM;
  - atomic `os.replace` inside a 0700 directory;
  - fail-closed loads that return a typed `SealedLoad(state: ok | missing | damaged)`.
- Keys are purpose keys, `hmac(master, b"<purpose>-key:v1")`, for `permissions`, `rules`,
  `folders`, `receipts`, `privacy` and `owner-auth`.
- Every store migrates by an explicit `schema_version` field, never by guessing.

### D-10 · Events: broadcast vs request-scoped
- **Broadcast** (Settings-style state: `permissions`, `rules`, `folders`, `privacy`, `notes`) goes
  through `IPCBridge.broadcast_lifecycle(domain, action, payload)` and carries the global `seq`.
- **Request-scoped** (task, step, plan, approval, doc) uses the prompt's request id as the
  envelope id, has no global `seq`, and carries a per-task `task_seq` from 1, strictly increasing.
- Old apps ignore unknown domains; new apps ignore unknown actions.

### D-11 · Feature negotiation; the app must run against old backends
- The UI enables a surface only when its method or event family is in the `auth.hello` `features`.
  Nothing new goes into Swift's `requiredBackendFeatures`.
- Every phase removes its `STUB(Txx)` markers in the same PR that advertises the feature. The
  replacement Swift code keeps the honest unavailable state for older backends.

### D-12 · Plan approval: one click, digest-bound (Owner)
- `plan.approve {plan_id, digest, owner_authenticated?}` records a pre-approval that is:
  - single use;
  - valid 10 minutes;
  - bound to the exact `plan_id` + digest;
  - bound to the session.

  Owner auth is needed when the plan is high risk (delete or overwrite).
- The Plan state machine treats it as the approval transition, so it is **not** short-circuited
  (CLAUDE.md Gotchas); it's a new, explicit input to the same state.
- When the model then calls `files apply` with that exact digest, `IPCApprovalPort` satisfies the
  card from the pre-approval:
  - it still emits the card and a `resolved` event with `decision: "once"`,
    `via: "plan_review"`;
  - it still audits;
  - it still journals.
- Any other digest, an expired or used pre-approval, or another session → the normal card.
- `files.plan_update {plan_id, exclude_op_ids}` produces a **new** digest. Exclusion only; the UI
  can never add or retarget an op.

### D-13 · Corrections while running
- `prompt.steer {request_id, text}` queues owner text for the running task. It is applied at the
  next model turn boundary as an owner message tagged `[OWNER CORRECTION]`.
- A correction never approves anything. It may only deny a pending card, and only if the owner
  chose that in the UI (a separate `tool.confirm`).
- Audit records the length and SHA-256 only.
- Step events (`step.started` / `step.updated` / `step.finished`) carry a host index; `total` is
  sent only when the plan declares it (Plan Mode). Otherwise it is absent, never guessed.

### D-14 · Terminal re-run and history
- `shell.rerun {run_id}` creates a new task. It reruns the stored command through the **full**
  plugin pipeline: classification, policy gate (D-08), a **forced fresh card** whatever the allow
  store says (C8), the latch and the sandbox.
- `shell.history {before_ms?, limit}` reads from receipts (D-04).
- The app never spawns anything itself.

### D-15 · Rules: records v2, owner-removable, 30 s restore token (Owner)
- The allow store moves to records with `rule_id`, `tool`, `verb`, `target`, `scope`, `origin`,
  `created_at_ms`, `uses`, `last_used_ms` and `remove_if_unused`. The migration from v1 keeps
  every command and sets `origin: "migrated"`.
- `rules.remove` returns a `restore_token`: a single-use, random 128-bit value, valid 30 s, held
  in memory, bound to that exact record.
- `rules.restore {restore_token}` re-adds exactly that record. **There is still no way to add an
  arbitrary rule from the app.**
- Expiry ("remove if unused 30/90 days") is enforced by the backend at startup and every 6 h.

### D-16 · Usage
- Token usage comes from the Gemini client's response usage metadata, summed per task (prompt,
  candidates, thoughts). It is sent on the final `result` and on `task.finished`.
- If the provider doesn't report it, the fields are absent, not zero.

### D-17 · Privacy settings
- `privacy.get` / `privacy.set` hold: receipt retention (D-04), `memory_mode` default and
  "what's sent to Gemini" (read-only facts).
- `history.delete_all` deletes chats, memories and receipts, keeps notes (D-06), and never touches
  the audit log (C11).
- `audit.status` is read-only: enabled, encrypted, chain verified at last start, size, and the
  oldest entry date.

### D-18 · Notes metadata
- `tags[]`, `group`, `kind` and `from_task_id` become real columns, migrated from the embedded
  `<!-- tags: -->` / `<!-- note-type: -->` comments. The comments stay readable for old apps.
- `notes.reorder {ids}` sets `tab_order`.
- Model-written note content is untrusted text and stays data (C29).

### D-19 · Document Q&A citations (Owner: PDF + plain text)
- A prompt may carry `doc_context {path}`.
- When the model answers with citations, they must be structured (`{page, quote}` for PDF,
  `{line_start, line_end, quote}` for text / Markdown). The host verifies every quote against
  text it extracted itself; unverified citations are dropped and counted.
- Office files: no citations in v1.

### D-20 · Edited copies (Owner: text / Markdown edits; PDF annotation-only copies; no Office)
- A new model action, `files edit_copy`, is schema-validated and gets a routing entry in
  `system_prompt.py` (see the memory note on tool routing). It writes
  `<name> (edited).<ext>` beside the original, inside write roots, behind a T0 card showing the
  exact diff.
- PDFs get annotation-only copies (highlights and notes), never content rewrites.
- The original is never modified, and Swift never writes (C12).

### D-21 · Model-facing surface is minimal
- The only new model-callable capabilities are `files edit_copy` (D-20), an optional per-op `why`
  (≤ 200 characters, plain text) in `files propose` (R4), and structured doc citations (D-19).
- Every UI-only method (`permissions.*`, `rules.*`, `folders.*`, `task.*`, `files.undo`,
  `files.plan_update`, `plan.approve`, `prompt.steer`, `shell.rerun`, `shell.history`,
  `privacy.*`, `history.*`, `audit.status`, `owner_auth.*`) is an IPC handler only. None is in
  `schemas/`, the tool list, `system_prompt.py` or the device tool proxy, and a regression test
  proves it.

### D-22 · Audit before acknowledge
- Every state change writes one audit record before the reply. If the audit write fails, the
  change is refused (`store_unavailable`).
- Records never contain typed text, command text, correction text, edit text, note content or
  credentials: ids, enums, counts, lengths and SHA-256 only.

### D-23 · One wire contract document
- `docs/redesign-protocol.md` holds every method, event, error reason and enum. It has
  `<!-- example: … -->` JSON blocks exercised by `tests/unit/test_redesign_protocol_doc.py`, the
  same pattern as `docs/shell-protocol.md`.
- A phase PR that changes the wire updates the doc and its examples in the same commit.

### D-24 · Errors
- `ErrorMessage.create(id, code, message, data={"reason": …})`. Codes: −32602 malformed, −32600
  refused, −32603 internal.
- The UI branches only on `data.reason`. Fixed vocabulary, extended only through D-23:
  - `invalid_params`, `not_found`, `owner_auth_required`, `owner_auth_invalid`
  - `above_floor`, `locked`, `version_conflict`, `store_unavailable`
  - `not_owner`, `not_in_flight`, `busy`, `expired`, `superseded`, `capability_missing`
  - `blocked_path`, `outside_ceiling`, `cap`

---

## 4. Cross-cutting components

| Id | Component | Ring / file | Built in | Used by |
|---|---|---|---|---|
| X-1 | `SealedDocument` (D-09) | `agent_host/memory/sealed_file.py` | P0 | R2, R3, R5, R10, R12, P8 |
| X-2 | `broadcast_lifecycle` and request-scoped `send_task_event` (D-10) | `core/services/ipc_bridge.py`, `contracts/types/ipc_messages.py` | P0 | all |
| X-3 | Error reasons helper (D-24) | `contracts/types/ipc_errors.py` | P0 | all handlers |
| X-4 | `OwnerAuthVerifier` port, `AssertedOwnerAuth` (D-01) | `contracts/ports/owner_auth.py`, `adapters/ipc/owner_auth_asserted.py` | P0 | R2, R3, R10, R12, D-12, T0 |
| X-5 | `Clock` port (wall and monotonic, injectable) | `contracts/ports/clock.py` | P0 | R1, R3, R5, D-12, D-15 |
| X-6 | `TaskContext` ContextVar (D-03) | `contracts/types/task_context.py` | P2 | R5–R9 |
| X-7 | Always-blocked set and `RootsProvider` (D-07) | `contracts/ports/roots.py`; enforcement in `adapters/tools/_path_security.py` | P0 (blocked set), P3 (provider) | files, shell, CU, prompt `input_paths` |
| X-8 | `PolicyGate` (D-08) | `core/services/policy_gate.py` | P4 | orchestrator, shell plugin, CU |
| X-9 | UI-only reachability guard (D-21) | `tests/regression/test_ui_only_methods_unreachable.py` | P0, extended by each phase | – |
| X-10 | Protocol doc and doc test (D-23) | `docs/redesign-protocol.md`, `tests/unit/test_redesign_protocol_doc.py` | P0 | all |

---

## 5. Storage map

All sealed files live under `config.memory_root.parent` (`~/Library/Application Support/AIAgent/`),
mode 0600 in 0700 directories. The files tool and prompt input paths cannot access these stores
(D-07). Shell reads are not denied by the OS sandbox: WP0.1b (review C1) requires a fresh owner
card for a blocked argument, glob match, directory change or recursive entry. A saved rule cannot
approve these reads. The sandbox separately restricts writes; A-17 makes the install folder and
real environment mandatory write denies for sandboxed runs (the approved administrator exception is A-34).

| File | Purpose key | AAD | Schema | Retention |
|---|---|---|---|---|
| `permissions.bin` | `permissions` | `permissions:v1` | `{schema_version, version, levels}` | until changed |
| `shell/allow.bin` → `rules.bin` | `rules` (migrates from `shell-allow`) | `rules:v2` | `{schema_version, version, records[]}` | expiry per rule |
| `folders.bin` | `folders` | `folders:v1` | `{schema_version, version, folders[]}` | until changed |
| `receipts/index.bin` and `receipts/<task_id>.bin` | `receipts` | `receipt:v1:<task_id>` | see 03 | D-04 |
| `privacy.bin` | `privacy` | `privacy:v1` | `{schema_version, retention, …}` | until changed |
| `owner_auth.bin` | `owner-auth` | `owner-auth:v1` | `{schema_version, public_key, registered_at_ms}` | until re-registered |
| `memory.db` (existing) | – | – | migration D-06 / D-18 | existing |

---

## 6. Threats this plan must hold against

| Threat | Mitigation | Proven by |
|---|---|---|
| The model loosens its own permissions | No model-reachable UI method (D-21). `request_permission` never loosens (D-08). | `test_ui_only_methods_unreachable.py`, `test_policy_never_blocks_execution.py` |
| A local process forges owner approval | Authenticated socket + owner auth port (D-01); phase 8 signatures | P8 tests: forged, replayed or expired nonce refused |
| Path escape via folder changes or symlinks | Per-operation snapshot, resolution before the check, blocked set (D-07) | `test_always_blocked.py`, `test_readonly_roots.py`, `test_roots_provider_propagation.py` |
| A stale undo clobbers newer data (24 h) | Strict fingerprint, occupancy check, write roots at undo time (D-05) | `test_undo_sandbox.py`, `test_undo_fingerprint.py` |
| Receipt or summary spoofing by the model | Counts only from host data (D-04) | `test_receipt_no_model_text.py` |
| A plan is changed between review and apply | Digest-bound, single-use pre-approval (D-12) | `test_plan_preapproval.py` |
| Re-run bypasses review | Forced fresh card, full pipeline (D-14) | `test_shell_rerun_forces_card.py` |
| Rule restore used as a covert "add rule" | Token bound to the exact removed record, single use, 30 s (D-15) | `test_rules_restore.py` |
| Audit tampering or leakage | Audit before acknowledge; no content in records (D-22) | `test_audit_redesign_records.py` |
| Document citations fabricated | Host verifies quotes against its own extraction (D-19) | `test_doc_citations_verify.py` |
| Damaged or tampered stores | Fail closed, safe mode, typed states (D-09) | each store's tamper tests |

---

## 7. Phase map

```text
P0  hotfix (blocked paths) + foundations (X-1..X-5, X-7 set, X-9, X-10)
 ├─ P1  R1 deadlines (D-02) + R6 usage (D-16)
 │    └─ P2  R5 tasks, receipts, persisted undo (D-03..D-05)  ← spine (WP2.1 needs WP1.2, WP1.4)
 │    ├─ P3  R10 folders (D-07)
 │    │    └─ P4  R2 levels + gate (D-08), R3 rules v2 (D-15)
 │    ├─ P5  R7 steps + steer (D-13), R4 plan review (D-12)
 │    ├─ P6  R8 re-run/history (D-14), R11 notes (D-06, D-18), R12 privacy (D-17)
 │    └─ P7  R9 doc citations + edited copies (D-19, D-20)   (needs P3)
 └─ P8  signed owner auth (D-01)                              (after P4; may run alongside P5–P7)
```

Each phase spec splits into **work packages (WP)**. A WP is one reviewable PR: it builds, passes
every check below, and leaves the app working against both old and new backends.

## 8. Definition of done, every WP

1. `poetry run pytest` green. No new skips. Report counts against the baseline.
2. `poetry run ruff check .` and `poetry run mypy agent_host` clean. Architecture tests green.
3. Security tests named in the WP exist and fail if the mitigation is removed (write them first).
4. `docs/redesign-protocol.md` and its doc test are updated when the wire changed (D-23).
5. If the WP touches Swift:
   - `swift build --package-path ui` and `swift test --package-path ui` pass; only the 8 known
     `AXElementMapTests` may fail, and only with the display asleep;
   - `swift build -c release --package-path ui` is clean;
   - the WP's `STUB(Txx)` markers are removed and `handoff/status/STUBS.md` is updated;
   - `everyRemainingStubIsBackendBlocked` stays green.
6. No security invariant weakened. Any new tension goes in `handoff/status/CONFLICTS.md`.
7. Commit trailers per repository convention. Never push or merge to `main` without the owner.

## Proposed amendments

(none open)

## Accepted amendments (2026-10-23, chief architect, after the phase specs)

These amend the decisions above and bind every phase spec. If a phase spec still says otherwise,
this list wins.

- **A-1 (D-02, from P1).** `request_permission` cards and the computer-use **task** approval share
  the configurable window (default 120 s) but keep their current wire format. Only cards raised
  through the approval port carry `expires_at_ms` / `timeout_ms` / `approval.resolved`.
- **A-2 (D-07, from P0 and P8).** The always-blocked set also contains:
  - the backend's own install or checkout root, resolved at startup (it contains `.env`,
    `.ai-agent-security/`, `agent_host/` and `scripts/`);
  - any `.env` next to the running backend.

  Reason: otherwise an owner-approved file change could switch `AI_AGENT_OWNER_AUTH_MODE` or patch
  the verifier. Owners don't develop this app through the agent.
- **A-3 (D-07, owner decision).** The cloud-drive carve-out:
  - `~/Library/Mobile Documents/com~apple~CloudDocs` (iCloud Drive) and the direct children of
    `~/Library/CloudStorage/` (Dropbox, Google Drive, OneDrive) stay blocked **until the owner adds
    them explicitly** in Settings › Folders with owner auth.
  - Once added, only that subtree is reachable, in the chosen mode. Nothing else under `~/Library`
    is ever addable.
  - P0's hotfix keeps them blocked; P3 implements the carve-out (`folders.add` recognises exactly
    these two shapes).
- **A-4 (D-07, from P0).** The shell classifier treats any command argument that resolves into a
  blocked path as a sensitive read: it gets a card and is never auto-approved by a rule. The
  sandbox can't deny those reads without breaking ordinary commands. Review C1 brings this forward
  to **P0 WP0.1b**, including glob expansions and recursive entries. **P4 WP4.3** replaces the
  composed P0 blocked set with P3's current snapshot.
- **A-5 (D-07, from P3).**
  - `RootsSnapshot` has a fifth field, `withheld`: folders that are stored but grant nothing right
    now (`moved`, `unmounted`, `outside_ceiling`, `damaged`).
  - A withheld folder blocks its whole subtree. It never falls back to an outer folder's mode.
- **A-6 (D-22, from P3).** **Narrowing always applies.**
  - Removing a folder, making it Read Only, tightening a permission or removing a rule takes effect
    in memory immediately, even if the audit record or store write fails.
  - If the store write fails, the store is marked `damaged`, so the next start fails closed (no
    roots, or safe mode), never wider.
  - The failure is reported as `data.audit = "store_unavailable"` in the reply.
  - Loosening still requires the audit write first (D-22 unchanged).
- **A-7 (D-05, from P2).**
  - The folder fingerprint compares dev, inode, type and the child-name set and count, excluding
    `.DS_Store`. It doesn't compare folder size or mtime, which Finder changes. This keeps
    `test_files_fingerprint.py::test_undo_created_folder_after_finder_writes_ds_store` passing.
  - `restarted` no longer exists. `interrupted` covers ops that crash recovery finds without an
    undo record, and `cap` is explicit.
- **A-8 (D-13 / D-21, from P5).** `prompt.pause {request_id}` and `prompt.resume {request_id}` are
  UI-only methods (added to the D-21 list). A run holds at the next boundary, and the hold doesn't
  count against the prompt timeout. After 15 minutes the task stops, having done nothing further.
- **A-9 (D-12, from P5).**
  - `exclude_op_ids` is the **full** exclusion set relative to the model's original proposal: the
    owner can re-include an op, but can never add or retarget one.
  - Every high-risk `files apply` card (delete or overwrite) sets `requires_owner_auth: true`, so a
    typed "yes" is never weaker than Plan Review. This closes C28.
  - `approval.resolved.via` ∈ `card | stop | host | plan_review`.
- **A-10 (D-14 / D-06 / D-09, from P6).**
  - `shell.rerun {run_id, session_id}` reruns in the chat on screen.
  - `shell.history {before_ms?, limit, session_id?, scope?}`.
  - Notes are kept on chat deletion only when the request says `keep_notes: true` (or for
    `history.delete_all`). The new app always sends it, which keeps an older app's "notes will be
    deleted" confirmation truthful.
  - Kept notes are re-encrypted under a new `notes-library` database key, so a deleted chat's key
    still dies with it.
- **A-11 (D-15).** `rules.restore` requires owner auth, because it re-grants. The token is bound to
  the connection that removed the rule, so the Undo toast shows Touch ID. Removal stays instant.
- **A-12 (X-4, from P8).**
  - `OwnerAuthClaim` carries the connection id (nonces are bound to it), and the verifier exposes
    `mode`.
  - The §6 threat row means: P8 stops any process holding only the socket token, any remote client
    and any replay. It does **not** stop malware already running as the owner with UI access.
- **A-13 (names).**
  - Phase 0's spec is canonical for every X-1…X-10 name and signature. That covers `Clock`
    (`wall_ms()` / `monotonic_ms()`, integer ms), the error helper, `send_task_event` /
    `broadcast_lifecycle`, the blocked-set helper, feature advertisement and the Swift feature
    accessor.
  - Phase 2's spec is canonical for the task, receipt and journal interfaces.
  - Later phases use those names. The consistency pass aligned the specs.
- **A-14 (A-6 limits, consistency pass).** A narrowing reply that couldn't be persisted is still a
  **success** with top-level `"audit": "store_unavailable"`. A failed *permission* save restarts in
  safe mode (`min(default, askFirst)`), which can be looser than an owner's `never`; Settings shows
  the store as damaged and asks the owner to re-apply. Accepted as a documented limitation (disk
  failure only).
- **A-15 (owner decision, from review C1): network bind and tokens.**
  - The backend binds `127.0.0.1` by default. It listens on LAN or Tailscale only while iOS pairing
    is enabled in Settings › General.
  - The app's local IPC token is generated fresh at every launch and handed over stdin; it is never
    persisted.
  - The iOS pairing token is separate, stored sealed, and revocable from Settings.
  - Implemented in **P0 WP0.7**, Swift `BackendLauncher` + `ipc/server.py`.
- **A-16 (owner decision, from review H5): audit log encrypted and HMAC-chained by default.**
  - Encryption is on by default, with a Keychain-derived purpose key. The chain uses HMAC-SHA-256
    with an `audit-chain` purpose key.
  - An existing plaintext log is rotated, never rewritten: the old file is kept read-only, and the
    new chain starts with an anchor record naming the old file's final hash.
  - `AI_AGENT_AUDIT_ENCRYPT=0` becomes the explicit opt-out.
  - Audit digests are `sha256:` + 32 hex characters, so they survive redaction.
  - CLAUDE.md is then true. Implemented in **P0 WP0.8**.
- **A-17 (from review H2): security flags come only from the process environment.**
  - `AI_AGENT_OWNER_AUTH_MODE`, `AI_AGENT_AUDIT_ENCRYPT`, `AI_AGENT_ALLOWED_ROOTS` and every
    secure-default flag are read from `os.environ` captured **before** dotenv loads.
  - Dotenv is pinned to `install_root/.env` and may only set non-security keys.
  - The install root and the real `.venv` are hard-denied writes for sandboxed shell runs.
    A-34 defines the explicit, owner-approved administrator exception.
  - Asserted mode is a launch flag (`--owner-auth=asserted`), never `.env`.
  - P0 WP0.1 + P8.
- **A-18 (from review H4): nothing sensitive in plaintext journals.**
  - The IPC outbox persists only `ack_required` records, by id, type and sequence; any payload kept
    for replay is sealed with an `outbox` purpose key.
  - Request-scoped events carry only ids, enums and counts; paths, model text, quotes, diffs and
    plan ops travel in RPC results.
  - `history.delete_all` truncates `ipc_outbox.jsonl`, `operation_journal.jsonl` and
    `active_requests.json`.
  - P0 WP0.4 (rule + outbox), enforced in every later phase.
- **A-19 (from review H7): handlers never block the client loop.**
  - No IPC handler does unbounded work inside the per-client read loop. Long work runs as a
    background task with a deadline and replies `busy` on lock contention.
  - Replies are paged under a 256 KiB budget.
  - The app sets `maximumMessageSize` explicitly.
  - Added to 00 §8 as DoD item 8.
- **A-20 (owner decision, from review M6): strict safe mode.**
  - A damaged permissions store makes every action whose default isn't `allow` behave as **Never**,
    including high-risk and owner-tightened ones, until the owner re-saves Tool Permissions with
    owner auth. This replaces `min(default, askFirst)` (supersedes A-14's limitation).
  - `allow`-default actions stay at their default.
- **A-21 (rebase on the overnight build): cloud folders.**
  - `main` already treats iCloud Drive and file-provider folders as ordinary folders (Rulings 83e,
    84c). P0's always-blocked hotfix must **not** regress that: inside `~/Library` it exempts
    exactly the two A-3 cloud shapes.
  - From P3, they must appear in the folder list. Existing installs get them seeded
    (`source: migrated`) when present; fresh installs add them explicitly with owner auth (A-3).
  - The A-7 folder fingerprint is replaced by the existing recursive digest (review H6).
- **A-22 (owner decision, from review M16): more signed actions.**
  - From P8, `files.undo`, `history.delete_all` and chat deletion (`session.delete`,
    `session.delete_many`) also require a verified owner signature, in addition to every loosening
    and high-risk approval.
  - First registration needs the per-launch enrollment secret, and only from a loopback peer
    (review C2).
- **A-23 (process).** `98-review-findings.md` is binding. Each finding is applied in the phase and
  WP it names, before that WP is implemented. Phase specs were written against `c4dc0b3`;
  re-verify every cited `path:line` against the current `main` before implementing, and adapt to
  code that already exists. Never re-implement or weaken it.

## Accepted amendments (2026-10-23, owner decisions: access levels and the agent home)

Specified in `10-phase9-access-levels-agent-home.md` (P9). Where these conflict with a decision
above, a phase spec, or a `CLAUDE.md` Security Invariant, **these win**: the owner gave the
explicit direction the invariants require. WP9.13 updates `CLAUDE.md` and `AGENTS.md` to match.

- **A-24 (owner): access levels.** One global level: **Read Only / Auto / Full**, plus **Custom**
  when any action differs from the chosen preset. Default **Auto** for new installs and upgrades
  (upgrades stay `legacy` until the owner has seen the one-time notice). Shown as a pill next to
  Mode in the composer and in Tool Permissions. Presets are data over P4's catalogue; loosening
  needs owner auth, tightening is instant (P4 rule).
- **A-25 (owner): tiers.** Routine (runs), risky (Auto asks with a plain card, Full runs), very
  risky (always a Touch ID card above Read Only; Read Only refuses). Very risky ≡ catalogue
  `high_risk` ≡ never Allow ≡ never "Always" ≡ never task-scoped. The very-risky list: deleting a
  lot or permanently; sudo, writing outside the folders, `~/Library`, dotfiles, system settings and
  app permissions; sending things out (uploads, email and messages, posting, purchases); passwords,
  keys and credentials; live git hooks and code-running git settings.
- **A-26: catalogue changes.** New actions `files.trash.bulk`, `files.secret`, `shell.read`,
  `shell.open`, `shell.rm`, `shell.send`, `shell.gitexec`, `computer.risky`, `computer.send`,
  `computer.delete`, `memory.write`; raised maxima for `files.change`, `files.trash` (no longer
  high risk; bulk split off), `shell.in`, `shell.net`, `computer.app`; `web.dl` available. This
  supersedes D-08's "`files.change`: max askFirst. Apply always cards" and P4-D1's "every shell
  run matches `shell.in`" (a proven read-only run matches `shell.read`).
  It also widens D-21's model surface by exactly two owner-approved capabilities: the `memory`
  tool (A-30) and `browse_web`'s `download` op (`web.dl`). A damaged permissions store applies the
  Read Only preset (P9-D21), replacing A-20's "allow-default actions stay at their default" for
  this catalogue.
- **A-27 (owner): card-free apply.** `files apply` runs without a card when every action it
  matches is at `allow`. It stays journaled with Undo and re-checked at run time. Plan Mode's plan
  approval (D-12) always cards. Amends the CLAUDE.md invariant "files apply runs only after the
  owner approves that exact reviewed plan".
- **A-28 (owner): git is not very risky.** Ordinary git (commit, branch, merge, fetch, push, clone,
  safe `git config`) follows the level like any change or network command. Only live hooks and the
  code-running config keys listed in P9-D11 are very risky (`shell.gitexec`).
- **A-29 (owner): the agent home `~/.aiagent`.** Hidden, local, 0700. Holds `AGENT.md`, `memory/`,
  `notes/`, `receipts/`, `work/`, `downloads/`, `.versions/`. The agent can always write `work/`
  and `downloads/` (every level, `files` and `shell`); `AGENT.md` and `memory/` change only through
  the `memory` tool, versioned and shown with diff + Undo; `.versions/` is host-only. The home is not
  in D-07's always-blocked set; the sealed stores stay under `memory_root.parent`. Adds error
  reasons `looks_like_secret`, `changed_on_disk`, `home_unsafe` to D-24.
- **A-30 (owner): memory is markdown.** One file per memory (`user`/`feedback`/`project`/
  `reference`), a host-generated index, ranked recall. The regex extractor is retired; existing
  semantic memories migrate once. Memory is not deleted with chat history; Privacy gets Delete All
  Memories (signed from P8).
- **A-31 (owner): folder `AGENT.md`.** Read from granted folders only after the owner approves that
  exact content (once per SHA-256; a change asks again). Its text is fenced guidance and can never
  change permissions.
- **A-32 (owner): notes are markdown files** in `~/.aiagent/notes` (source of truth). Supersedes
  the storage parts of D-06, D-18 and A-10 (no note-library key); their behaviour stays (notes
  survive history deletion; metadata as D-18; note text stays reference material, C29).
- **A-33 (owner): readable receipt copies** in `~/.aiagent/receipts`, written by the host after the
  sealed receipt, without command text (D-04), purged with it.
- **Conflict log.** WP9.13 adds one `handoff/status/CONFLICTS.md` entry per weakened invariant
  (card-free apply, network without a card at Full, CU `run_shell` without a click at `allow`,
  `unknown`/`discard_unsaved` without Touch ID, the writable `~/.aiagent/work` and `downloads`, the
  two new model capabilities), each citing the amendment above as the owner's direction.

## Accepted amendment A-34 (owner decision, 2026-10-25)

This was A-24 on the backend branch. It is renumbered A-34 during integration
to preserve the owner's separate P9 amendments A-24–A-33. Historical WP notes
retain their original amendment references; the administrator policy is unchanged.

**PA-24 is resolved: keep administrator commands, blocked until explicitly approved with
Touch ID for each run.** The owner clarified: "agent can run it but it requires escalation".

- Chat-shell sudo remains a separate administrator command, with a fresh high-risk card for the
  exact `sudo -k` argv. The card is titled "Run administrator command" and discloses that the
  run is outside the shell sandbox and can change the agent's code, environment and stored data.
- Approval requires owner authentication through the existing T0 path, from the connection that
  received the card. Missing/failed authentication, denial, timeout, disconnect or replay never
  authorizes a run. A saved rule or "Always Allow" never authorizes sudo. P8 adds the required
  signature to the same high-risk approval; it does not remove this administrator capability.
  Until P8, D-01's authenticated-connection asserted claim remains the backend trust model;
  the app performs owner authentication before sending that claim.
- The app executes `/usr/bin/sudo -k -- <exact argv>` without a shell, using the fixed base
  environment, timeout and output limits. macOS sudo Touch ID must be configured; password
  prompts cannot be answered by the agent. No inherited sudo timestamp skips fresh escalation.
- This is an explicit exception to A-17/H2's sandbox write protection. `hardDeniedWrites` cannot
  constrain an approved administrator run; do not claim otherwise. Ordinary, elevated and git
  sandboxed runs retain the mandatory install/real-environment denies after every grant.
- The files/prompt always-blocked boundary is unchanged. Computer-use `run_shell` continues to
  refuse sudo; the owner-approved chat administrator route does not grant it to computer use.

Evidence rechecked against `main` `b2a8e34`: `ShellSession.swift:1792-1831` implements this
separate path through `ShellProcess.launchRaw`. Tests use temporary directories and harmless
stand-ins, never real sudo authentication or the owner's Keychain. WP0.1 implements the
disclosure and pins the approval/exception behavior; WP0.1b remains required before the first
security pair is integrated. PA-24 itself is closed.

## Proposed amendments

### PA-25 — Pairing lifecycle with the existing background daemon (open)

WP0.7 preflight rechecked `main` at `5008be3`. The normal Mac app already passes
`--host 127.0.0.1`; its stale wildcard environment setting does not override that argument.
The independent launchd entry, `scripts/start-backend.sh`, explicitly passes `--host 0.0.0.0`.
Both previously reused the plaintext `pairing-auth-token`. A-15 settles the bind and credential
requirements, but does not specify whether iOS access must survive closing the Mac app.

This is a product-lifecycle choice, not permission to weaken A-15. An app-only controller
must not claim to revoke a separate daemon that retains its own cached token/listener.
Conversely, removing background access without saying so changes an existing feature.

Options:

1. **App-managed pairing (recommended).** The Mac app owns the backend and the remote listener;
   closing the app stops iOS access. Reuse the app's private launch channel and existing child
   ownership rules. Replace the legacy daemon's automatic remote startup with an explicit
   migration/unavailable message. Settings must say the Mac app must remain running. Decide
   restoration of the sealed enabled preference under this lifecycle, including crash recovery
   and concurrent-instance exclusion, before implementation.
2. **Background pairing retained.** Keep one authoritative background pairing service with an
   authenticated local control/enrollment path. Settings enable/revoke must control that same
   authority across app and daemon processes, including cached credentials, rotations, active
   connections, disk failures and restart. A second independent listener/controller is not a
   valid implementation. This needs explicit design and tests for the shared authority before
   choosing its bootstrap/lifecycle protocol.

An asynchronous owner question presents these two options. No answer has arrived and neither
option is accepted. The independent stdin, listener-boundary and sealed-credential foundations
are on `codex/backend-p0-wp0.7-local-ipc-pairing`; the package is not Done or integrated.
Per CODEX-PROMPT's unresolved-overlap rule, continue independent WP0.8 while this choice is
pending, then return to WP0.7. All security requirements and the P0-before-P1 gate remain.
