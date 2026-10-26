# 98 · Independent review findings (binding fixes)

An independent principal-engineer review of the whole plan (P0–P8) ran on 2026-10-23 against the
real code. **Every finding below is accepted and binding.**

- Apply each fix in the phase it names, in the WP that touches the code, **before** implementing
  that WP.
- Where a fix contradicts a phase spec, this file wins. Where it contradicts `00-architecture.md`,
  the amendments A-15…A-22 in 00 settle it.
- **Evidence status.** Findings marked (verified) were reproduced against the code. The others cite
  code and must be re-checked when implementing. If a finding is wrong against the current tree,
  record why in the WP's PR and skip that finding only.
- **The plan predates the code on `main`.** The specs were written against `c4dc0b3`, and `main`
  has since gained the overnight security build (Rulings 81a–85e: protected paths, sensitive-read
  cards, cloud folders, shell job lexer, IPC rate limits) and Codex's infrastructure audit. Before
  each phase, re-verify every `path:line` the phase cites, and adapt to what's there now. That
  covers both spec text that's out of date and code this plan was going to write that now
  exists. Never re-implement or weaken it.

## Critical

### C1 · The model can read the app's own secrets through the shell with no card (P0; live on `main` today)
- **Evidence (verified).** The shell classifier marks each of these `read_only=True,
  confident=True` with no reasons, so `_approve` returns `auto_read_only`:
  - `cat ~/Library/Application\ Support/AIAgent/memory/reliability/ipc_outbox.jsonl`
  - `tail …/operation_journal.jsonl`
  - `cat …/AIAgent/pairing-auth-token`

  Shell reads are `(allow default)`. The outbox appends full request-scoped payloads in
  plaintext. The pairing token is persistent and the backend binds `0.0.0.0`. The audit log is
  plaintext by default.
- **Fix.**
  - **New P0 WP0.1b,** shipped together with WP0.1: shell commands touching the always-blocked set
    get a card. Any of these that resolves into the P0 `BlockedSet` is a sensitive read
    (`SENSITIVE_READ_REASON`, `never_always`):
    - an argument;
    - a glob expansion;
    - a `cd` target;
    - **each entry walked by a recursive read** (`grep -r`, `find … -exec`, `du -a`, `tar`,
      `rsync`, `cp -R`). Hook the per-entry walk the `_SENSITIVE_*` names already use.

    P4 only swaps in P3's snapshot.
  - **Tests:** the token file, the outbox, the operation journal, the audit log,
    `grep -r x ~`, `du -a ~/Library`, a symlink into the set, and a glob into the set.
  - Correct 00 §5, which says these stores are "denied to the shell"; reads are not.
  - The network bind and token parts are settled by A-15, outbox content by H4, and the audit by
    A-16.

### C2 · Anyone holding the socket token can do P8's first-use registration (P8)
- Registration only proves possession of the new key. It works in asserted mode, and `key_kind` is
  self-reported. The WP8.7 flip leaves installs "signed but unregistered", so the first caller
  wins. `owner_auth.status` needs no auth, the reset is `sudo -v` theatre, and the master key is
  readable by the same user.
- **Fix.**
  - First registration and every re-registration require a **per-launch enrollment secret**. The
    app generates it and hands it to the backend over stdin (the `AI_AGENT_API_KEY_STDIN`
    pattern); it never travels over the socket.
  - Refuse `owner_auth.register` from any peer that isn't loopback.
  - Run the foreign-key check in asserted mode too, and show it in Settings.
  - State that code running as the owner is out of scope (A-12), and drop the sudo step.

### C3 · P7's document scope never applies (P7)
- **Evidence (verified).** `ToolExecutor.execute` pops `_request_id` (`tools/executor.py:136`)
  before `plugin.execute`, so `scope_path(None)` → no restriction. Evicting the 17th session does
  the same.
- **Fix.**
  - Carry the scope in `FileToolContext.doc_scope`, set from the orchestrator's own `DocContext`
  through a ContextVar (the `_permit` pattern, `files/plugin.py:203-213`).
  - Refuse when document mode is active and no scope is found.
  - Refuse a 17th open instead of evicting a session.
  - Add an end-to-end test through `ToolExecutor`.

## High

- **H1 · Request-scoped event delivery** (P0 `send_task_event`, P1 disconnect classification, P5,
  P2's pump; verified).
  - **Problems:**
    - `is_request_in_flight` requires the current task, so events sent from workers or from a
      cancelling task are dropped.
    - `client_is_connected` is always True, because `ClientConnection` has no `writer`.
    - A disconnect is recorded as the owner pressing Stop.
  - **Fix:**
    - Use `bind_request_sender` for every request-scoped send: bind in the owner task, deliver
      from workers.
    - Add real liveness: `websocket.state is OPEN`, or a `disconnected` set filled before cancel.
    - Send terminal events with `require_in_flight=False` plus an explicit check on the owner
      task.
    - Add a real-server disconnect test.
- **H2 · A-2 is incomplete** (P0, P3, P8; verified).
  - **Problems:**
    - The shell can write `<checkout>/.env`, `agent_host/*.py` or `.venv` `.pth` files with one
      medium card.
    - `load_dotenv()` with no path walks up to `~/Developer/.env` or `~/.env`.
  - **Fix** (A-17):
    - Read security flags from the process environment captured **before** dotenv.
    - Pin `load_dotenv(install_root / ".env")`.
    - Add the install root and the real `.venv` target to the shell's `hardDeniedWrites` and to
      P3's read-only paths.
    - Make the asserted-mode escape hatch a launch flag, never `.env`.
  - **Owner clarification A-34 (2026-10-25):** the mandatory write denies apply to sandboxed
    runs. Chat sudo remains an explicit administrator exception, with a fresh exact-command
    high-risk card, owner authentication, macOS Touch ID escalation and scope disclosure.
    It never uses Always Allow; computer use still refuses sudo.
- **H3 · The Trash destination isn't checked** (P0, P3-D19; verified).
  - **Problem:** `_move_path_to_trash` makes `<root>/.ai-agent-trash` and moves with no check, so
    a symlinked trash folder turns a delete into a write into `~/Library/LaunchAgents`.
  - **Fix, in P0:**
    - The trash folder must pass an `lstat` check: a real directory, owned by our uid, not a link.
    - Run the blocked check (and from P3 on, `decide(write)`) on the final destination.
    - Move relative to directory file descriptors.
    - Apply the same rule to put-back sources.
    - Add `test_symlinked_root_trash_refused`.
- **H4 · The plaintext outbox gains content** (P2-D5 promoted to a rule; P5, P6, P7; verified).
  - **Fix** (A-18):
    - The outbox persists only `ack_required` records, as id, type and sequence. If replay needs
      the payload, seal it with an `outbox` purpose key.
    - Request-scoped events carry **only ids, enums and counts**. Plan ops, quotes, marks, diffs
      and paths go in RPC results.
    - `history.delete_all` truncates `ipc_outbox.jsonl`, `operation_journal.jsonl` and
      `active_requests.json`.
    - Add a test that greps the outbox after a full scenario.
- **H5 · Audit redaction erases SHA-256 digests** (`redaction.py:14` blanks runs of 64+ hex;
  verified).
  - **Fix:**
    - Audit digests are stored as `sha256:` + the first 32 hex characters.
    - Add `test_digest_survives_redaction` through the real `log_event`.
    - P6's anchor uses the prefix.
    - Audit encryption and the keyed chain: A-16.
- **H6 · The folder fingerprint got weaker** (D-05 / A-7; verified).
  - **Problem:** today's `undo.fingerprint` already walks the tree per entry.
  - **Fix:**
    - Keep the existing recursive digest (dev, inode, type, mode, size, mtime_ns, ctime_ns, link
      text per entry, ignoring `.DS_Store` and folder times), capped at 10,000 entries (otherwise
      `too_large`).
    - Add `test_folder_with_nested_edit_is_changed`. A-7 is amended.
- **H7 · Handlers block the per-client loop; replies exceed the 1 MiB limit** (P2 `files.undo`,
  `task.receipt`; P6 `shell.history`, `notes.list_all`; verified).
  - **Fix** (A-19):
    - Undo runs as a background task with a deadline, and replies `busy` on a lock timeout.
    - Page `task.receipt` and `shell.history` under a 256 KiB reply budget.
    - Set `URLSessionWebSocketTask.maximumMessageSize` explicitly.
    - Rule: no handler does unbounded work on the client loop.
- **H8 · Receipts miss real changes** (P2).
  - **Fix:**
    - Record from the engine's `after_mutation` and `after_overwrite_cleanup` journal events,
      keyed like crash recovery. Use result entries only for failure codes.
    - Tests: overwrite-then-fail, verify-fails-after-move, cancel-after-cleanup.
- **H9 · A Read Only folder nested in a writable one escapes when its parent is renamed** (P3).
  - **Fix:**
    - The SBPL denies `file-write*` on `(literal A)` for every configured, withheld or blocked
      folder, and on every ancestor of a carve-out inside a write root.
    - The classifier treats those targets as outside writes: high risk, never "Always".
    - Add a real `sandbox-exec` test.
- **H10 · iOS clients get a gate exemption for tools that run locally** (P4).
  - **Fix:**
    - Make one routing decision and use it for both the gate and dispatch. Only tools that really
      reach the device proxy are exempt.
    - Allowlist `supported_tools`.
    - Add a parametrised test: every locally dispatched tool is gated for iOS clients.
- **H11 · Signed-auth wiring fails open** (P8, P0-D11).
  - **Fix:**
    - In signed mode, a missing verifier, table or hook **refuses**. Work out guard `needs` at
      registration; an unknown category means "needs a signature".
    - Add a composition test that fails when anything is unwired.
- **H12 · Two P5 designs break at runtime.**
  - **Fix:**
    - `results` stays a plain list; progress goes through an explicit helper (deepcopy of a
      ContextVar-bound list raises).
    - `accept_plan_ref` is async, and every `FilePlanPort` call runs through `asyncio.to_thread`
      or a cached snapshot; nothing takes `self.lock` on the loop.
    - Tests: apply records `completed`; the port never runs on the loop thread.
- **H13 · P7's PDF worker can't run as written.**
  - **Fix:**
    - Use `PdfWriter(PdfReader(stream), incremental=True)`.
    - Pass the real fd numbers in argv; never `dup2` onto fixed numbers.
    - Set `RLIMIT_FSIZE` ≥ the maximum output, and open the temp `O_RDWR`.
    - The verifier requires the increment's xref `/Index` ⊆ new annotations ∪ the touched page ∪
      `/Annots`.
- **H14 · Re-run truncation and provenance** (P6).
  - **Fix:**
    - Raise P2's command cap to ≥ 8,000 (the schema allows 8,000), and refuse truncated entries.
    - Only re-run commands with status `ok`, `fail` or `stopped`.
    - The first card reason names where the command came from.
- **H15 · A Keychain reset stops P6 from starting.**
  - **Fix:**
    - Fetch the session box only when `keep_notes` needs it.
    - The validator gets a raw delete path that never decrypts.
    - Add a startup test with an unwrappable empty session.

## Medium

| Id | Phase | Fix |
|---|---|---|
| M1 | P5 | `consume` requires `bound_request_id == current_task().request_id`; `approve` → `busy` while the proposer runs; an accepted steer revokes pre-approvals (reason `steered`). |
| M2 | P5 | `files.plan_update` refuses exclusions that break `plan.py` dependencies (`broken_dependencies`); strip `why` from affected ops; supersession is checked in `review`; merge WP5.6 into WP5.7. |
| M3 | P5 | Neutralise every part the host didn't build right before each model call, including `[USER_SELECTED_PATHS]`, the clarification block and the live-web-audit turn. One test per path. |
| M4 | P1 | A host denial overrides an owner Allow in the UI ("Denied by host"). `tool.confirm` replies `expired` once the wait is over. |
| M5 | P1 | Cap the total exempt approval wait per prompt at 15 min, or end the prompt after 2 consecutive timeouts. |
| M6 | P4 | `search_query` also maps to `web.open` (it opens pages). Shell reads outside roots, and `security`/`networksetup`/`systemsetup`/`defaults`, map to the right actions. The CLI path is gated. `policy_level=None` refuses. A gate card's "once" covers only that call unless the card says "for this task". Safe mode per A-20. |
| M7 | P0 | Sealed stores live in dedicated subfolders, listed in `SEALED_STORE_NAMES`. `SealedDocument` refuses a parent in P0-D4's shared set (never `chmod ~`). |
| M8 | P3 | The seed marker lives beside the store (`O_EXCL`), with the version for rollback protection, not in the self-rebuilding `memory.db`. |
| M9 | P0, P2, P3 | An `O_NOFOLLOW` parent walk (the `files/io.py` pattern), with operations relative to held folder descriptors, for copy, move, info and undo. Where impossible, document the residual risk with a test. |
| M10 | P3 | Compare `ShellSandbox.key`, not a global generation. Restart only on a moved folder or an owner narrowing. Single-flight recheck; one thread per network folder, with a cap. |
| M11 | P3 | The owner's PATH folders inside write roots are implicit Read Only carve-outs. |
| M12 | P2 | Byte-based caps at record time; `MAX_RECEIPTS` ≤ 10,000; don't save empty tasks; startup rebuild, recovery and purge run in the background with a `loading` state. |
| M13 | P2 | Cross-volume undo → `cant_undo(cross_volume)` in v1 (never unlink). |
| M14 | P6 | Note updates under `BEGIN IMMEDIATE` or with conditional UPDATEs. `HistoryGate` re-checks synchronously and holds until the worker finishes. Swift `send(prompt:)` never takes over a re-run. Reorder only within a scope; refuse above 2,000. |
| M15 | P7 | The fuzzy tier needs digits and words over 3 characters to match exactly. Minimum about 20 characters or 3 words; check uniqueness; only within the cited page or a 64 KiB window; check the deadline inside the loop; consistent char/byte offsets. |
| M16 | P8 | Restate the 00 §6 row precisely. Sign `files.undo`, `history.delete_all` and chat deletion (A-22). |
| M17 | P8 | Deleting `owner_auth.bin` never downgrades: a missing file after registration means damaged. A rejected signed guard approval is surfaced, and the latch credit is cleared. Add `owner_auth` to `BROADCAST_DOMAINS` and `rules.update` to `OWNER_AUTH_METHODS`. The reset tool doesn't need `GOOGLE_API_KEY`. Signed params are byte-identical to the ones sent. The hardware proof covers one prompt per signature. |
| M18 | P1 | Errors from the outbox step never leave a card pending (audit, event, deny). WP1.5 removes only stubs whose data exists. P1-D11 follows D-11: gate on `features`. |
| M19 | P7 | Call `_check_active()` right before `os.link`. Page oversized edit cards (Swift's 1 MiB line buffer). Tool notifications never echo `text_edits`. |

## Low

| Id | Phase | Fix |
|---|---|---|
| L1 | P0 | Resolve with `strict=False` and probe before the strict resolve, so a dangling link into the set reports "blocked". |
| L2 | all | One running `main.py` line budget in 00 §8, or put the wiring in `composition.py`. |
| L3 | P0 | WP0.5 wires `SystemClock`. |
| L4 | P1 | Don't reserve `plan_id`. Test that Swift reads card fields only on `approval-` ids. |
| L5 | P2 | Key `latestTaskID` by request and session. |
| L6 | P2 | Receipt sentences use host nouns only. Label the "Forever" retention cap. |
| L7 | P2 | Device check of put-back from `~/.Trash` without Full Disk Access; document the result. |
| L8 | P3 | A deleted nested Read Only folder is withheld in `decide` immediately. |
| L9 | P3 | Block the `$TMPDIR/aia-shell-*` prefix; refuse adds at or above `$TMPDIR`. |
| L10 | P3 | A narrowing aborts live computer-use shell sessions. |
| L11 | P4 | Size the `rules.bin` cap to fit migrated v1 plus metadata, or lower `MAX_RULES`. |
| L12 | P4 | `card_quote` shares `guard.py`'s invisible-character table. |
| L13 | P4 | Cut v1 merge-on-reappear, the `v1_imported` hashes and the 30 s `used` broadcast. Delete v1 after a verified migration, and reload on open. |
| L14 | P5 | Use P1's `via` values (`host` for timeouts, `stop` for Stop). |
| L15 | P5 | Delete the stale "Proposed amendments A–D" and open questions 1–2. |
| L16 | P6 | Gate `shell.history` on the shell capability. |
| L17 | P6 | Turn on SQLite `secure_delete`, or drop the "crypto-shredding preserved" claim. |
| L18 | P6 | Acceptance uses a generated `memory.db` fixture, never the owner's. |
| L19 | P6 | D-14: `ShellApprovalLatch` is computer-use only; chat re-runs use the shell card path. |
| L20 | P7 | Update `test_every_adapter_mode_has_init_and_handler` (it currently asserts 3 modes). |
| L21 | P7 | Suppress the `doc_answer` tool chip and its echo; the CLI never sends it; skip memory extraction for document answers. |
| L22 | P8 | Count the lockout per peer and cap audit volume. |
| L23 | P8 | Document in §8 the `disable-library-validation` / `allow-dyld-environment-variables` entitlements, and the lack of hardened runtime; or remove them. |
| L24 | P8 | Cut key rotation. Replacing a key = reset + set-up. |

## Already resolved by the consistency pass
- `task_seq`: one allocator, `TaskJournal.emit`. WP2 still moves P1's direct call over to `emit`.
- A-2 for the files tool, A-12, feature advertisement, A-3, A-6, A-4 (P4 part), P7's path API, and
  P2 recording approvals through P1's `outcome_sink`.
