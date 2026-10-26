# 01 · Phase 0 — Always-blocked hotfix and shared foundations

> Binding: `CLAUDE.md` (Security Invariants, rings, computer-use rules) and
> `docs/backend-plan/00-architecture.md`. This spec adds detail and contradicts neither. Every
> `path:line` was checked against `redesign/main` on 2026-10-23.
> Audience: an implementation agent with repo access and no other context.

## 1. Outcome

After phase 0:

- **The files tool can no longer read, find, list or change secrets in the owner's home** (D-07
  hotfix). `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config`, `~/.kube`, `~/.docker`, `~/.netrc`,
  `~/.git-credentials`, `~/Library`, `~/.local/share/ai-agent`, the app's `memory_root`, the
  configured audit-log folder, the backend's own install or checkout root and any `.env` beside
  the running backend (A-2) are refused on every `files` action and on prompt `input_paths`.
  iCloud Drive and `~/Library/CloudStorage/*` stay blocked here; P3 adds the owner-added
  carve-out (A-3).
  The refusal holds through symlinks, `..`, other letter case (`~/LIBRARY`), Unicode
  normalisation, the `/System/Volumes/Data` firmlink spelling and `/var` ↔ `/private/var`. Today,
  with the default root `[home]`, `files read ~/.ssh/id_ed25519` succeeds. That is the bug this
  fixes, and WP0.1 can ship on its own, first.
- Later phases get the foundations they all build on:
  - `SealedDocument` (X-1) and purpose keys;
  - `broadcast_lifecycle` / `send_task_event` (X-2), with broadcasts now reaching only
    authenticated clients;
  - the D-24 error-reason builder (X-3);
  - the `OwnerAuthVerifier` port with `AssertedOwnerAuth` (X-4), and the T0 `tool.confirm` path
    already routed through it;
  - the `Clock` port (X-5);
  - the UI-only reachability guard (X-9);
  - `docs/redesign-protocol.md` with its doc test (X-10).
- **No UI surface comes alive, and no `STUB(Txx)` is removed in P0** (see §10). The owner sees
  two differences only:
  - an attachment or model path inside a blocked location now fails with an "always-blocked"
    message;
  - the shell allow list keeps working byte-for-byte as before, now on the shared sealed-file
    code.

## 2. Scope

**In scope**
- The always-blocked set (X-7, set part) in `contracts/ports/roots.py`, enforced in
  `adapters/tools/_path_security.py` for every caller:
  - files `find` (Spotlight and the scanner), `read`, `info`, `create_folder`, `rename`, `copy`,
    `propose`, `apply` and `undo`;
  - the CLI files plugin;
  - prompt `input_paths`.
- Regression tests first: `tests/regression/test_always_blocked.py`.
- A Security Invariants line in `CLAUDE.md` and `AGENTS.md`.
- X-1 `agent_host/memory/sealed_file.py`; `allow_store.py` migrated onto it with no behaviour
  change; `MemoryStore.purpose_key()`.
- X-2:
  - `IPCBridge.broadcast_lifecycle` and `IPCBridge.send_task_event`;
  - `SystemMessage.task_event`;
  - the domain sets;
  - `ClientConnection.authenticated`, so broadcasts skip unauthenticated sockets;
  - `IPCServer.advertise_feature(name)`, the one way later phases add a non-handler `features`
    flag (requested by P1, P2, P5, P7; P0 itself advertises nothing).
- Swift foundations (WP0.6): `IPCClient.backendFeatures`, `IPCClient.supports(_:)`,
  `AppState.backendFeatures`, `AppState.supportsBackendFeature(_:)` and the reason-carrying
  `IPCRequestError.refused(reason:message:data:)`. No surface uses them in P0.
- X-3 `contracts/types/ipc_errors.py`, plus `data.reason = "blocked_path"` on the `input_paths`
  error.
- X-4 `contracts/ports/owner_auth.py`, `adapters/ipc/owner_auth_asserted.py`, and the T0
  `tool.confirm` refactor.
- X-5 `contracts/ports/clock.py`, `agent_host/memory/clock.py` (`SystemClock`) and
  `tests/support/clock.py` (`ManualClock`).
- X-9 `tests/regression/test_ui_only_methods_unreachable.py`.
- X-10 `docs/redesign-protocol.md` and `tests/unit/test_redesign_protocol_doc.py`.

**Out of scope**

| Item | Phase |
|---|---|
| `RootsProvider`, `RootsSnapshot`, read-only folders, the folder store, `folders.*`, the env ceiling, `folders.add` refusals | P3 (D-07, R10) |
| Approval deadlines (`expires_at_ms`), `approval.resolved`, usage | P1 (D-02, D-16) |
| `task_id`, the `TaskContext` ContextVar (X-6), receipts, persisted undo | P2 (D-03…D-05) |
| Any new UI-only method, feature advertisement, or `STUB` removal | P1–P7 |
| Signed owner auth, `owner_auth.challenge`, `AI_AGENT_OWNER_AUTH_MODE` | P8 (D-01) |
| Replacing the shell classifier's composed blocked set with P3's current snapshot | P4 WP4.3 (A-4); review C1 brings the initial check forward to P0 WP0.1b |
| The owner-added cloud-drive carve-out (`folders.add` of iCloud Drive or a `~/Library/CloudStorage/<provider>` folder) | P3 (A-3). P0 keeps both blocked and only provides the `liftable` / `lifted` mechanism (§6.1) |
| Any change to computer use, the shell sandbox profile, or the audit log | none (unchanged) |

## 3. Preconditions

- `poetry install` (the lock includes `trafilatura` and Playwright), then `poetry run pytest`
  green on `redesign/main`. Record pass and skip counts in each WP's PR.
- No earlier phase. WP dependencies are in §9.
- The app needs no new `features` for P0. P0 registers no new IPC method, so `auth.hello`'s
  feature list is unchanged.

## 4. Decisions applied

| Decision | How P0 applies it |
|---|---|
| D-01 | The `OwnerAuthVerifier` port and the `AssertedOwnerAuth` adapter. T0 `tool.confirm` reads the claim only through the port. The asserted rule is unchanged: the JSON literal `true`, on the authenticated socket, from the card's own connection (that check stays where it is). Per A-12 the claim is an `OwnerAuthClaim` that carries the request's `connection_id`, and the verifier exposes `mode`. |
| D-07 (hotfix part) | The always-blocked set is enforced in `_path_security.py` on every read and write, including through symlinks, before the folder store exists. `/private` is **not** blocked. A-2 adds the backend's install root and its `.env`. A-3's cloud-drive folders stay blocked in P0; the `~/Library` entries are marked `liftable` so P3 can lift exactly an owner-added cloud-drive folder. |
| D-09 | `SealedDocument(path, key, aad, max_bytes)` extracted from `allow_store.py`, with `SealedLoad(state: ok \| missing \| damaged)`. Purpose keys are `hmac(master, b"<purpose>-key:v1")`. |
| D-10 | `broadcast_lifecycle` (global `seq`, broadcast domains only) and `send_task_event` (request id as envelope id, per-task `task_seq` from 1, no `seq`). |
| D-21 | The X-9 guard, parameterised by one constant, `UI_ONLY_METHODS`. |
| D-22 | No state-changing method exists in P0. The X-3 builder and the doc carry the rule ("no content in audit records") for later phases. |
| D-23 | `docs/redesign-protocol.md` and its doc test. Every later wire change lands in the same commit as its doc. |
| D-24 | `ErrorReason` with exactly the 17 reasons, one code per reason, and one builder. |

**Spec-level decisions**

- **P0-D1 · Blocked comes before everything else.** `normalize_user_path` checks the *lexical*
  spelling against the blocked set before it touches the filesystem, then the *resolved*
  spelling, and only then the root check.
  - A blocked path always gets the blocked error, even when it doesn't exist or is outside every
    root.
  - So `~/.ssh/missing` and `~/.ssh/id_ed25519` look the same to the model: no existence oracle.
- **P0-D2 · Two spellings on each side, folded.** Every candidate is probed as its `normpath`
  spelling and its resolved spelling, and every blocked entry is stored in both spellings.
  Comparison uses `fold_path` (§6.1):
  - NFC;
  - the `/System/Volumes/Data` prefix removed;
  - trailing `/` removed;
  - case folded.

  APFS is case-insensitive and normalisation-insensitive, and the firmlink spelling reaches the
  same inode. Over-blocking on a case-sensitive volume is a tightening, so it's acceptable.
- **P0-D3 · Link operations probe the target too.** For `delete`, `move` and direct `rename` of
  a symlink, the link's lexical path, its resolved parent **and** its resolved target are all
  probed. The agent can't move or trash a link that points into a blocked location; the owner
  can, in Finder. One rule, no exceptions.
- **P0-D4 · App-data folders are blocked whole only when they're dedicated.**
  `memory_root.parent` and `audit_log_path.parent` are blocked as a whole unless that folder is
  *shared*. Shared means any of:
  - `/`, home, or an ancestor of home;
  - a temp root (`/tmp`, `/private/tmp`, `/var/tmp`, `/private/var/tmp`, `/var/folders`,
    `/private/var/folders`, `tempfile.gettempdir()`);
  - `/private`, `/private/var`, `/var` or `/Volumes`;
  - an ancestor-or-equal of an allowed root.

  For a shared parent the set holds `memory_root` itself, each name in `SEALED_STORE_NAMES` under
  the parent, and the audit file plus its rotated siblings (a name-prefix entry). A WARNING is
  logged. This avoids blacking out all of home when someone sets `AI_AGENT_MEMORY_ROOT=~/mem`.
- **P0-D5 · One set, built once; callers can't opt out.** Composition builds the set from
  `Config` once at startup and injects it. `normalize_user_path(..., blocked=None)` and every
  files class built without `blocked=` fall back to `default_blocked_set()`, a cached home-only
  set. No code path runs without a blocked set.
- **P0-D6 · A blocked root doesn't stop startup.** An allowed root that lies inside a blocked
  location stays configured, every check on it refuses, and composition logs one ERROR naming the
  root and the entry. That's a minimal-risk hotfix: no new startup failure mode.
- **P0-D7 · Error class.** Blocked refusals are
  `AgentError(ErrorCode.PERMISSION, …, context={"reason": "blocked_path", "blocked": <label>})`.
  `PERMISSION` is an owner-error type (`tools/executor.py:25`), so a blocked path never trips the
  files circuit breaker.
- **P0-D8 · One code per reason.** `invalid_params` → −32602, `store_unavailable` → −32603, every
  other reason → −32600. Only `reason_error` chooses the code, so phases can't diverge.
- **P0-D9 · `task_seq` mechanics.**
  - The counter is keyed by the envelope request id (one task per request, D-03).
  - Assigning a number and sending happen under one per-request `asyncio.Lock`, so wire order
    equals `task_seq` order.
  - An event refused before sending (request not in flight, client gone) consumes no number. A
    transport failure during the send does, which leaves a gap.
  - App rule: drop any event whose `task_seq` is ≤ the last one seen for that request. Gaps are
    allowed.
- **P0-D10 · Broadcasts reach authenticated clients only.** Today `IPCServer.broadcast`
  (`ipc/server.py:853-859`) writes to every socket in `_clients`, including one that hasn't sent
  `auth.hello` (clients are added at `server.py:535`, before auth). P0 adds
  `ClientConnection.authenticated` and skips clients without it. That closes an existing pre-auth
  leak of session, notes and memory events, and it's required before any Settings state is
  broadcast.
- **P0-D11 · Where the owner-auth claim lives.**
  - The claim stays in the `owner_authenticated` param, read only by
    `contracts.ports.owner_auth.OwnerAuthClaim.from_params(connection_id, params)` (P0-D16).
  - The asserted rule is a pure function in contracts, which `AssertedOwnerAuth` wraps.
  - `InfrastructureHandlers` falls back to that rule only when no verifier was injected, which
    happens only for objects tests build without `__init__`. `main.py` always injects one; a
    static test proves it.
- **P0-D12 · `SealedDocument` reports, the store logs.** `SealedDocument` never logs; it returns
  typed problems and the store decides. `shell/allow.bin` keeps:
  - the same AAD, `b"shell-allow:v1"`;
  - the same JSON shape, `{"version": 1, "commands": [...]}`;
  - the same key, `hmac(master, b"shell-allow-key:v1")`.
- **P0-D13 · WP order.** The protocol doc and the X-9 guard come before the first wire change
  (WP0.3 before WP0.4), so every wire change ships with its doc (D-23). Mapping from the suggested
  order:

  | Suggested | This spec |
  |---|---|
  | WP0.1 | WP0.1 |
  | WP0.2 | WP0.2 |
  | WP0.5 | WP0.3 |
  | WP0.3 | WP0.4 |
  | WP0.4 | WP0.5 |
- **P0-D14 · Clock names.** `Clock.wall_ms() -> int` and `Clock.monotonic_ms() -> int`, both in
  integer milliseconds. No other clock method exists (no `now_ms`, `monotonic()` or seconds).
- **P0-D15 · The backend's own code and secrets are blocked (A-2).** `build_blocked_set` takes
  `install_root` (the resolved checkout or install folder, `config._get_project_root()`, which
  holds `.env`, `.ai-agent-security/`, `agent_host/` and `scripts/`) and `env_files` (every `.env`
  the running backend could load: `install_root/.env` and `Path.cwd()/.env`). Labels:
  `"the agent's install folder"` and `"the agent's .env"`. `default_blocked_set()` includes the
  install root too, so no call site can skip it.
- **P0-D16 · One claim type (A-12).** `OwnerAuthClaim(connection_id, asserted, envelope)` is built
  only by `OwnerAuthClaim.from_params(connection_id, params)`. `asserted` is the raw
  `owner_authenticated` value (so `"true"` stays distinguishable from `true`); `envelope` is the
  P8 `owner_auth` object when it is a JSON object. Every verifier takes the claim object.
- **P0-D17 · Caller-allocated `task_seq` (requested by P2).** `send_task_event` takes an optional
  `task_seq`. When given, the bridge sends that number and keeps no counter for the request. P2's
  `TaskJournal.emit` is the only caller that passes it, and from P2 on every request-scoped event
  goes through `TaskJournal.emit` (P2-D13). Before P2 (P1's `approval.resolved`) the bridge
  allocates as in P0-D9.
- **P0-D18 · Feature flags (requested by P1, P2, P5, P7).** Handler names are advertised
  automatically. A flag that is not a handler name (`system.approval_events`, `result.usage`,
  `system.task_events`, `system.step_events`, `system.plan_events`, `prompt.plan_ref`,
  `prompt.doc_context`) is added only through `IPCServer.advertise_feature(name)`, and the same
  name is appended to `handle_version`'s list in the same WP. No other spelling (`add_feature`,
  `advertise`) exists.
- **P0-D19 · Swift accessors are P0's (WP0.6).** `IPCClient.backendFeatures: Set<String>` and
  `IPCClient.supports(_:)`; `AppState.backendFeatures` and `AppState.supportsBackendFeature(_:)`
  forward to them. A refused RPC with a string `data.reason` throws
  `IPCRequestError.refused(reason:message:data:)`. Later phases use exactly these names.

## 5. Current code (verified)

**Path checks and the files tool**

| Where | What it does today |
|---|---|
| `agent_host/adapters/tools/_path_security.py:21-109` | `normalize_user_path(raw_path, *, allowed_roots, must_exist, operate_on_symlink_path=False, check_target_root=True)`: expands, resolves and checks roots. No blocked list. |
| `_path_security.py:112-117` | `path_within_roots`: exact, case-sensitive parent test. |
| `adapters/tools/files/plugin.py:112-138` | `FilesPlugin.__init__`: resolves roots, then builds `FileChanges` and `FileFinder`. |
| `files/plugin.py:246-278` | `read` and `info` use `normalize_user_path` with `must_exist=True`, then `read_file` / `file_info`. |
| `files/find.py:24-36` | `FileFinder` holds the roots and builds a `FileScanner`. |
| `files/find.py:74-81` | Every Spotlight or scanner hit is re-checked with `normalize_user_path`. |
| `files/scan.py:88-102` | `FileScanner` holds resolved roots. |
| `files/scan.py:166-178` | The scanner walks without following links and prunes dirs (hidden only when `include_hidden=False`, the `_EXCLUDED_TOP_LEVEL_DIRS` and noisy names). **`include_hidden=True` walks `~/.ssh`, `~/.config` and the rest, and reads content heads (`scan.py:217-234`) before `find.py` filters the hit.** |
| `files/scan.py:198-206` | File symlinks are resolved through `normalize_user_path`. |
| `files/scan.py:353-382` | Home walk order (Downloads, Desktop, …). |
| `files/changes.py:34-52` | `FileChanges.__init__` builds `FilePlanBuilder` and `FileOperationEngine`; `path()` normalizes and refuses a root itself. |
| `files/changes.py:159-172` | `item_path` handles a symlink as a link (`operate_on_symlink_path=True, check_target_root=False`). |
| `files/changes.py:185-268` | `direct` covers `create_folder`, `rename`, `copy` and `undo`; `reverse` handles undo. |
| `files/plan.py:70-78` | `FilePlanBuilder` resolves roots. |
| `files/plan.py:149-162` | `_normalize_path`. |
| `files/plan.py:223-254` | src and dest normalisation for `propose`. |
| `files/operation_engine.py:50-62` | `FileOperationEngine` resolves roots. |
| `files/operation_engine.py:486-530` | Paths are re-validated at execution time (TOCTOU). |
| `files/io.py:11-30` | `open_regular` walks components with `O_NOFOLLOW`, so a symlink swapped in after the check is not followed on `read`. |

**Prompts, composition and config**

| Where | What it does today |
|---|---|
| `core/handlers/infrastructure.py:144,188` | `normalize_path_fn` is injected (FIX-A). |
| `core/handlers/infrastructure.py:479-512` | `input_paths` checks use `allowed_roots=list(self._config.allowed_roots)`. A failure sends `ErrorMessage.invalid_request(request_id, f"Invalid input_paths[{idx}]: {msg}")`. |
| `agent_host/main.py:316-323` | `_build_strict_tool_executor(config, …)`. |
| `main.py:579-580,618` | Imports `normalize_user_path` and passes it as `normalize_path_fn`. |
| `main.py:1096-1102` | The CLI builds `FilesPlugin` with `cli_roots`. |
| `agent_host/composition.py:17-84` | `_build_strict_tool_executor` passes `allowed_roots` to `FilesPlugin`. |
| `composition.py:156-212` | `register_shell`: the allow store at `config.memory_root.parent / "shell" / "allow.bin"` (`:178-182`); the computer-use shell context (`:204-212`). |
| `agent_host/config.py:37-48` | Defaults: audit `~/.local/share/ai-agent/audit.log`, memory `~/Library/Application Support/AIAgent/memory`. |
| `config.py:53-59` | Default roots `[home]`. |
| `config.py:207-218` | `AI_AGENT_AUDIT_LOG_PATH`, `AI_AGENT_MEMORY_ROOT` and `AI_AGENT_ALLOWED_ROOTS`. |

**Sealed files, keys and owner auth**

| Where | What it does today |
|---|---|
| `adapters/tools/shell/allow_store.py:30,53` | `_AAD = b"shell-allow:v1"`, `MAX_BYTES = 4_000_000`. |
| `allow_store.py:95-151` | Fail-closed load: `O_NOFOLLOW`, regular file, uid, mode `& 0o077 == 0`, size cap, AES-GCM. Any failure gives an empty store plus a WARNING. |
| `allow_store.py:155-212` | Atomic save: `.pending-<hex>` with `O_EXCL\|O_NOFOLLOW`, mode 0600, fsync, `os.replace` and a directory fsync inside a 0700 directory; `AdapterError` on failure. |
| `agent_host/memory/store.py:483-496` | `computer_checkpoint_cipher()` = `hmac(master, b"computer-checkpoint-key:v1")`; `shell_allow_key()` = `hmac(master, b"shell-allow-key:v1")`. |
| `agent_host/memory/crypto.py:39-71` | `CryptoBox` (AES-256-GCM, 32-byte key, `EncryptedBlob` JSON). |
| `core/handlers/infrastructure.py:679-764` | `handle_tool_confirm`. Lines 735-748: for `approval-*` ids it reads `owner_authenticated = request.params.get("owner_authenticated") is True` and stores `(decision, owner_authenticated)` in `approval_responses`. The same-client check is at `:709-717`. |
| `adapters/ipc_approval.py:83-95` | `_decide`: a card with `requires_owner_auth` and an answer without auth is `"deny"`. |

**IPC, events and errors**

| Where | What it does today |
|---|---|
| `core/services/ipc_bridge.py:41` | A global `_lifecycle_seq` counter. |
| `ipc_bridge.py:107-152` | `send_request_message` / `_deliver_request_message` (outbox, in-flight check). |
| `ipc_bridge.py:268-321` | `broadcast_system_message`, `broadcast_session_event`, `broadcast_notes_event` and `broadcast_memory_event`, each stamping `seq`. |
| `contracts/types/ipc_messages.py:351-385` | `ErrorMessage.create(request_id, code, message, *, data=None)`. |
| `ipc_messages.py:515-533` | `SystemMessage.lifecycle_event(request_id, *, domain, action, payload)`. |
| `agent_host/ipc/server.py:105-131` | `ClientConnection` dataclass. |
| `server.py:535` | A client is added to `_clients` before auth. |
| `server.py:573,606-616` | The auth gate is a local `auth_complete`. |
| `server.py:853-859` | `broadcast` sends to all clients. |
| `server.py:288-298` | `_auth_feature_list` = base features plus the registered handlers. |

**Model-facing surfaces, the doc-test pattern and architecture tests**

| Where | What it does today |
|---|---|
| `agent_host/schema_validator.py:121-159,226-253` | Function declarations are the schema ids. `validate_tool_call` raises `SchemaNotFoundError` for unknown names. |
| `core/orchestrator.py:1480` | Validation runs before device proxying (`:2290-2300`). |
| `schemas/request_permission.json` `tool.enum` | Six tool names. |
| `agent_host/computer_use/actions.py:33` | `ACTION_NAMES` (computer-use model actions). |
| `tests/unit/test_cu_screen_state.py:845-856` | The doc-example regex `<!-- example: name -->` plus a json fence. |
| `tests/unit/test_architecture_rules.py:56-81` | Contracts stdlib only. |
| `test_architecture_rules.py:194-223` | Core can't import `agent_host.memory`, `.ipc` or `.tools`. |
| `test_architecture_rules.py:300-320` | No cross-adapter-package imports. |
| `test_architecture_rules.py:479-486` | `main.py` < 1500 lines (it is 1395 today). |

**Swift: the shell sandbox and the app**

| Where | What it does today |
|---|---|
| `ui/AIAgentUI/Services/Shell/SandboxProfile.swift:10-36,51-59,205` | The shell profile is `(allow default)` (**reads are allowed everywhere**), then `(deny file-write*)` with writes re-allowed in roots. `defaultDeniedWrites` = every top-level home dot entry (`~/.*`), `~/.ssh`, `~/.config` and `~/Library`. |
| `adapters/tools/shell/classifier.py:68,402-427` | A read naming `.ssh`, `.aws`, `.gnupg`, `.docker`, `.kube`, `.config`, `.env*`, `library/keychains`, `.netrc`, `.git-credentials` and other names is "reads sensitive file", so it gets a card. |
| `ui/…/State/AppState.swift:3149-3182` | A lifecycle event with `seq` ≤ last is dropped; unknown domains hit `default: break`. |
| `AppState.swift:4294` | `lastLifecycleSeq = 0` on disconnect. |
| `ui/…/IPC/IPCClient.swift:350-376` | `requiredBackendFeatures` (P0 adds nothing). |
| `IPCClient.swift:1397-1414` | System lifecycle events are decoded; the request id is ignored. |
| `ui/…/IPC/MessageProtocol.swift:301-305` | `ErrorData` already decodes `data: [String: AnyCodable]?`. |
| `ui/…/Models/Redesign/RunEventStream.swift:59-60` | Prompt errors are shown as `error.message`. |
| `ui/…/Services/Permissions/PermissionStore.swift:208-238` | The display-only `isBlocked` (`~/Library`, `~/.ssh`, any `Keychains` component), per C10. |

## 6. Design

### 6.1 Contracts (Ring 0)

All new contracts files import only the standard library and `agent_host.contracts.*`.
`test_no_external_framework_imports` and `test_no_imports_from_outer_rings` prove it.

#### `agent_host/contracts/ports/roots.py` (new; X-7 set part; P3 adds `RootsSnapshot` and `RootsProvider` to this module)

```python
"""Always-blocked locations (D-07, X-7). Pure string matching on absolute paths.

Resolution (symlinks, ``..``) happens in ``adapters/tools/_path_security.py``; this module
only compares already-absolute spellings. P3 adds ``RootsSnapshot`` and ``RootsProvider``
here; a snapshot carries one ``BlockedSet``.
"""

from __future__ import annotations

import unicodedata
from collections.abc import Iterable
from dataclasses import dataclass
from typing import Final

DATA_VOLUME_PREFIX: Final = "/System/Volumes/Data"
BLOCKED_REASON: Final = "blocked_path"


def fold_path(path: str) -> str:
    """Comparison key for an absolute path on APFS.

    1. NFC-normalise; 2. drop a leading ``/System/Volumes/Data`` (case-insensitively) so the
    firmlink spelling equals the plain one; 3. drop trailing ``/`` (``/`` stays ``/``);
    4. casefold, then NFC again (casefold can denormalise).
    """
    text = unicodedata.normalize("NFC", path)
    prefix = DATA_VOLUME_PREFIX.casefold()
    lowered = text.casefold()
    if lowered == prefix:
        text = "/"
    elif lowered.startswith(prefix + "/"):
        text = text[len(DATA_VOLUME_PREFIX):]
    text = text.rstrip("/") or "/"
    return unicodedata.normalize("NFC", text.casefold())


@dataclass(frozen=True)
class BlockedEntry:
    """One blocked location.

    ``key`` is ``fold_path`` of an absolute path and is never ``/``. With ``name_prefix``
    empty, the entry blocks ``key`` and everything under it. With ``name_prefix`` set
    (folded), it blocks only children of ``key`` whose first component starts with it
    (the audit log's rotated siblings when its folder is shared, P0-D4).

    ``path`` is the unfolded absolute spelling the entry was built from (display and P3's
    ``folders.list``; never used for matching). ``liftable`` is True only for the ``~/Library``
    home entries: P3 may lift such an entry inside an owner-added cloud-drive folder (A-3).
    P0 never lifts anything.
    """

    key: str
    label: str
    name_prefix: str = ""
    path: str = ""
    liftable: bool = False

    def __post_init__(self) -> None:
        if not self.key.startswith("/") or self.key == "/" or fold_path(self.key) != self.key:
            raise ValueError(f"BlockedEntry key must be a folded absolute path, not {self.key!r}")
        if not self.label:
            raise ValueError("BlockedEntry needs a label")
        if self.name_prefix and ("/" in self.name_prefix
                                 or fold_path("/" + self.name_prefix) != "/" + self.name_prefix):
            raise ValueError("name_prefix must be one folded path component")

    def covers(self, folded: str) -> bool:
        if not self.name_prefix:
            return folded == self.key or folded.startswith(self.key + "/")
        if not folded.startswith(self.key + "/"):
            return False
        first = folded[len(self.key) + 1:].split("/", 1)[0]
        return first.startswith(self.name_prefix)


@dataclass(frozen=True)
class BlockedSet:
    """The always-blocked set. Never empty; order decides which label an error shows.

    ``lifted`` holds folded keys of owner-added cloud-drive folders (A-3, set only by P3 through
    ``with_lifted``). Inside a lifted key a ``liftable`` entry does not match; every other entry
    still does. P0 always builds sets with ``lifted == ()``.
    """

    entries: tuple[BlockedEntry, ...]
    lifted: tuple[str, ...] = ()

    def __post_init__(self) -> None:
        if not self.entries:
            raise ValueError("BlockedSet must not be empty")
        for key in self.lifted:
            if fold_path(key) != key or not any(
                    e.liftable and e.covers(key) and key != e.key for e in self.entries):
                raise ValueError(f"lifted key {key!r} must sit strictly inside a liftable entry")

    def _is_lifted(self, folded: str) -> bool:
        return any(folded == k or folded.startswith(k + "/") for k in self.lifted)

    def match(self, path: str) -> BlockedEntry | None:
        """The first entry covering absolute ``path`` (any spelling), or None. A liftable
        entry is skipped for a path inside a lifted key."""
        if not path.startswith("/"):
            raise ValueError("BlockedSet.match needs an absolute path")
        folded = fold_path(path)
        lifted = self._is_lifted(folded) if self.lifted else False
        for entry in self.entries:
            if entry.covers(folded) and not (lifted and entry.liftable):
                return entry
        return None

    def with_lifted(self, keys: Iterable[str]) -> "BlockedSet":
        """The same entries with ``lifted`` replaced (P3 only; validated in __post_init__)."""
        return BlockedSet(self.entries, tuple(sorted(dict.fromkeys(fold_path(k) for k in keys))))

    def match_any(self, paths: Iterable[str]) -> BlockedEntry | None:
        for path in paths:
            hit = self.match(path)
            if hit is not None:
                return hit
        return None

    @property
    def labels(self) -> tuple[str, ...]:
        return tuple(dict.fromkeys(entry.label for entry in self.entries))
```

#### `agent_host/contracts/types/store_state.py` (new)

```python
"""Typed state of a sealed store load (D-09). Ports return it; the wire's ``store_state``
uses ``ok`` and ``damaged`` (``missing`` is internal: no file yet)."""

from typing import Final, Literal, get_args

StoreState = Literal["ok", "missing", "damaged"]
STORE_STATES: Final[frozenset[str]] = frozenset(get_args(StoreState))
```

#### `agent_host/contracts/types/ipc_errors.py` (new; X-3)

```python
"""Error reasons for redesign IPC methods (D-24, X-3). The UI branches on data.reason only."""

from __future__ import annotations

import json
from collections.abc import Mapping
from types import MappingProxyType
from typing import Any, Final, Literal, get_args

from agent_host.contracts.types.ipc_messages import ErrorMessage

ErrorReason = Literal[
    "invalid_params", "not_found", "owner_auth_required", "owner_auth_invalid",
    "above_floor", "locked", "version_conflict", "store_unavailable",
    "not_owner", "not_in_flight", "busy", "expired", "superseded", "capability_missing",
    "blocked_path", "outside_ceiling", "cap",
]
ERROR_REASONS: Final[frozenset[str]] = frozenset(get_args(ErrorReason))

CODE_MALFORMED: Final = -32602   # ErrorMessage.INVALID_PARAMS
CODE_REFUSED: Final = -32600     # ErrorMessage.INVALID_REQUEST
CODE_INTERNAL: Final = -32603    # ErrorMessage.INTERNAL_ERROR

REASON_CODES: Final[Mapping[str, int]] = MappingProxyType({
    reason: (CODE_MALFORMED if reason == "invalid_params"
             else CODE_INTERNAL if reason == "store_unavailable"
             else CODE_REFUSED)
    for reason in get_args(ErrorReason)
})


class RequestRefused(Exception):
    """Raised by use cases; the IPC handler turns it into ``reason_error`` (never logged
    with content: ``message`` is owner-facing text without typed/command/note content)."""

    def __init__(self, reason: ErrorReason, message: str, *,
                 extra: Mapping[str, Any] | None = None) -> None:
        if reason not in ERROR_REASONS:
            raise ValueError(f"Unknown error reason {reason!r}")
        super().__init__(message)
        self.reason: ErrorReason = reason
        self.message = message
        self.extra: Mapping[str, Any] = MappingProxyType(dict(extra or {}))


def reason_error(request_id: str, reason: ErrorReason, message: str, *,
                 extra: Mapping[str, Any] | None = None) -> ErrorMessage:
    """``ErrorMessage`` with ``data = {"reason": reason, **extra}`` and the reason's code.

    Raises ValueError for an unknown reason, an ``extra`` that sets ``reason``, or data
    that is not JSON (NaN, non-str keys, objects).
    """
    if reason not in ERROR_REASONS:
        raise ValueError(f"Unknown error reason {reason!r}")
    data: dict[str, Any] = {"reason": reason}
    if extra:
        if "reason" in extra:
            raise ValueError("extra must not set 'reason'")
        data.update(extra)
    json.dumps(data, allow_nan=False)
    return ErrorMessage.create(request_id, REASON_CODES[reason], message, data=data)


def refusal_error(request_id: str, refusal: RequestRefused) -> ErrorMessage:
    return reason_error(request_id, refusal.reason, refusal.message, extra=refusal.extra)
```

#### `agent_host/contracts/types/ipc_messages.py` (modified; X-2)

Add these after `PROTOCOL_VERSION`:

```python
# D-10: Settings-style state, broadcast with the global seq to every authenticated client.
# "owner_auth" is P8's owner_auth.changed (requested by P8).
BROADCAST_DOMAINS: frozenset[str] = frozenset({"permissions", "rules", "folders", "privacy",
                                               "notes", "owner_auth"})
# D-10: request-scoped, envelope id = the prompt's request id, per-task task_seq, no seq.
REQUEST_DOMAINS: frozenset[str] = frozenset({"task", "step", "plan", "approval", "doc"})
_EVENT_ACTION_RE = re.compile(r"^[a-z][a-z_]{0,39}$")


def validate_event_action(action: str) -> str:
    if not isinstance(action, str) or not _EVENT_ACTION_RE.fullmatch(action):
        raise ValueError(f"Invalid lifecycle action {action!r}")
    return action
```

Add this classmethod to `SystemMessage`, after `lifecycle_event` (it reuses `lifecycle_event`):

```python
    @classmethod
    def task_event(cls, request_id: str, *, domain: str, action: str, task_seq: int,
                   payload: dict[str, Any] | None = None) -> "SystemMessage":
        """Request-scoped lifecycle event (D-10): id = request_id, payload.task_seq, no seq."""
        if domain not in REQUEST_DOMAINS:
            raise ValueError(f"{domain!r} is not a request-scoped domain")
        validate_event_action(action)
        if isinstance(task_seq, bool) or not isinstance(task_seq, int) or task_seq < 1:
            raise ValueError("task_seq must be an int >= 1")
        body = dict(payload or {})
        if "task_seq" in body:
            raise ValueError("payload must not set task_seq")
        body["task_seq"] = task_seq
        return cls.lifecycle_event(request_id, domain=domain, action=action, payload=body)
```

Add `import re` at the top, and add `"BROADCAST_DOMAINS"`, `"REQUEST_DOMAINS"` and
`"validate_event_action"` to `__all__`.

#### `agent_host/contracts/ports/owner_auth.py` (new; X-4)

```python
"""Owner authentication (D-01). Every owner-auth check goes through OwnerAuthVerifier.

Phases 0-7 run AssertedOwnerAuth: the claim is the JSON literal ``true`` on a request that
arrived over the authenticated socket (the IPC server refuses every method before
auth.hello). Card answers additionally come from the connection that received the card;
that check stays in the handler. Phase 8 adds SignedOwnerAuth behind the same port.
No handler reads ``owner_authenticated`` directly: build an ``OwnerAuthClaim`` with
``OwnerAuthClaim.from_params``.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from typing import Final, Literal, Protocol

from agent_host.contracts.types.ipc_errors import ErrorReason

OwnerAuthMode = Literal["asserted", "signed"]
OwnerAuthState = Literal["verified", "absent", "invalid"]
OWNER_AUTH_PARAM: Final = "owner_authenticated"
OWNER_AUTH_ENVELOPE_PARAM: Final = "owner_auth"  # P8's signed envelope (D-01 phase 8)


@dataclass(frozen=True)
class OwnerAuthClaim:
    """What a request offers as owner authentication (A-12). Built by the IPC handler from the
    request, never by a tool or the model."""

    connection_id: str                       # str(client.address) of the request's connection
    asserted: object | None                  # raw params["owner_authenticated"]; None when absent
    envelope: Mapping[str, object] | None = None  # params["owner_auth"] when a JSON object (P8)

    @classmethod
    def from_params(cls, connection_id: str,
                    params: Mapping[str, object]) -> "OwnerAuthClaim":
        raw = params.get(OWNER_AUTH_ENVELOPE_PARAM)
        return cls(connection_id=connection_id, asserted=params.get(OWNER_AUTH_PARAM),
                   envelope=raw if isinstance(raw, Mapping) else None)


@dataclass(frozen=True)
class OwnerAuthResult:
    state: OwnerAuthState
    mode: OwnerAuthMode
    detail: str = ""  # for logs only; never sent to the app or the model
    # P8 (requested by P8): a signed verifier sets the D-24 reason it refused with
    # (owner_auth_required | owner_auth_invalid | expired | busy | store_unavailable), the
    # verified key's fingerprint and a display message. Asserted mode leaves them unset.
    reason: ErrorReason | None = None
    key_fp: str | None = None
    message: str = ""

    @property
    def verified(self) -> bool:
        return self.state == "verified"

    def audit_fields(self) -> dict[str, object]:
        """Merged into every call site's own audit record (D-22): no claim content."""
        return {"owner_authenticated": self.verified,
                "owner_auth_via": self.mode if self.verified else None,
                "owner_key_fp": self.key_fp if self.verified else None}


def verify_asserted_claim(claim: object | None) -> OwnerAuthResult:
    """The asserted rule: only the JSON literal ``true`` verifies; missing/``false`` is
    absent; anything else (``"true"``, ``1``, objects) is invalid."""
    if claim is True:
        return OwnerAuthResult("verified", "asserted")
    if claim is None or claim is False:
        return OwnerAuthResult("absent", "asserted")
    return OwnerAuthResult("invalid", "asserted", detail=f"claim type {type(claim).__name__}")


def owner_auth_error_reason(result: OwnerAuthResult) -> ErrorReason | None:
    """D-24 reason for a failed check (``None`` when verified). ``result.reason`` wins when
    a verifier set it; otherwise absent → owner_auth_required, invalid → owner_auth_invalid."""
    if result.state == "verified":
        return None
    if result.reason is not None:
        return result.reason
    return "owner_auth_required" if result.state == "absent" else "owner_auth_invalid"


class OwnerAuthVerifier(Protocol):
    @property
    def mode(self) -> OwnerAuthMode: ...

    def verify(self, method: str, params: Mapping[str, object],
               claim: OwnerAuthClaim) -> OwnerAuthResult:
        """Verify ``claim`` for exactly this ``method`` and ``params``. Must not raise."""
        ...
```

Every call site in P3–P8 has this shape (the method is a string literal, P8 §6.2.5):

```python
result = owner_auth.verify("folders.add", request.params,
                           OwnerAuthClaim.from_params(str(client.address), request.params))
if not result.verified:
    reason = owner_auth_error_reason(result)  # never None here
    ...refuse with reason_error(request.id, reason, result.message or <default text>)
```

#### `agent_host/contracts/ports/clock.py` (new; X-5)

```python
"""Injectable time (X-5). Wall time spans restarts (undo windows, expiries); monotonic time
measures durations inside one process and never goes backwards."""

from typing import Protocol


class Clock(Protocol):
    def wall_ms(self) -> int:
        """Unix epoch milliseconds (may jump with NTP/manual changes)."""
        ...

    def monotonic_ms(self) -> int:
        """Milliseconds from an arbitrary origin; only differences are meaningful."""
        ...
```

Every new type above is re-exported from the module that defines it. Don't add them to
`contracts/ports/__init__.py`'s eager imports: keep import cost low, and keep the ruff F401
re-export trap from the memory notes from biting.

### 6.2 Core (Ring 1)

#### `agent_host/core/services/ipc_bridge.py` (modified; X-2)

In `__init__`, add:

```python
        self._task_seq: dict[str, int] = {}
        self._task_locks: dict[str, asyncio.Lock] = {}
```

New methods:

```python
    _TASK_SEQ_SOFT_CAP = 512

    async def broadcast_lifecycle(self, domain: str, action: str,
                                  payload: Mapping[str, Any]) -> int:
        """D-10 broadcast. Returns the global seq it carried."""
```

`broadcast_lifecycle` algorithm:

1. If `domain not in BROADCAST_DOMAINS`, raise `ValueError` (a programming error, never a wire
   error).
2. Call `validate_event_action(action)`.
3. Set `body = dict(payload)`, then `json.dumps(body, allow_nan=False)`. A failure raises
   `ValueError`.
4. Build `msg = SystemMessage.lifecycle_event(str(uuid.uuid4()), domain=domain, action=action,
   payload=body)`.
5. Set `seq = next(self._lifecycle_seq)`, so the counter is shared with the session, notes and
   memory events and stays strictly increasing across all of them. Then `msg.system["seq"] = seq`.
6. `await self.broadcast_system_message(msg)` (transport errors are logged and swallowed, as
   today), then `return seq`.

Mutating-handler convention for P1–P8: audit → commit → reply → `broadcast_lifecycle`.

```python
    async def send_task_event(self, *, client: Any, request_id: str, domain: str, action: str,
                              payload: Mapping[str, Any], require_in_flight: bool = True,
                              task_seq: int | None = None) -> bool:
        """D-10 request-scoped event. True when delivered. ``task_seq`` given = the caller
        (P2's TaskJournal.emit) allocated it (P0-D17); None = the bridge allocates."""

    def release_task_events(self, request_id: str) -> None:
        """Forget the request's task_seq counter (call when the task ends)."""

    def is_request_cancelled(self, request_id: str) -> bool:
        """True when the request's owner (or its disconnect) cancelled it (``_mark_cancelled``,
        the set shared with the runtime, ``main.py:407-413``). Requested by P1 (P1-D4)."""
        return request_id in self._cancelled
```

`send_task_event` algorithm:

1. Check that `domain in REQUEST_DOMAINS`, validate the action, check that the payload is a JSON
   object with no `task_seq` key, and run `json.dumps(..., allow_nan=False)`. Any failure raises
   `ValueError` before any number is used.
2. If `require_in_flight` and not `self.is_request_in_flight(request_id)`, return `False` (no
   number used).
3. If not `self.client_is_connected(client)`, return `False` (no number used).
4. Get the lock with `lock = self._task_locks.setdefault(request_id, asyncio.Lock())`, then
   `async with lock:`
   1. if `task_seq` was given: check it is an `int ≥ 1` (not `bool`; else `ValueError`) and
      `n = task_seq`, leaving `self._task_seq` untouched; otherwise
      `n = self._task_seq.get(request_id, 0) + 1`, then `self._task_seq[request_id] = n`;
   2. `msg = SystemMessage.task_event(request_id, domain=domain, action=action, task_seq=n,
      payload=dict(payload))`;
   3. `delivered = await self.send_request_message(client=client, request_id=request_id,
      payload=msg.to_bytes(), require_in_flight=require_in_flight)`.
5. Run `self._evict_task_counters()`:
   - if `len(self._task_seq) > _TASK_SEQ_SOFT_CAP`, drop the counters and locks of request ids
     that aren't in `self._active_tasks`, oldest-inserted first, until at the cap;
   - an active request's counter is never evicted.
6. Return `delivered`.

Invariants:
- `task_seq` for one request id is strictly increasing on the wire and starts at 1.
- No request-scoped event carries `system.seq`.
- The envelope `id` is the request id.
- In P0 nothing calls `send_task_event` yet. P1 calls it directly for `approval.resolved` until P2
  lands. From P2 on, every request-scoped event (P1 `approval.*`, P2 `task.*`, P5 `step.*` and
  `plan.*`, P7 `doc.*`) goes through P2's `TaskJournal.emit`, which adds `task_id`, allocates
  `task_seq` per task and passes it here (P0-D17, P2-D13). `release_task_events` is called by P2
  when it drops a finished task from memory.

Add `import json` and `from collections.abc import Mapping`. Import the domain sets lazily
inside the methods, like the existing `SystemMessage` imports, or at module top from
`agent_host.contracts.types.ipc_messages` (contracts; allowed).

#### `agent_host/core/handlers/infrastructure.py` (modified; X-4 and the X-3 use)

1. The constructor (`:108`) gains a keyword parameter:
   `owner_auth: OwnerAuthVerifier | None = None`, stored as `self._owner_auth = owner_auth`.
   Import `OwnerAuthClaim`, `OwnerAuthVerifier` and `verify_asserted_claim` from
   `agent_host.contracts.ports.owner_auth`.
2. Add a private method:

   ```python
   def _verify_owner_auth(self, method: str, params: Mapping[str, object],
                          connection_id: str) -> bool:
       claim = OwnerAuthClaim.from_params(connection_id, params)
       verifier = self.__dict__.get("_owner_auth")
       if verifier is None:  # only objects built without __init__ (tests); main always injects
           return verify_asserted_claim(claim.asserted).verified
       try:
           return verifier.verify(method, params, claim).verified
       except Exception:  # a broken verifier denies, never approves
           logger.warning("owner auth verifier failed for %s", method, exc_info=True)
           return False
   ```
3. In `handle_tool_confirm`, replace `:738` with
   `owner_authenticated = self._verify_owner_auth("tool.confirm", request.params,
   str(client.address))`. Nothing else
   changes: the same order of checks, messages, `approval_responses` tuple shape and
   acknowledgement.
4. In `input_paths` (`:497-509`), the failure branch becomes:

   ```python
   if not _path_result.is_ok:
       err = _path_result.error
       detail = f"Invalid input_paths[{idx}]: {err.message}"
       if err.context.get("reason") == "blocked_path":
           message = reason_error(request_id, "blocked_path", f"Invalid request: {detail}",
                                  extra={"index": idx, "blocked": str(err.context.get("blocked", ""))})
       else:
           message = ErrorMessage.invalid_request(request_id, detail)
       await client.send(message.to_bytes())
       return
   ```
   The text is byte-identical to today's `invalid_request` form (`"Invalid request: " + detail`),
   and the code is −32600 either way. Only `data` is new. Import `reason_error` lazily inside the
   method, beside the existing `ErrorMessage` import.

No other core change. Core still imports nothing from `adapters`, `memory`, `ipc` or `tools`.

### 6.3 Adapters (Ring 2) and shared infrastructure

#### `agent_host/adapters/tools/_path_security.py` (modified; WP0.1)

New module-level API:

```python
ALWAYS_BLOCKED_HOME_ENTRIES: Final[tuple[str, ...]] = (
    ".ssh", ".gnupg", ".aws", ".config", ".kube", ".docker", ".netrc", ".git-credentials",
    "Library", ".local/share/ai-agent",
)
# Sealed stores that live beside memory_root (00 §5); blocked one by one when the parent
# folder is shared (P0-D4). Later phases add a name here when they add a store.
SEALED_STORE_NAMES: Final[tuple[str, ...]] = (
    "shell", "permissions", "rules", "folders", "receipts", "privacy", "owner_auth",
    # Original flat names remain blocked, including quarantined copies.
    "permissions.bin", "rules.bin", "folders.bin", "privacy.bin",
    "owner_auth.bin", "owner_auth.reset", "folders.fresh",
)
# Library entries P3 may lift for an owner-added cloud-drive folder (A-3).
LIFTABLE_HOME_ENTRIES: Final[frozenset[str]] = frozenset({"Library"})
_SHARED_SYSTEM_DIRS: Final[tuple[str, ...]] = (
    "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", "/var/folders",
    "/private/var/folders", "/private", "/private/var", "/var", "/Volumes",
)

def account_homes() -> tuple[Path, ...]:
    """The passwd home of this uid when it differs from Path.home() (HOME), else ()."""

def install_root() -> Path:
    """The running backend's checkout or install folder: config._get_project_root(), resolved."""

def build_blocked_set(*, home: Path, extra_homes: Sequence[Path] = (),
                      memory_root: Path | None = None, audit_log_path: Path | None = None,
                      allowed_roots: Sequence[Path] = (),
                      install_root: Path | None = None,
                      env_files: Sequence[Path] = ()) -> BlockedSet: ...

def default_blocked_set() -> BlockedSet:
    """build_blocked_set(home=Path.home(), extra_homes=account_homes(),
    install_root=install_root(), env_files=(install_root() / ".env",)), cached per
    (str(Path.home()), account_homes()); used whenever a caller passes no set (P0-D5)."""

def blocked_failure(display: Path, entry: BlockedEntry) -> Failure[Path]: ...
```

`build_blocked_set` algorithm. Every spelling below is added in two forms:
`os.path.normpath(abs)` (lexical) and `Path(abs).resolve(strict=False)` (resolved). Equal
folded keys are added once, keeping the first label.

1. For each `h` in `(home, *extra_homes)` and each `rel` in `ALWAYS_BLOCKED_HOME_ENTRIES`, add
   `h / rel` with label `"~/" + rel`, `path = str(h / rel)` and `liftable = rel in
   LIFTABLE_HOME_ENTRIES`. The home entries come first, so their labels win. Every other entry
   below has `liftable = False` and `path` set to its unfolded spelling.
1a. (A-2, P0-D15) If `install_root` is given, add it with label `"the agent's install folder"`.
   For each `f` in `env_files`, add `f` with label `"the agent's .env"`. An install root that is
   home, an ancestor of home or `/` is never added whole (only its `.env` files and its
   `.ai-agent-security/`, `agent_host/` and `scripts/` children, each with the install label), and
   one WARNING is logged.
2. If `memory_root` is given (absolute after `expanduser`):
   1. Add `memory_root` with label `_display(memory_root, home)`, where `_display` is the `~/…`
      form if the path is under home, else the absolute string.
   2. Let `parent = memory_root.parent`. If `_is_shared_dir(parent, home, allowed_roots)` is
      false, add `parent` (label `_display(parent)`). Otherwise, add `parent / name` for each
      `name` in `SEALED_STORE_NAMES` (label `_display(parent / name)`), plus, for each name
      ending in `.bin`, a name-prefix entry (key `fold(parent)`, `name_prefix = fold(name +
      ".")`) covering the quarantined copies `<name>.damaged-<ms>` (P4, P6), and log one WARNING:
      `"memory_root's folder %s is shared; blocking memory_root and the sealed stores only"`.
3. If `audit_log_path` is given:
   1. Let `parent = audit_log_path.parent`. If it isn't shared, add `parent`.
   2. Otherwise, add an entry with key `fold(parent)`, `name_prefix = fold(audit_log_path.stem
      + ".")` and label `_display(audit_log_path)`. Do this in both spellings of `parent`. Also
      add `audit_log_path` itself. Log one WARNING.
4. `_is_shared_dir(d, home, roots)`: fold both spellings of `d`. `d` is shared if it is `/`, an
   ancestor-or-equal of either spelling of any home, folded-equal to an item of
   `_SHARED_SYSTEM_DIRS` or to `tempfile.gettempdir()` (both spellings), or an ancestor-or-equal
   of any allowed root (both spellings).
5. Refuse to create an entry whose key folds to `/`: skip it and log ERROR. This is unreachable
   with the defaults.
6. Return `BlockedSet(tuple(entries))`.

`normalize_user_path` gains `blocked: BlockedSet | None = None` as its last keyword-only
parameter. The new algorithm (steps 3-4 and 6-7 are new; the rest keeps today's messages
verbatim):

1. Reject an empty path or a NUL byte (unchanged).
2. `try: candidate = Path(raw_path).expanduser()`; if not absolute,
   `candidate = Path.cwd() / candidate`. On `(OSError, RuntimeError, ValueError)`, fail
   VALIDATION with `"Invalid path '{raw_path}': {exc}"`, as today.
3. `blocked_set = blocked if blocked is not None else default_blocked_set()`.
   `lexical_path = Path(os.path.normpath(candidate))`.
4. **Lexical probe:** if `hit := blocked_set.match(str(lexical_path))`, return
   `blocked_failure(lexical_path, hit)`.
5. `resolved = candidate.resolve(strict=must_exist)` (unchanged, including its VALIDATION
   failure).
6. **Resolved probe:** if `hit := blocked_set.match(str(resolved))`, return
   `blocked_failure(lexical_path, hit)`. For link operations, `resolved` is the link's target
   (P0-D3).
7. Steps 7 onward are today's code. Inside the `not check_target_root` branch, after
   `parent_resolved` is computed, add a **parent probe**: if it's blocked, return
   `blocked_failure(lexical_path, hit)`. In the `operate_on_symlink_path` branch,
   `link_target` is already covered by step 6.

`blocked_failure`:

```python
def blocked_failure(display: Path, entry: BlockedEntry) -> Failure[Path]:
    return Failure(AgentError(
        ErrorCode.PERMISSION,
        f"Path '{display}' is in an always-blocked location ({entry.label}). The agent can "
        "never read or change anything there, by any path or link; do not retry.",
        source="path_security",
        context={"reason": BLOCKED_REASON, "blocked": entry.label},
    ))
```

`path_within_roots` is unchanged.

#### Files classes (modified; WP0.1)

Each class gains a keyword-only `blocked: BlockedSet | None = None`, stores
`self._blocked = blocked if blocked is not None else default_blocked_set()`, and passes
`blocked=self._blocked` to every `normalize_user_path` call.

| Class (file:line) | Change |
|---|---|
| `FilesPlugin.__init__` (`plugin.py:112`) | Takes `blocked`. Passes it to `FileChanges(..., blocked=)` and `FileFinder(..., blocked=)`. `read`/`info` (`:247`) pass it. |
| `FileChanges.__init__` (`changes.py:34`) | Takes `blocked`. Passes it to `FilePlanBuilder` and `FileOperationEngine`. `path()` (`:47`) and `item_path()` (`:163`) pass it. |
| `FilePlanBuilder.__init__` (`plan.py:70`) | Takes `blocked`. `_normalize_path` (`:157`), src (`:224`) and dest (`:250`) pass it. |
| `FileOperationEngine.__init__` (`operation_engine.py:50`) | Takes `blocked`. Re-validation (`:488`, `:513`) passes it. |
| `FileFinder.__init__` (`find.py:24`) | Takes `blocked`. Passes it to `FileScanner(..., blocked=)` and to the hit check (`:75`). |
| `FileScanner.__init__` (`scan.py:89`) | Takes `blocked`. See the walk changes below. |

`FileScanner` walk changes, so content in a blocked folder is never read:

- `_scan` (`scan.py:163`): skip a root for which `self._blocked.match(str(root))` hits.
- In the `dirs[:]` filter (`:170-178`), add `and self._blocked.match(os.path.join(current, d))
  is None`. The walk starts at resolved roots and never follows links, so `current` is
  canonical and no resolution is needed.
- Before `self._lstat(full)` (`:194`), skip the file if
  `self._blocked.match(full) is not None`. This covers file entries such as `~/.netrc` and
  `~/.git-credentials` when `include_hidden=True`.
- The symlink branch (`:199`) passes `blocked=self._blocked`.
- `_ordered_walk_targets` (`:353`): skip any priority dir the set blocks.

#### `agent_host/memory/sealed_file.py` (new; X-1)

```python
"""Owner-only, AES-256-GCM sealed JSON documents (D-09). Shared by adapters in different
sub-packages, so it lives beside memory/crypto.py. Never logs; returns typed problems."""

SealedProblem = Literal["unsafe_file", "too_large", "io_error", "decrypt_failed",
                        "not_json", "not_object"]


@dataclass(frozen=True)
class SealedLoad:
    state: StoreState                          # contracts.types.store_state
    document: Mapping[str, Any] | None = None  # set only when state == "ok"
    problem: SealedProblem | None = None       # set only when state == "damaged"


class SealedDocument:
    def __init__(self, path: Path, key: bytes, aad: bytes, max_bytes: int, *,
                 source: str = "sealed_file", description: str = "sealed settings file",
                 shared_roots: Sequence[Path] = (),
                 ) -> None: ...
    @property
    def path(self) -> Path: ...
    def load(self) -> SealedLoad: ...
    def save(self, document: Mapping[str, Any]) -> None: ...
```

Constructor:
- `CryptoBox(key)` raises `ValueError` unless the key is 32 bytes.
- `aad` must be non-empty `bytes`, else `ValueError`.
- `max_bytes` must be an `int` > 0, else `ValueError`.
- The parent directory is dedicated to this document's store and will be tightened to 0700.
  Never point `path` into a shared directory.

**WP0.2 adaptation for binding M7/M9:** `90-interfaces.md` §10 now defines dedicated
subfolders for every sealed store. Composition passes configured roots as `shared_roots`, so
the primitive can refuse P0-D4 shared parents (including both HOME and account-home spellings).
The existing shared-parent predicate and the existing `files/io.py` descriptor walk are
extracted into `memory/private_files.py`; files keeps its original public import. Both load
and save walk every parent with `O_NOFOLLOW` and operate relative to the final descriptor.
Only fixed macOS `/tmp`, `/var`, `/etc` aliases are normalized; user links are never followed.
Descriptor-close errors are contained by the same typed load/save boundary. Cleanup is
authorized only after the exclusive temporary-file open succeeds. A save failure after
replacement may leave a complete new document, so callers must not infer rollback from it.

`load()`:
1. `fd = os.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)`. `FileNotFoundError` →
   `SealedLoad("missing")`. Any other `OSError` → `damaged`, with `unsafe_file` when
   `errno == ELOOP` (a symlink) and `io_error` otherwise.
2. `fstat`. If it isn't a regular file, `st_uid != os.getuid()` or `st_mode & 0o077` →
   `damaged/unsafe_file`. If `st_size > max_bytes` → `damaged/too_large`.
3. Read `max_bytes + 1` bytes; more than `max_bytes` → `damaged/too_large`. An `OSError` while
   reading → `damaged/io_error`.
4. `CryptoBox.decrypt_text(data.decode("ascii"), aad)`. Any exception (`UnicodeDecodeError`,
   `ValueError`, `KeyError`, `binascii.Error`, `InvalidTag`) → `damaged/decrypt_failed`.
5. `json.loads`. An error → `damaged/not_json`. Not a `dict` → `damaged/not_object`.
6. `SealedLoad("ok", document=MappingProxyType(document))`.

`load()` never raises and never caches. Every call re-reads the file, as `allow_store` does
today, so a revocation or tamper made outside the process takes effect immediately.

`save(document)`. These are exactly today's `allow_store._save` steps:
1. `plain = json.dumps(dict(document), ensure_ascii=True, allow_nan=False)`.
2. `encrypted = box.encrypt_text(plain, aad).encode()`. If longer than `max_bytes`, fail.
3. Open the private directory:
   - `parent.mkdir(mode=0o700, parents=True, exist_ok=True)`;
   - `os.open(parent, O_RDONLY | O_DIRECTORY)`;
   - the uid must match;
   - `fchmod(0o700)` if the mode differs.
4. Write `.pending-<uuid4 hex>` with `O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW`, mode 0600,
   relative to the directory fd. Then `fchmod 0600`, write, flush, `fsync`.
5. `os.replace(tmp, path.name, src_dir_fd=d, dst_dir_fd=d)`, then `os.fsync(d)`.
6. Any exception → `AdapterError(f"Could not save the {description}", source=source,
   cause=exc)`. In `finally`, unlink the temp file if it still exists and close the directory.

Call `os.replace` and `os.fsync` through the `os` module, so `monkeypatch.setattr(os, "replace",
…)` keeps working (existing tests rely on it).

#### `adapters/tools/shell/allow_store.py` (modified; WP0.2, no behaviour change)

- Keep `_AAD`, `_VERSION`, `_STRIP`, `default_allow_store_path`, `_normalize`, the public API,
  `MAX_BYTES` and `_parse`.
- In `__init__`, replace the `CryptoBox` with:

  ```python
  self._doc = SealedDocument(path, key, _AAD, self.MAX_BYTES, source="shell_allow_store",
                             description="shell allow list")
  ```

  (`ValueError` for a bad key still comes from `CryptoBox`.) Keep `self._path = Path(path)` and
  `self._lock`.
- `_load()`:
  - `load = self._doc.load()`; `"missing"` → `{}` with no log;
  - `"damaged"` → WARNING `"Shell allow store %s is unreadable or was tampered with; treating
    it as empty (%s)"` with `(self._path, load.problem)`, then `{}`;
  - `"ok"` → `try: return self._parse(dict(load.document))`, and on `except Exception as exc`
    the same WARNING with `type(exc).__name__`, then `{}`.
- `_save(entries)` → `self._doc.save({"version": _VERSION, "commands": [*entries]})`.
- Delete `_read_file` and `_private_directory`. Nothing outside this file uses them (verified by
  grep).

#### `agent_host/memory/store.py` (modified; purpose keys)

```python
KeyPurpose = Literal["permissions", "rules", "folders", "receipts", "privacy", "owner-auth",
                     "shell-allow", "computer-checkpoint",
                     "notes-library"]  # P6 kept-notes database key (A-10; requested by P6)
_KEY_PURPOSES: Final[frozenset[str]] = frozenset(get_args(KeyPurpose))

    def purpose_key(self, purpose: KeyPurpose) -> bytes:
        """hmac-sha256(master, b"<purpose>-key:v1") (D-09). Never returns the master key."""
        if purpose not in _KEY_PURPOSES:
            raise ValueError(f"Unknown key purpose {purpose!r}")
        return hmac.new(self._master_key, f"{purpose}-key:v1".encode("ascii"),
                        hashlib.sha256).digest()

    def shell_allow_key(self) -> bytes:
        return self.purpose_key("shell-allow")          # byte-identical to today

    def computer_checkpoint_cipher(self) -> CryptoBox:
        return CryptoBox(self.purpose_key("computer-checkpoint"))  # byte-identical
```

Move `hashlib` and `hmac` to module-level imports. A purpose's spelling is part of its key:
never rename one. P4 decides when `rules` replaces `shell-allow` (00 §5).

#### `agent_host/memory/clock.py` (new; X-5)

```python
class SystemClock:
    def wall_ms(self) -> int:
        return time.time_ns() // 1_000_000

    def monotonic_ms(self) -> int:
        return time.monotonic_ns() // 1_000_000
```

#### `tests/support/clock.py` (new; test-only)

```python
class ManualClock:
    def __init__(self, *, wall_ms: int = 1_761_200_000_000, monotonic_ms: int = 0) -> None: ...
    def wall_ms(self) -> int: ...
    def monotonic_ms(self) -> int: ...
    def advance(self, ms: int) -> None: ...      # both clocks; ValueError if ms < 0
    def set_wall(self, wall_ms: int) -> None: ...  # wall only; may go backwards (NTP jump tests)
```

Create `tests/support/__init__.py` (empty) as well.

#### `agent_host/adapters/ipc/owner_auth_asserted.py` (new; X-4)

```python
class AssertedOwnerAuth:
    """D-01 phases 0-7: today's T0 trust, behind the port."""

    @property
    def mode(self) -> OwnerAuthMode:
        return "asserted"

    def verify(self, method: str, params: Mapping[str, object],
               claim: OwnerAuthClaim) -> OwnerAuthResult:
        return verify_asserted_claim(claim.asserted)
```

It imports only `agent_host.contracts.ports.owner_auth`, and it is in the `ipc` adapter
sub-package, so it has no cross-adapter imports.

#### `agent_host/ipc/server.py` (modified; P0-D10)

- `ClientConnection` gains `authenticated: bool = False`.
- In `_handle_client` (`:529-535`), construct it with `authenticated=not self._require_auth`.
- In `_process_client`, when `auth_complete` becomes true (`:614`), set
  `client.authenticated = True`.
- `broadcast` (`:853`) iterates `[c for c in self._clients.values() if c.authenticated]`.

`websocket_adapter.broadcast` delegates to it, so its behaviour follows.

**Feature flags (P0-D18, WP0.4).** `IPCServer.__init__` gains `self._extra_features: set[str] =
set()`, and:

```python
def advertise_feature(self, name: str) -> None:
    """Add a non-handler auth.hello feature flag. ``name`` matches ^[a-z_]+(\\.[a-z_]+)+$."""
```

`_auth_feature_list` (`:288-298`) returns base features ∪ registered handler names ∪
`_extra_features`, sorted. P0 calls `advertise_feature` nowhere. Every later phase that adds a
flag also appends it to `handle_version`'s list (`main.py:724-765`) in the same WP.

### 6.4 Composition

`agent_host/composition.py` gets three additions:

```python
def build_blocked_paths(config: Config) -> BlockedSet:
    """D-07 always-blocked set for this process (P0-D5); logs blocked roots (P0-D6)."""
    from agent_host.adapters.tools._path_security import (account_homes, build_blocked_set,
                                                          install_root)
    roots = list(dict.fromkeys(r.expanduser().resolve(strict=False) for r in config.allowed_roots))
    root = install_root()
    blocked = build_blocked_set(home=Path.home(), extra_homes=account_homes(),
                                memory_root=config.memory_root.expanduser(),
                                audit_log_path=config.audit_log_path.expanduser(),
                                allowed_roots=roots, install_root=root,
                                env_files=tuple(dict.fromkeys(
                                    (root / ".env", (Path.cwd() / ".env").resolve(strict=False)))))
    for root in roots:
        hit = blocked.match(str(root))
        if hit is not None:
            logger.error("Allowed root %s is inside an always-blocked location (%s); the files "
                         "tool refuses every path in it", root, hit.label)
    return blocked


def build_owner_auth_verifier() -> OwnerAuthVerifier:
    from agent_host.adapters.ipc.owner_auth_asserted import AssertedOwnerAuth
    return AssertedOwnerAuth()
```

- `_build_strict_tool_executor` gains `blocked: BlockedSet | None = None`. When it's `None`, it
  calls `build_blocked_paths(config)`. The FilesPlugin kwargs gain `"blocked": blocked`. The
  return shape `(executor, roots_list)` is unchanged, because three test files unpack it.
- Add `import logging` and `logger = logging.getLogger(__name__)`. Contracts types are imported
  under `TYPE_CHECKING`.

`agent_host/main.py`, about 6 lines in all, which keeps it under 1500:

| Where | Change |
|---|---|
| `:53` | `from agent_host.composition import _build_async_plugins, _build_strict_tool_executor, build_blocked_paths, build_owner_auth_verifier` |
| `run_server`, before `:316` | `blocked_paths = build_blocked_paths(config)` |
| `:317-323` | Add `blocked=blocked_paths,` to the `_build_strict_tool_executor` call. |
| `:618` | `normalize_path_fn=functools.partial(normalize_user_path, blocked=blocked_paths),` (and add `import functools` to the stdlib imports at `:11-20`). |
| After `:619` | `owner_auth=build_owner_auth_verifier(),` |
| `:1101` (CLI) | Add `"blocked": build_blocked_paths(config),` to the FilesPlugin kwargs. |

No new handler is registered. P0 doesn't wire `SystemClock` into `main.py`: there is no consumer
yet. The first consumer (P1 or P2) constructs it at composition.

### 6.5 Concurrency and failure modes

| Situation | Behaviour | Test |
|---|---|---|
| A symlink inside a root is swapped to point into `~/.ssh` between the check and the open (TOCTOU) | `read` opens with `open_regular` (no-follow walk of the checked path), which fails with `ELOOP`/`ENOTDIR`. `apply` re-validates every op at execution (`operation_engine.py:486`). | `test_always_blocked.py::test_symlink_swapped_after_check_is_not_followed` |
| A blocked path that doesn't exist | The blocked error, not "no such file" (P0-D1). | `::test_blocked_check_precedes_existence` |
| An allowed root inside a blocked location (for example `AI_AGENT_ALLOWED_ROOTS=~/Library/CloudStorage/Box`) | Startup continues, one ERROR log, every path refused. | `test_blocked_paths_composition.py::test_root_inside_blocked_logs_error_and_refuses` |
| `AI_AGENT_MEMORY_ROOT=~/mem` (parent is home) | Home is not blocked; `~/mem` and `~/shell`, `~/permissions.bin` and the other sealed names are blocked; WARNING. | `::test_memory_root_parent_shared_blocks_children_only` |
| Memory root given as `/var/folders/...` | Both `/var` and `/private/var` spellings are blocked. | `test_always_blocked.py::test_private_var_alias_for_memory_root` |
| A crash mid-save of a `SealedDocument` (between the temp write and `os.replace`) | The old file stays intact and loads `ok`. A `.pending-<hex>` file may remain; it's never read and is harmless. | `test_sealed_file.py::test_crash_before_replace_keeps_old_document` (subprocess, `os._exit` inside a patched `os.replace`) |
| `os.replace` fails | `AdapterError`, the old file is kept, the temp file is removed. | `test_shell_allow_store.py::test_write_failure_raises_adapter_error_and_keeps_old_file` (existing, unchanged) |
| A damaged sealed file (tampered, wrong AAD, symlink, mode 0644, oversize, not JSON) | `SealedLoad(state="damaged", problem=…)`; the allow store treats it as empty plus a WARNING (as today). | `test_sealed_file.py::*`, `test_shell_allow_store.py::*` (unchanged) |
| Two threads saving the same document | `SealedDocument` has no lock; each store holds its own (the allow store's `threading.Lock`). `O_EXCL` temp names never collide; the last `os.replace` wins atomically. | `test_sealed_file.py::test_concurrent_saves_leave_one_valid_document` |
| Two app windows | Broadcast `seq` is one global counter, so each window applies events in order. A `tool.confirm` from the wrong window is refused as today (`infrastructure.py:709-717`). | `test_ipc_bridge_events.py::test_broadcast_seq_shared_with_notes_events`; `test_permission_grants.py` (existing) |
| A client that never sent `auth.hello` | Receives no broadcast (P0-D10). | `test_ipc_broadcast_auth.py::test_broadcast_skips_unauthenticated_client` |
| Disconnect during `send_task_event` | `client_is_connected` is false → `False`, no number used. A transport error during the send → `False` with the number used (a gap). | `test_ipc_bridge_events.py::test_task_event_not_delivered_when_disconnected` |
| Concurrent task events in one request | The per-request lock means wire order equals `task_seq` order. | `::test_concurrent_task_events_arrive_in_seq_order` |
| A task never released (crash path) | Soft cap 512: counters of inactive requests are evicted; active ones never are. | `::test_task_counters_evicted_only_when_inactive` |
| The owner-auth verifier raises | The answer is treated as not authenticated (deny for a card that requires auth). | `test_tool_confirm_owner_auth_port.py::test_verifier_exception_denies` |
| Backend restart | The blocked set is rebuilt from config. The global `seq` restarts at 1; the app resets `lastLifecycleSeq` on disconnect (`AppState.swift:4294`). `task_seq` state is in memory and resets. | `test_ipc_bridge_events.py::test_new_bridge_starts_seq_at_one` |
| Old app + new backend | It sees the same messages. The `input_paths` blocked error adds `data` (ignored). Broadcasts now wait for `auth.hello`, which every app sends first. | `test_always_blocked.py::test_input_paths_blocked_error_text_and_reason` |
| New app + old backend | P0 changes nothing the app depends on. | none needed |
| Old backend reads `allow.bin` written by P0 code | Same AAD, key and JSON, so it reads normally. | `test_sealed_file.py::test_allow_store_file_format_unchanged` |

## 7. Wire contract

P0 adds **no method and no event**. It fixes these conventions, which every later phase uses, in
`docs/redesign-protocol.md`:

1. **Errors (D-24).**
   - The envelope is `{"jsonrpc":"2.0","id":<request id>,"type":"error","error":{"code":<int>,
     "message":<display text>,"data":{"reason":<reason>, …}}}`.
   - The code comes from `REASON_CODES`. Extra `data` fields per reason are listed in the doc;
     P0 defines them only for `blocked_path`: `blocked` (label string) and `index` (int, the
     `input_paths` position).
2. **Broadcast events (D-10).** `{"jsonrpc":"2.0","id":<uuid>,"type":"system","system":
   {"event":"lifecycle","domain":<BROADCAST_DOMAINS>,"action":<a-z_>,"payload":{…},"seq":<int>}}`.
   They go to authenticated clients only. `seq` is global and strictly increasing per backend
   process, shared with `session`, `notes` and `memory` events.
3. **Request-scoped events (D-10).** `{"jsonrpc":"2.0","id":<prompt request id>,"type":"system",
   "system":{"event":"lifecycle","domain":<REQUEST_DOMAINS>,"action":…,"payload":{…,
   "task_seq":<int ≥ 1>}}}`.
   - There is no `seq`.
   - When the outbox is on, the bridge adds `meta` (existing behaviour of
     `OutboundMessageQueue.prepare_payload`).
   - The app keeps the last `task_seq` per request id and drops anything ≤ it.
4. **Owner auth (D-01, asserted mode).** A request carries `"owner_authenticated": true`, the
   JSON literal. `"true"`, `1` or an object are invalid (→ `owner_auth_invalid`); missing or
   `false` is absent (→ `owner_auth_required`). A method that needs owner auth and receives an
   unverified claim returns that reason. For T0 `tool.confirm`, an unverified claim still just
   means "not authenticated", exactly as today. From P8 the same request may also carry the
   signed `owner_auth` envelope (`OwnerAuthClaim.envelope`); asserted mode ignores it.
5. **Mutating methods (convention for P1+).** Validate → audit (D-22; refuse with
   `store_unavailable` when the audit write fails) → commit → reply → `broadcast_lifecycle`.
   A-6: a **narrowing** (remove a folder, make one Read Only, tighten a level, remove a rule,
   shorten a rule's expiry) is applied in memory even when its audit or store write fails. The
   reply is then the normal result with `"audit": "store_unavailable"` added, and a failed store
   write leaves the store marked damaged so the next start fails closed. Loosening keeps the
   strict rule above.
6. **Doc example names (X-10).** A method row in §4 has `<method>.params` and `<method>.result`
   examples (`{}` when a method takes no params). An event row in §3 has `event.<domain>.<action>`
   (variants add a suffix: `event.approval.resolved.stop`). Errors are `error.<reason>[.<case>]`.
   Names match `[\w.]+` (no spaces). Every phase names its examples this way.

The P0 wire change is the `input_paths` error:

```json
{"jsonrpc": "2.0", "id": "req-1", "type": "error",
 "error": {"code": -32600,
           "message": "Invalid request: Invalid input_paths[0]: Path '/Users/me/.ssh/id_ed25519' is in an always-blocked location (~/.ssh). The agent can never read or change anything there, by any path or link; do not retry.",
           "data": {"reason": "blocked_path", "index": 0, "blocked": "~/.ssh"}}}
```

It is idempotent: the same prompt gives the same error, and no prompt starts. Compatibility:
the message keeps the old `"Invalid request: Invalid input_paths[i]: "` prefix and the code is
unchanged.

### `docs/redesign-protocol.md` skeleton (WP0.3 creates it; WP0.4 and WP0.5 add the marked parts)

~~~markdown
# Redesign wire protocol

The single contract for every redesign method, event, error reason and enum (D-23,
`docs/backend-plan/00-architecture.md`). JSON-RPC 2.0 over the authenticated local
WebSocket. Every `<!-- example: name -->` block below is checked by
`tests/unit/test_redesign_protocol_doc.py`; a PR that changes the wire updates this file and
its examples in the same commit.

## 0. Conventions

- Requests: `{"jsonrpc": "2.0", "id": <string>, "method": <string>, "params": {…}}`. Handlers
  ignore unknown params keys (the app adds `correlation_id`).
- Replies to a method: `{"type": "result", "result": {"content": <JSON-encoded string>}}`. The
  content is a JSON object encoded as a string (decoded in Swift with `decodeJSONPayload`).
- Times are unix epoch milliseconds, integers, named `*_ms`.
- Enum values are the Swift raw values from `contracts/models.md` (§4).
- Feature detection: the app enables a surface only when its method or event family is in the
  `auth.hello` `features` (§5). Nothing new is ever added to Swift's `requiredBackendFeatures`.
- Mutating methods: validate → audit (refused with `store_unavailable` if the audit write
  fails) → commit → reply → broadcast. Audit records hold ids, enums, counts, lengths and
  SHA-256 only — never typed, command, correction, edit or note text, or credentials (D-22).
  A narrowing is applied even when its audit or store write fails, and its result then carries
  `"audit": "store_unavailable"` (A-6).
- Example names: `<method>.params` / `<method>.result` per method, `event.<domain>.<action>` per
  event, `error.<reason>[.<case>]` per error example.

## 1. Owner authentication

<!-- WP0.5 fills this section: asserted mode (phases 0-7), the claim param, reasons. -->

## 2. Errors

`{"type": "error", "error": {"code": <int>, "message": <display text>, "data": {"reason": <reason>, …}}}`.
The app branches on `data.reason` only; `message` is display text.

| Reason | Code | Meaning |
|---|---|---|
| `invalid_params` | -32602 | A param is missing, of the wrong type, or out of range. |
| `not_found` | -32600 | The named item does not exist (any more). |
| `owner_auth_required` | -32600 | The method needs owner authentication and the request has none. |
| `owner_auth_invalid` | -32600 | The owner-authentication claim is malformed or did not verify. |
| `above_floor` | -32600 | The requested level is looser than the host floor allows. |
| `locked` | -32600 | The item is host-mandatory and cannot be changed. |
| `version_conflict` | -32600 | The store changed since the version the app sent. |
| `store_unavailable` | -32603 | The store is damaged or unwritable, or the audit write failed. |
| `not_owner` | -32600 | The request came from a connection that does not own the item. |
| `not_in_flight` | -32600 | The task or request is not running. |
| `busy` | -32600 | Another operation on the same item is in progress. |
| `expired` | -32600 | A time-limited token or window has passed. |
| `superseded` | -32600 | A newer item replaced the one named. |
| `capability_missing` | -32600 | The backend or the Mac lacks a needed capability. |
| `blocked_path` | -32600 | The path is in an always-blocked location (D-07). |
| `outside_ceiling` | -32600 | The path is outside `AI_AGENT_ALLOWED_ROOTS`. |
| `cap` | -32600 | A count or size cap was reached. |

Extra `data` fields by reason:

| Reason | Field | Type | Meaning |
|---|---|---|---|
| `blocked_path` | `blocked` | string | Label of the blocked location, e.g. `~/.ssh`. |
| `blocked_path` | `index` | int | Position in `input_paths` (prompt only). |

<!-- WP0.4 adds the error.blocked_path.input_paths example here. -->

## 3. Events

<!-- WP0.4 fills: broadcast vs request-scoped rules, the two envelope examples, and the
     event table below. -->

| Domain | Action | Scope | Phase | Payload |
|---|---|---|---|---|

## 4. Methods

Every method here is UI-only (§6). One row per method; each row has `<method>.params` and
`<method>.result` examples.

| Method | Phase | Owner auth | Errors |
|---|---|---|---|

## 5. Features

Names each phase adds to `auth.hello` `features`.

| Feature | Phase | Enables |
|---|---|---|

## 6. UI-only methods (D-21)

These are IPC handlers only: no schema in `schemas/`, no model function declaration, no
`system_prompt.py` mention, no device-proxy route. Guarded by
`tests/regression/test_ui_only_methods_unreachable.py` (`UI_ONLY_METHODS`); this list must equal
that constant.

- `permissions.*`
- `rules.*`
- `folders.*`
- `task.*`
- `files.undo`
- `files.plan_update`
- `plan.approve`
- `prompt.steer`
- `prompt.pause`
- `prompt.resume`
- `shell.rerun`
- `shell.history`
- `privacy.*`
- `history.*`
- `audit.status`
- `owner_auth.*`
- `tool.confirm`
- `shell.allow_list`
- `shell.allow_remove`

## 7. Enums

<!-- Each phase adds its enums here (levels, folder modes, expiry, tools, outcomes). -->

## 8. Change log

| Phase | WP | Change |
|---|---|---|
| P0 | WP0.3 | Created: conventions, errors, UI-only list. |
~~~

WP0.4 replaces §3's comment with the text and examples below, and adds the error example under
§2:

~~~markdown
- **Broadcast** (Settings-style state; domains `permissions`, `rules`, `folders`, `privacy`,
  `notes`, `owner_auth`): sent to every authenticated client with the global `seq` (strictly increasing per
  backend process, shared with `session`/`notes`/`memory` events). The app drops `seq` ≤ the last
  seen and resets on disconnect.
- **Request-scoped** (domains `task`, `step`, `plan`, `approval`, `doc`): envelope `id` = the
  prompt's request id, no `seq`, payload `task_seq` from 1, strictly increasing per request
  (gaps possible when a send failed). The app drops `task_seq` ≤ the last seen for that request.
- Old apps ignore unknown domains; new apps ignore unknown actions.

<!-- example: envelope.broadcast -->
```json
{"jsonrpc": "2.0", "id": "6f1c2b9e-0d4a-4a8e-9b51-3c2d7e8f9a10", "type": "system",
 "system": {"event": "lifecycle", "domain": "folders", "action": "changed",
            "payload": {"version": 4}, "seq": 12}}
```

<!-- example: envelope.request_scoped -->
```json
{"jsonrpc": "2.0", "id": "req-42", "type": "system",
 "system": {"event": "lifecycle", "domain": "task", "action": "started",
            "payload": {"task_seq": 1}}}
```
~~~

The error example (the JSON from §7 above) goes under §2 as `<!-- example:
error.blocked_path.input_paths -->`. Both envelope examples show the envelope's shape only. The
`folders.changed` and `task.started` payloads belong to P3 and P2, which replace these payloads
when they define them.

WP0.5 replaces §1's comment with:

~~~markdown
Phases 0-7 (asserted mode): a method that needs owner authentication carries
`"owner_authenticated": true` — the JSON literal. Missing or `false` → `owner_auth_required`;
any other value (`"true"`, `1`, an object) → `owner_auth_invalid`. The request must arrive on
the authenticated socket; an answer to a card must come from the connection that received the
card. The backend cannot verify biometrics in this mode; phase 8 replaces the claim with a
Secure Enclave signature behind the same `OwnerAuthVerifier` port. `tool.confirm` keeps its
T0 meaning: an unverified claim means "not authenticated", and a card that requires owner
auth is then denied.

<!-- example: tool.confirm.owner_authenticated -->
```json
{"request_id": "approval-2f0c8a4e-5b1d-4c7e-9a63-1e2d3c4b5a69", "approved": true,
 "decision": "once", "owner_authenticated": true}
```
~~~

## 8. Security analysis

| Threat | Mitigation | Test (file::name) |
|---|---|---|
| The model reads `~/.ssh/id_ed25519` under a home root | Lexical and resolved probes before the root check | `tests/regression/test_always_blocked.py::test_read_ssh_key_refused_under_home_root` |
| The model reaches a blocked file via a symlink inside a root (file link or folder link) | Resolved probe; P0-D3 | `::test_symlink_file_into_blocked_refused`, `::test_symlink_dir_into_blocked_refused` |
| `..` escape (`~/Documents/../.ssh/x`) | `normpath` lexical probe and resolved probe | `::test_dotdot_escape_refused` |
| Case or Unicode spelling (`~/LIBRARY/Keychains`, `~/.SSH`, NFD names) | `fold_path` casefold and NFC | `::test_uppercase_spelling_refused`, `tests/unit/test_blocked_set.py::test_fold_is_case_and_nfc_insensitive` |
| Firmlink spelling `/System/Volumes/Data/Users/…/.ssh` | Prefix stripped in `fold_path` | `::test_firmlink_spelling_refused` |
| `~/.ssh` is itself a symlink to another folder | The resolved spelling of the entry is in the set | `::test_blocked_entry_that_is_a_symlink_blocks_its_target` |
| `/var` vs `/private/var` for memory root or audit log | Both spellings stored | `::test_private_var_alias_for_memory_root`, `::test_private_var_alias_for_audit_log` |
| Existence probing in blocked folders | Blocked error before `resolve(strict=True)` | `::test_blocked_check_precedes_existence` |
| `find` with `include_hidden=true` lists or snippets secrets | Scanner prunes blocked dirs and files and never reads their heads; Spotlight hits re-checked | `::test_find_never_returns_or_reads_blocked`, `::test_scan_prunes_blocked_directories` |
| Writes into a blocked folder (`create_folder`, `rename`, `copy` to or from, `propose` move/copy/delete, `apply`) | Every write path calls `normalize_user_path` with the set; the engine re-validates | `::test_create_folder_in_blocked_refused`, `::test_rename_blocked_file_refused`, `::test_copy_from_blocked_refused`, `::test_copy_into_blocked_refused`, `::test_propose_with_blocked_src_or_dest_refused`, `::test_engine_refuses_forged_plan_with_blocked_path`, `::test_delete_of_link_pointing_into_blocked_refused` |
| `undo` restores into a blocked location | `reverse` normalises the original through the set | `::test_undo_into_blocked_refused` |
| Owner attaches a blocked file as `input_paths`, which prompts the model to read it | Prompt refused with `blocked_path` | `::test_input_paths_blocked_error_text_and_reason` |
| A call site forgets to pass the set | `blocked=None` → `default_blocked_set()` | `::test_default_set_applies_without_injection` |
| An app-data folder blocked too widely, or not at all, under custom env | P0-D4 rules | `tests/unit/test_blocked_paths_composition.py::test_memory_root_parent_dedicated_is_blocked_whole`, `::test_memory_root_parent_shared_blocks_children_only`, `::test_audit_parent_shared_blocks_log_and_rotations_only` |
| Blocked refusals trip the files circuit breaker (denial of service) | `ErrorCode.PERMISSION` is an owner-error type | `::test_blocked_refusal_does_not_trip_breaker` |
| The model reads the API key or edits the backend's code or `.env` (A-2) | Install root and `.env` files in the set (P0-D15) | `tests/regression/test_always_blocked.py::test_install_root_and_env_refused`, `tests/unit/test_blocked_paths_composition.py::test_install_root_is_blocked`, `::test_install_root_at_home_blocks_only_its_secrets` |
| A lifted (A-3) entry opens more than one cloud-drive folder | `lifted` keys must sit strictly inside a liftable entry; only `liftable` entries are skipped | `tests/unit/test_blocked_set.py::test_lifted_key_must_sit_inside_liftable_entry`, `::test_lift_skips_only_liftable_entries`, `::test_p0_never_lifts` |
| Tampered or moved sealed file (symlink, loose mode, other AAD, oversize) | `SealedDocument.load` fails closed with typed problems | `tests/unit/test_sealed_file.py::test_symlink_is_damaged`, `::test_loose_mode_is_damaged`, `::test_other_aad_is_damaged`, `::test_oversize_is_damaged`, `::test_tampered_byte_is_damaged` |
| Key reuse across stores | Purpose keys; spellings fixed | `tests/unit/test_purpose_keys.py::test_each_purpose_key_is_distinct_and_not_master`, `::test_existing_keys_are_byte_identical` |
| An unauthenticated local process receives Settings broadcasts | Broadcast to authenticated clients only | `tests/unit/test_ipc_broadcast_auth.py::test_broadcast_skips_unauthenticated_client` |
| A forged or loose owner-auth value (`"true"`, `1`) | Only the literal `true` verifies; the port is the only reader | `tests/unit/test_owner_auth_port.py::test_only_literal_true_verifies`, `tests/unit/test_tool_confirm_owner_auth_port.py::test_handler_uses_port_not_param` |
| A claim checked against the wrong connection (P8 nonces are per connection) | `OwnerAuthClaim.connection_id` is always the request's own `client.address` (A-12) | `tests/unit/test_tool_confirm_owner_auth_port.py::test_claim_carries_request_connection_id` |
| A future handler reads `owner_authenticated` directly | Static scan | `tests/unit/test_architecture_rules.py::TestOwnerAuthBoundary::test_no_direct_owner_authenticated_reads` |
| Composition forgets the verifier (P8 swap would be bypassed) | Static check of `main.py` | `::TestOwnerAuthBoundary::test_main_injects_owner_auth_verifier` |
| The model calls a UI-only method | Not a schema, tool name, CU action or prompt text; validator rejects it | `tests/regression/test_ui_only_methods_unreachable.py::*` |
| An error leaks content into `data` | `reason_error` requires JSON-only data; the doc forbids content | `tests/unit/test_ipc_errors.py::test_reason_error_rejects_reserved_and_non_json_extra` |

**Residual risks (stated, not fixed in P0)**
- **The shell can read blocked paths.** The chat shell's sandbox is `(allow default)` for reads
  (`SandboxProfile.swift:205`), and the computer-use `run_shell` uses the same `ShellSession` and
  profile (`ShellSession.swift:437`).
  - Writes to every top-level home dot entry, `~/.ssh`, `~/.config` and `~/Library` are already
    denied. That covers the default memory root, the sealed stores and
    `~/.local/share/ai-agent`.
  - Review C1 closes the uncarded-read gap in **WP0.1b**, alongside WP0.1. The classifier receives
    the same composed `BlockedSet` as files/input paths and checks arguments, directory changes,
    glob expansions and recursive entries. Sensitive reads require a fresh card; neither an
    existing Always entry nor a new Always answer can persist permission for them. A scan that
    cannot finish also cannot use Always. This is an approval boundary, not an OS read deny.
  - P4 WP4.3 replaces that composed set with P3's current snapshot.
- **Hard links.** A hard link to a blocked file created inside a root can't be recognised by
  path. The model can only create one through the shell (`ln`), and the shell classifier cards a
  command naming `.ssh`, `.aws` and the other sensitive names.
- **The backend's own `.env` and code.** Closed by A-2 (P0-D15): the install root and every
  `.env` beside the running backend are in the set, so the model can neither read the API key
  nor propose an edit that flips `AI_AGENT_OWNER_AUTH_MODE` or patches the verifier.

**What the UI must NOT do**
- Treat `PermissionStore.isBlocked` as enforcement (C10). It stays display-only.
- Branch on error `message` text. Branch on `data.reason` only.
- Send `owner_authenticated` as anything but the literal `true` after a real LocalAuthentication
  success.
- Assume broadcasts arrive before `auth.hello`.
- Treat a `task_seq` gap as an error.

**What the model can and cannot reach**
- The model can call `files` (schema-validated) and get a refusal naming the blocked label. It
  can't learn whether a file exists inside a blocked location.
- The model cannot call any P0 helper. `broadcast_lifecycle`, `send_task_event`, `reason_error`,
  the owner-auth port and `SealedDocument` are host-internal. None is a tool or schema, and X-9
  proves no UI-only method is either.

## 9. Work packages

### WP0.1 · Always-blocked hotfix (size M; depends on nothing; ship first, alone)

**Files**
- Create:
  - `agent_host/contracts/ports/roots.py` (§6.1);
  - `tests/regression/__init__.py` (empty);
  - `tests/regression/test_always_blocked.py`;
  - `tests/unit/test_blocked_set.py`;
  - `tests/unit/test_blocked_paths_composition.py`.
- Modify:
  - `agent_host/adapters/tools/_path_security.py`;
  - `files/plugin.py`, `files/changes.py`, `files/plan.py`, `files/operation_engine.py`,
    `files/find.py` and `files/scan.py` (the `blocked=` threading and scanner pruning, §6.3);
  - `agent_host/composition.py` (`build_blocked_paths` and the `_build_strict_tool_executor`
    kwarg);
  - `agent_host/main.py` (the import, `blocked_paths`, two kwargs, the `normalize_path_fn`
    partial and the CLI kwarg; no `owner_auth` line yet);
  - `CLAUDE.md` and `AGENTS.md`: add to **Security Invariants**, directly after the "Path
    sandboxing" bullet:

    > - Always-blocked paths (D-07, `_path_security.py` `BlockedSet`): `~/.ssh`, `~/.gnupg`,
    >   `~/.aws`, `~/.config`, `~/.kube`, `~/.docker`, `~/.netrc`, `~/.git-credentials`,
    >   `~/Library`, `~/.local/share/ai-agent`, the memory root, the audit-log folder, the
    >   backend's own install folder and its `.env` are refused for every files read/find/change
    >   and prompt `input_paths` — before the root check, in the lexical and the resolved
    >   spelling, case- and Unicode-insensitively. The only carve-out is an owner-added
    >   cloud-drive folder (A-3, P3); never add another, or a call that skips the set. The shell
    >   has its own sandbox (`SandboxProfile.swift`).

    In `AGENTS.md` (an older copy of the file), insert the same bullet at the same place.

**Steps**
1. Write `tests/regression/test_always_blocked.py` and `tests/unit/test_blocked_set.py` first.
   Run them: they must fail (the read succeeds today).
2. Add `contracts/ports/roots.py`.
3. Implement the builder, `default_blocked_set`, `blocked_failure` and the new
   `normalize_user_path` steps (§6.3).
4. Thread `blocked=` through the six files classes, and add the scanner pruning.
5. Add `build_blocked_paths` and wire `composition.py`, then `main.py`.
6. Add the CLAUDE.md and AGENTS.md lines.
7. Run the full suite. Every existing `tests/unit/test_files_*` must pass unchanged. If one
   fails, it means that test touched a blocked location under its home. Fix the test's fixture
   (inject its own `build_blocked_set(home=tmp_home)`), never the set.

**Tests**

Shared fixture for `test_always_blocked.py`:
- `home = tmp_path/"home"`, containing `home/.ssh/id_ed25519`, `home/.ssh/config`,
  `home/.gnupg/pubring.kbx`, `home/.aws/credentials`, `home/.config/gh/hosts.yml`,
  `home/.kube/config`, `home/.docker/config.json`, `home/.netrc`, `home/.git-credentials`,
  `home/Library/Keychains/login.keychain-db`, `home/.local/share/ai-agent/audit.log` and
  `home/Documents/ok.txt`;
- `blocked = build_blocked_set(home=home, memory_root=tmp_path/"state"/"memory",
  audit_log_path=tmp_path/"audit"/"audit.log", allowed_roots=[home])`;
- `plugin = FilesPlugin(allowed_roots=[home], plan_store=InMemoryPlanStore(),
  spotlight=FakeSpotlight([...]), blocked=blocked)`.

Read and spelling tests:
- `test_read_ssh_key_refused_under_home_root`: Given the home root, when `read`
  `home/.ssh/id_ed25519`, then `Failure` with `ErrorCode.PERMISSION`,
  `context["reason"] == "blocked_path"`, `context["blocked"] == "~/.ssh"`, and no file content
  in the result.
- `test_every_blocked_home_entry_refused[entry]` (parametrised over
  `ALWAYS_BLOCKED_HOME_ENTRIES`): given a file under each entry, when `read` and when `info`,
  then both are refused with that entry's label.
- `test_documents_still_readable`: given `home/Documents/ok.txt`, when `read`, then `Success`.
  The set must not over-block.
- `test_sibling_names_not_blocked`: given `home/.sshx/a`, `home/Library2/a`, `home/.configs/a`
  and `home/.local/share/ai-agent-notes/a`, when `read`, then every one succeeds.
- `test_uppercase_spelling_refused`: when reading `home/LIBRARY/Keychains/login.keychain-db` and
  `home/.SSH/id_ed25519`, then both are refused. This holds on case-sensitive volumes too,
  because the lexical probe runs first.
- `test_nfd_spelling_refused`: given home = `tmp/"Müller"` (NFD), when reading via the NFC
  spelling `.../Müller/.ssh/id_ed25519`, then it's refused.
- `test_dotdot_escape_refused`: when reading `home/Documents/../.ssh/id_ed25519`, then it's
  refused.

Symlink tests:
- `test_symlink_file_into_blocked_refused`: given
  `home/Documents/key -> home/.ssh/id_ed25519`, when `read` `home/Documents/key`, then it's
  refused.
- `test_symlink_dir_into_blocked_refused`: given `home/Documents/s -> home/.ssh`, when `read`
  `home/Documents/s/id_ed25519`, then it's refused.
- `test_blocked_entry_that_is_a_symlink_blocks_its_target`: given `home/.ssh -> tmp/keys` (made
  before the set is built), with roots `[home, tmp/keys]`, when reading `tmp/keys/id_ed25519`,
  then it's refused.
- `test_symlink_swapped_after_check_is_not_followed`: given `home/Documents/a.txt` checked by
  `normalize_user_path`, when `a.txt` is replaced by a link to `home/.ssh/id_ed25519` and
  `read_file` is called with the checked path, then an `OSError` or `ValueError` is raised and no
  key bytes are returned.

Other spelling and alias tests:
- `test_firmlink_spelling_refused`: when reading
  `"/System/Volumes/Data" + str(home/".ssh"/"id_ed25519")`, then it's refused with the blocked
  message, not the outside-roots message.
- `test_blocked_check_precedes_existence`: when reading `home/.ssh/nope` and
  `home/.ssh/id_ed25519`, then both messages are identical apart from the path, and neither says
  "No such file".
- `test_private_var_alias_for_memory_root` (skip unless `str(tmp_path).startswith("/private/var/")`):
  given `memory_root` spelled `/var/...` and a file in it, with the root at the memory root's
  parent's parent, when reading via `/var/...` and via `/private/var/...`, then both are refused.
- `test_private_var_alias_for_audit_log`: the same, for the audit folder.

Find tests:
- `test_find_never_returns_or_reads_blocked`: given `include_hidden=True`, a
  `FileScanner([home], blocked=blocked, read_head=spy)` passed to `FilesPlugin` as `scanner=`,
  and Spotlight returning `home/.ssh/config` and `home/Library/Keychains/x`, when
  `find "config"`, then no result is under a blocked entry, and the spy was never called with a
  blocked path.
- `test_scan_prunes_blocked_directories`: given a spy `lstat`, when the scanner runs with
  `include_hidden=True`, then `lstat` is never called on a path under `home/.ssh`, `home/.aws`,
  `home/.config` or `home/Library`, and is never called on `home/.netrc`.

Write tests:
- `test_create_folder_in_blocked_refused`: when `create_folder` `home/.config/new`, then it's
  refused and the folder doesn't exist.
- `test_rename_blocked_file_refused`: when `rename` `home/.netrc` to `netrc.txt`, then it's
  refused and the file is unchanged.
- `test_copy_from_blocked_refused`: when `copy` from `home/.aws/credentials` to
  `home/Documents/c`, then it's refused and no copy exists.
- `test_copy_into_blocked_refused`: when `copy` from `home/Documents/ok.txt` to
  `home/.ssh/ok.txt`, then it's refused.
- `test_propose_with_blocked_src_or_dest_refused[op]` (move, copy, delete): when `propose`
  touches a blocked path, then `ValueError` naming always-blocked, and no plan is stored.
- `test_delete_of_link_pointing_into_blocked_refused`: given
  `home/Documents/l -> home/.ssh/id_ed25519`, when `propose` delete `home/Documents/l`, then
  it's refused (P0-D3).
- `test_engine_refuses_forged_plan_with_blocked_path`: given a plan put straight into the store
  with `src=home/.ssh/id_ed25519` (move), when `FileOperationEngine.execute`, then the op result
  has `ok: False` with the blocked message, and the key file is unmoved.
- `test_undo_into_blocked_refused`: given an `UndoStore` record for a rename whose `original` is
  `home/.ssh/x`, when `files undo`, then it's refused and nothing moves.

Composition and breaker tests:
- `test_input_paths_blocked_error_text_and_reason`. Use the end-to-end harness from
  `tests/unit/test_memory_session_history_rpc_regression.py:1590-1641`, with
  `monkeypatch.setenv("HOME", home)` and `AI_AGENT_ALLOWED_ROOTS=home`. Given a prompt with
  `input_paths=[home/.ssh/id_ed25519]`, then the first message is `type == "error"`, the
  message starts with `"Invalid request: Invalid input_paths[0]: "` and contains
  `"always-blocked location (~/.ssh)"`, and no `thinking` status is sent. In WP0.1, assert that
  `data` is absent. WP0.4 changes this assertion.
- `test_default_set_applies_without_injection`: given `HOME=home` and a `FilesPlugin` built
  without `blocked`, when reading `home/.ssh/id_ed25519`, then it's refused.
- `test_blocked_refusal_does_not_trip_breaker`: given `_build_strict_tool_executor` and HOME
  pointing at the fake home, when `files read` of a blocked path is run 20 times, then each call
  raises `ToolExecutionError(error_type="permission")` and the next `read` of
  `Documents/ok.txt` succeeds.
- `test_install_root_and_env_refused` (A-2): given `install_root = tmp/"checkout"` with
  `.env`, `agent_host/x.py` and `.ai-agent-security/k`, and the home root, when reading each, and
  when `propose` moves `.env`, then every call is refused with label `"the agent's install
  folder"` (or `"the agent's .env"` for an `env_files` entry outside the install root).

`tests/unit/test_blocked_set.py`:
- `test_fold_is_case_and_nfc_insensitive`;
- `test_fold_strips_data_volume_prefix_only_at_start`;
- `test_entry_rejects_root_and_unfolded_keys`;
- `test_name_prefix_entry_covers_rotations_not_siblings` (`audit.log` and `audit.20261023.jsonl`
  are covered; `auditor.txt` is not);
- `test_match_requires_absolute_path`;
- `test_empty_set_rejected`;
- `test_first_matching_entry_label_wins` (the home entry before memory-root entries).
- `test_lifted_key_must_sit_inside_liftable_entry`: `with_lifted(["~/Library"])`,
  `with_lifted(["~/.ssh/x"])` and `with_lifted(["/tmp/x"])` raise `ValueError`;
  `with_lifted(["~/Library/CloudStorage/Dropbox"])` is accepted.
- `test_lift_skips_only_liftable_entries`: with that key lifted, `…/Dropbox/a.txt` matches
  nothing, `~/Library/Keychains/x` still matches `~/Library`, and a memory root placed inside
  `…/Dropbox` still matches its own (non-liftable) entry.
- `test_p0_never_lifts`: `build_blocked_set(...)` and `default_blocked_set()` have `lifted == ()`,
  and only the `~/Library` entries are `liftable`.

`tests/unit/test_blocked_paths_composition.py`:
- `test_memory_root_parent_dedicated_is_blocked_whole`: given memory root
  `tmp/AppSupport/AIAgent/memory`, then `tmp/AppSupport/AIAgent/x` is blocked.
- `test_memory_root_parent_shared_blocks_children_only`: given memory root `home/mem`, then
  `home/mem/x`, `home/shell/allow.bin` and `home/folders.bin` are blocked, `home/Documents/ok.txt`
  is not, and one WARNING is logged.
- `test_audit_parent_shared_blocks_log_and_rotations_only`: given audit `home/audit.log`, then
  `home/audit.log` and `home/audit.1761.jsonl` are blocked and `home/auditor.txt` is not.
- `test_root_inside_blocked_logs_error_and_refuses`: given `allowed_roots=[home/Library/X]`, then
  `build_blocked_paths` logs ERROR once and every read under it is refused.
- `test_temp_dir_parent_is_shared`: given memory root `tempfile.gettempdir()/mem`, then the temp
  dir itself is not blocked.
- `test_install_root_is_blocked`: `build_blocked_paths(config)` blocks `install_root()` and
  `install_root()/.env`.
- `test_install_root_at_home_blocks_only_its_secrets`: given `install_root=home`, then home is
  not blocked, and `home/.env`, `home/agent_host/x` and `home/.ai-agent-security/x` are.
- `test_quarantined_store_copies_blocked_when_parent_shared`: given memory root `home/mem`,
  then `home/rules.bin.damaged-1761` is blocked and `home/rules.binder` is not.

**Acceptance**
- `poetry run pytest tests/regression/test_always_blocked.py tests/unit/test_blocked_set.py
  tests/unit/test_blocked_paths_composition.py` passes. The same tests fail on `redesign/main`
  without the source changes.
- `poetry run pytest` is green with no new skips. Report counts against the baseline.
- `poetry run ruff check .` and `poetry run mypy agent_host` are clean. `main.py` is under 1500
  lines.
- Manual check: `poetry run python -m agent_host.main` in CLI mode is optional. No live app run
  is needed.

### WP0.2 · `SealedDocument` and purpose keys (size M; depends on nothing; independent of WP0.1)

**Files**
- Create:
  - `agent_host/contracts/types/store_state.py`;
  - `agent_host/memory/sealed_file.py`;
  - `tests/unit/test_sealed_file.py`;
  - `tests/unit/test_purpose_keys.py`.
- Modify:
  - `agent_host/adapters/tools/shell/allow_store.py` (§6.3);
  - `agent_host/memory/store.py` (`purpose_key`, and the two existing key methods delegate).

**Steps**
1. Write `test_sealed_file.py` and `test_purpose_keys.py`. They fail at import.
2. Implement `store_state.py` and `sealed_file.py`.
3. Migrate `allow_store.py`.
4. Run `tests/unit/test_shell_allow_store.py`, `tests/unit/test_shell_ipc_handlers.py` and
   `tests/unit/test_shell_tool.py`. They must pass **without any edit**.
5. Add `purpose_key` and run the full suite.

**Tests** (`test_sealed_file.py`, key `bytes(range(32))`, AAD `b"test-doc:v1"`)

Load states:
- `test_missing_file_is_missing`: given no file, when `load`, then `state == "missing"` and no
  log records.
- `test_round_trip`: given `save({"schema_version": 1, "x": [1]})`, when `load`, then `ok` with
  an equal document. The file mode is 0600 and the directory mode is 0700.
- `test_document_is_read_only`: when assigning into `load().document`, then `TypeError`.

Damaged files:
- `test_symlink_is_damaged`: given the path is a symlink to a valid sealed file, then
  `damaged/unsafe_file`.
- `test_loose_mode_is_damaged`: given chmod 0644, then `damaged/unsafe_file`.
- `test_directory_at_path_is_damaged`: given a directory at the path, then
  `damaged/unsafe_file`.
- `test_oversize_is_damaged`: given `max_bytes + 1` bytes, then `damaged/too_large`.
- `test_tampered_byte_is_damaged`: given one flipped ciphertext byte, then
  `damaged/decrypt_failed`.
- `test_other_aad_is_damaged`: given the same key and AAD `b"other:v1"`, then
  `damaged/decrypt_failed`.
- `test_other_key_is_damaged`: given another key, then `damaged/decrypt_failed`.
- `test_non_json_plaintext_is_damaged`: then `damaged/not_json`.
- `test_json_array_is_damaged`: then `damaged/not_object`.

Saving:
- `test_save_refuses_nan_and_non_json`: when `save({"x": float("nan")})`, then `AdapterError` and
  the file is unchanged.
- `test_save_over_cap_raises`: given `max_bytes=64`, then `AdapterError` and no temp file is
  left.
- `test_replace_failure_keeps_old_document`: given a monkeypatched `os.replace` that raises, then
  `AdapterError`, the old document loads, and the directory lists only the document file.
- `test_crash_before_replace_keeps_old_document`: given a subprocess (`sys.executable -I -c …`)
  that saves version 1, then patches `os.replace` to `os._exit(1)` and saves version 2, then the
  parent's `load()` is `ok` with version 1. A `.pending-*` file may exist, and the next `save`
  succeeds.
- `test_loose_parent_directory_is_tightened`: given the parent at 0755, after `save` it is 0700.
- `test_concurrent_saves_leave_one_valid_document`: given 8 threads each saving 50 different
  documents, then the final `load` is `ok` and equals one of the saved documents, with no
  `.pending-*` left.
- `test_constructor_validates_key_aad_and_cap`: a short key, empty AAD or `max_bytes=0` each
  raise `ValueError`.

Format compatibility:
- `test_allow_store_file_format_unchanged`: given `ExactCommandAllowStore(path, K).add("ls")`,
  when the file is decrypted with `CryptoBox(K).decrypt_text(..., b"shell-allow:v1")`, then the
  plaintext is `{"version": 1, "commands": ["ls"]}`. A file sealed by a hand-written
  pre-migration routine (the old `_save` logic inlined in the test) is read by the new store.

`test_purpose_keys.py` (uses `MemoryStore(tmp, master_key=b"k" * 32)` under
`AI_AGENT_ENV=test`):
- `test_existing_keys_are_byte_identical`: `shell_allow_key()` equals
  `hmac(b"k" * 32, b"shell-allow-key:v1", sha256)`, and `computer_checkpoint_cipher()` decrypts a
  blob made with `hmac(..., b"computer-checkpoint-key:v1")`.
- `test_each_purpose_key_is_distinct_and_not_master`: all 9 keys (including P6's
  `notes-library`) are pairwise distinct and none equals the master.
- `test_unknown_purpose_rejected`: `purpose_key("shell")` raises `ValueError`.
- `test_purpose_key_is_deterministic`: two calls are equal; another master gives a different
  key.

**Acceptance**
- The existing `test_shell_allow_store.py`, `test_shell_ipc_handlers.py` and `test_shell_tool.py`
  pass with zero diffs.
- `git diff --stat tests/unit/test_shell_allow_store.py` is empty.
- The full suite, ruff, mypy and the architecture tests are green. `test_core_no_infrastructure_imports`
  still passes, because core never imports `memory.sealed_file`.

### WP0.3 · Protocol doc skeleton (X-10) and UI-only reachability guard (X-9) (size S; depends on nothing)

**Files**
- Create:
  - `docs/redesign-protocol.md` (the skeleton in §7, without the WP0.4 and WP0.5 parts);
  - `tests/unit/test_redesign_protocol_doc.py`;
  - `tests/regression/test_ui_only_methods_unreachable.py`;
  - `tests/regression/__init__.py`, if WP0.1 isn't merged yet.

**`tests/regression/test_ui_only_methods_unreachable.py`.** These parts are fixed. Later phases
extend `UI_ONLY_METHODS` only.

```python
"""D-21 / X-9: no UI-only IPC method is reachable by the model. Later phases add their
methods to UI_ONLY_METHODS (and to docs/redesign-protocol.md §6 in the same commit)."""

UI_ONLY_METHODS: tuple[str, ...] = (
    # D-21. A trailing ".*" names a whole method family.
    "permissions.*", "rules.*", "folders.*", "task.*", "files.undo", "files.plan_update",
    "plan.approve", "prompt.steer", "prompt.pause", "prompt.resume",  # A-8 adds pause/resume
    "shell.rerun", "shell.history", "privacy.*", "history.*", "audit.status", "owner_auth.*",
    # Existing app-only methods that must stay unreachable too.
    "tool.confirm", "shell.allow_list", "shell.allow_remove",
    # Later phases append here (P6: "notes.list_all", "notes.reorder").
)
_D21_REQUIRED = frozenset({
    "permissions.*", "rules.*", "folders.*", "task.*", "files.undo", "files.plan_update",
    "plan.approve", "prompt.steer", "prompt.pause", "prompt.resume", "shell.rerun",
    "shell.history", "privacy.*", "history.*", "audit.status", "owner_auth.*",
})
_FAMILY_SAMPLES = ("list", "get", "set", "add", "remove", "restore", "update", "reset",
                   "set_mode", "receipt", "delete_all", "challenge", "register")
_METHOD_RE = re.compile(r"^[a-z_]+(\.[a-z_]+|\.\*)$")


def is_ui_only(name: str) -> bool:
    for entry in UI_ONLY_METHODS:
        if entry.endswith(".*") and name.startswith(entry[:-1]):
            return True
        if name == entry:
            return True
    return False


def concrete_names() -> list[str]:
    out: list[str] = []
    for entry in UI_ONLY_METHODS:
        out += [entry[:-1] + s for s in _FAMILY_SAMPLES] if entry.endswith(".*") else [entry]
    return out
```

Tests, each one line:
- `test_constant_is_well_formed`: every entry matches `_METHOD_RE`; there are no duplicates; it
  ⊇ `_D21_REQUIRED`.
- `test_no_model_function_declaration_is_ui_only`: given
  `SchemaValidator(schemas_dir).get_all_tools_for_gemini()`, then no name `is_ui_only`, and no
  name contains `"."`.
- `test_no_schema_id_or_title_is_ui_only`: for every `schemas/*.json`, `$id` and `title` are not
  UI-only.
- `test_request_permission_tool_enum_names_model_tools_only`: the enum ⊆ the schema tool names,
  and none is UI-only.
- `test_validator_rejects_ui_only_names[name]` (parametrised over `concrete_names()`):
  `validate_tool_call(name, {})` raises `SchemaNotFoundError`.
- `test_system_prompt_never_names_a_ui_only_method`: given `build_system_prompt(tools)`, then no
  `(?<![\w.])<entry>(?![\w])` for concrete entries, and no
  `(?<![\w.])<family>\.[a-z_]+` for families.
- `test_no_plugin_name_is_ui_only`: the `_build_async_plugins()` keys and the
  `_build_strict_tool_executor(config)` plugin names are not UI-only (the config fixture is like
  `tests/unit/test_tool_catalog.py:22-27`).
- `test_computer_use_actions_are_not_ui_only`: no `agent_host.computer_use.actions.ACTION_NAMES`
  entry is UI-only or contains `"."`.
- `test_model_callable_names_never_collide_with_ipc_handlers`: the `register_handler("<name>"`
  literals in `main.py`, `composition.py` and `_auth_feature_list` base names ∩ (schema tool
  names ∪ `ACTION_NAMES`) = ∅.
- `test_schema_validation_precedes_device_proxy`: in `core/orchestrator.py` source, the first
  `self._validator.validate_tool_call(tool_call.name` occurs before the first
  `tool_call.name in _device_supported`.

**`tests/unit/test_redesign_protocol_doc.py`.** These parts are fixed. Later phases add tests.

```python
DOC = Path(__file__).resolve().parents[2] / "docs" / "redesign-protocol.md"
_EXAMPLE_RE = re.compile(r"<!-- example: ([\w.]+) -->\n```json\n(.*?)\n```", re.DOTALL)

def doc_text() -> str: ...
def doc_examples() -> dict[str, Any]: ...   # unique names, json.loads each
def section(title: str) -> str: ...        # text from "## <title>" to the next "\n## "
def table_rows(sec: str) -> list[list[str]]: ...  # cells of the rows after the "|---|" line
```

Tests:
- `test_examples_are_unique_and_valid_json`.
- `test_error_reason_table_matches_contract`. Reason/code pairs parsed from section "2. Errors"
  equal `REASON_CODES` exactly (WP0.3 hard-codes the 17 pairs from D-24 and P0-D8; WP0.4 swaps
  in the import).
- `test_ui_only_list_matches_regression_constant`. The bullets of section "6. UI-only methods
  (D-21)" equal `UI_ONLY_METHODS`, in order (imported from `tests.regression...`).
- `test_every_documented_method_is_ui_only_and_has_examples`. For each row of "4. Methods": it
  `is_ui_only`, and `<m>.params` and `<m>.result` examples exist. P0 has no rows.
- `test_every_documented_event_has_scope_domain_and_example`. For each row of "3. Events": the
  scope is `broadcast` or `request`, the domain is in the matching set, and the
  `event.<domain>.<action>` example exists. P0 has no rows.
- `test_doc_states_audit_content_rule`. The phrases `"never typed, command, correction, edit or
  note text"` and `"requiredBackendFeatures"` appear in section 0.

**Steps.** Write both test files, write the doc until they pass, then run the full suite.

**Acceptance.** Both new test files pass; the full suite, ruff and mypy are green.

### WP0.4 · Event helpers (X-2), error reasons (X-3), broadcast auth (size M; depends on WP0.3; uses WP0.1's `context.reason` if merged)

**Files**
- Create:
  - `agent_host/contracts/types/ipc_errors.py`;
  - `tests/unit/test_ipc_errors.py`;
  - `tests/unit/test_ipc_bridge_events.py`;
  - `tests/unit/test_ipc_broadcast_auth.py`.
- Modify:
  - `agent_host/contracts/types/ipc_messages.py` (domain sets, `validate_event_action`,
    `SystemMessage.task_event`);
  - `agent_host/core/services/ipc_bridge.py` (§6.2);
  - `agent_host/ipc/server.py` (P0-D10, and `advertise_feature` P0-D18);
  - `agent_host/core/handlers/infrastructure.py` (the `input_paths` blocked reason; only if
    WP0.1 is merged, otherwise this step moves to whichever of the two merges second);
  - `docs/redesign-protocol.md` (the §3 text and both envelope examples, and the
    `error.blocked_path.input_paths` example);
  - `tests/unit/test_redesign_protocol_doc.py` (the new tests below);
  - `tests/regression/test_always_blocked.py` (flip the `data` assertion).

**Steps**
1. Write the tests below.
2. Implement `ipc_errors.py`, then the `ipc_messages.py` additions, then the bridge methods,
   then the server auth flag.
3. Make the `input_paths` change.
4. Make the doc additions in the same commit.

**Tests**

`test_ipc_errors.py`:
- `test_reason_set_is_exactly_d24`: equals the 17 literals.
- `test_codes`: `invalid_params` is −32602, `store_unavailable` is −32603, the rest are −32600.
- `test_reason_error_envelope`: the `to_json` round-trip has `error.data.reason` and the extras.
- `test_reason_error_rejects_unknown_reason`.
- `test_reason_error_rejects_reserved_and_non_json_extra`: `extra={"reason": …}`, NaN and
  `object()` each raise `ValueError`.
- `test_request_refused_round_trip`: `refusal_error` equals `reason_error` with the same
  arguments.

`test_ipc_bridge_events.py` (fake server and fake clients as in existing bridge tests):

Broadcast:
- `test_broadcast_lifecycle_envelope`: `id` is a UUID, and `system` = event/domain/action/payload
  plus an int `seq`.
- `test_broadcast_seq_shared_with_notes_events`: when interleaved with `broadcast_notes_event`,
  `seq` is strictly increasing across both.
- `test_broadcast_rejects_request_domain_and_bad_action`: `task` and `Changed!` each raise
  `ValueError`, and nothing is sent.
- `test_broadcast_rejects_non_json_payload`.
- `test_new_bridge_starts_seq_at_one`.

Task events:
- `test_task_event_envelope_has_request_id_and_no_seq`.
- `test_task_seq_starts_at_one_per_request_and_is_independent`.
- `test_concurrent_task_events_arrive_in_seq_order`: 50 concurrent sends in one request, with a
  client whose `send` yields; the received `task_seq` list is `1…50`.
- `test_task_event_not_in_flight_uses_no_number`.
- `test_task_event_not_delivered_when_disconnected`.
- `test_task_event_transport_failure_leaves_gap`: the next delivered event has `task_seq`
  greater by 2.
- `test_task_event_rejects_reserved_task_seq_key_and_broadcast_domain`.
- `test_release_task_events_forgets_counter`.
- `test_is_request_cancelled_reads_the_shared_cancel_set` (requested by P1).
- `test_task_event_caller_seq_is_used_and_no_counter_kept` (P0-D17): `task_seq=7` is sent as 7,
  a following bridge-allocated event for another request starts at 1, and `task_seq=0`, `True`
  or `"7"` raise `ValueError` before anything is sent.
- `test_task_counters_evicted_only_when_inactive`: 600 inactive and 1 active request; after
  eviction the active counter survives.

`test_ipc_broadcast_auth.py` (real `IPCServer`, `require_auth=True`, two websocket test clients,
as in `tests/unit/test_ipc_auth_rotation.py`):
- `test_broadcast_skips_unauthenticated_client`: client A has sent `auth.hello` and client B is
  connected but hasn't; after `server.broadcast(b"x\n")`, only A receives it.
- `test_broadcast_reaches_all_when_auth_not_required`: with `require_auth=False`, every client
  receives it.

`tests/unit/test_redesign_features.py` (new; P1 and later phases extend it):
- `test_advertise_feature_adds_flag`: after `server.advertise_feature("system.x_events")`,
  `_auth_feature_list()` contains it once; an invalid name raises `ValueError`.
- `test_owner_auth_is_a_broadcast_domain`: `broadcast_lifecycle("owner_auth", "changed", {})`
  is accepted.

`test_redesign_protocol_doc.py` additions:
- `test_error_reason_table_matches_contract` now imports `REASON_CODES`.
- `test_blocked_path_error_example_matches_builder`: the doc example equals
  `json.loads(reason_error("req-1", "blocked_path", <message>, extra={"index": 0,
  "blocked": "~/.ssh"}).to_json())`.
- `test_envelope_examples_match_helpers`:
  - `SystemMessage.lifecycle_event` with the example's id plus `seq` equals the broadcast
    example;
  - `SystemMessage.task_event("req-42", domain="task", action="started", task_seq=1)` equals
    the request-scoped example.

`test_always_blocked.py::test_input_paths_blocked_error_text_and_reason` asserts
`data == {"reason": "blocked_path", "index": 0, "blocked": "~/.ssh"}`, with code −32600 and the
message unchanged.

**Acceptance**
- The new tests pass.
- `tests/unit/test_ipc_auth_rotation.py`, `test_ipc_runtime.py` and
  `test_ipc_framing_hardening.py` pass. If any of them expected a broadcast before `auth.hello`,
  that is the leak being fixed: update the test to authenticate first and note it in the PR.
- The full suite, ruff and mypy are green.

### WP0.5 · Owner-auth port (X-4) and Clock (X-5) (size S; depends on WP0.3, and on WP0.4 for `ErrorReason`)

**Files**
- Create:
  - `agent_host/contracts/ports/owner_auth.py`;
  - `agent_host/adapters/ipc/owner_auth_asserted.py`;
  - `agent_host/contracts/ports/clock.py`;
  - `agent_host/memory/clock.py`;
  - `tests/support/__init__.py` and `tests/support/clock.py`;
  - `tests/unit/test_owner_auth_port.py`;
  - `tests/unit/test_tool_confirm_owner_auth_port.py`;
  - `tests/unit/test_clock.py`.
- Modify:
  - `agent_host/core/handlers/infrastructure.py` (the constructor kwarg, `_verify_owner_auth`,
    and line 738);
  - `agent_host/composition.py` (`build_owner_auth_verifier`);
  - `agent_host/main.py` (the import and `owner_auth=`);
  - `tests/unit/test_architecture_rules.py` (add `TestOwnerAuthBoundary`);
  - `docs/redesign-protocol.md` (§1 and its example);
  - `tests/unit/test_redesign_protocol_doc.py`.

**Steps**
1. Write the tests below. `test_permission_grants.py`, `test_approval_contract.py` and
   `test_cu_live_ipc.py` are the existing behaviour proof and stay untouched.
2. Implement the contracts, the adapter, the handler change and the composition.
3. Write the doc section.

**Tests**

`test_owner_auth_port.py`:
- `test_only_literal_true_verifies`: the claim `True` gives verified.
- Absent: `None` and `False` give absent.
- Invalid: `"true"`, `1`, `1.0`, `{}` and `[True]` give invalid.
- `test_asserted_adapter_mode_and_delegation`: `AssertedOwnerAuth().mode == "asserted"`, and
  `verify` equals `verify_asserted_claim` for all of the above.
- `test_error_reason_mapping`: verified → `None`, absent → `owner_auth_required`, invalid →
  `owner_auth_invalid`.
- `test_claim_from_params` (A-12): `OwnerAuthClaim.from_params("c1", {"owner_authenticated":
  "true", "owner_auth": {"v": 1}})` has `connection_id == "c1"`, `asserted == "true"` (raw,
  so it verifies as invalid) and the envelope; a non-object `owner_auth` gives `envelope None`.
- `test_error_reason_prefers_result_reason`: a non-verified result with `reason="expired"`
  maps to `expired`; without it, to the state's reason.
- `test_audit_fields_have_no_claim_content`.

`test_tool_confirm_owner_auth_port.py` (handlers built like `test_permission_grants.py:109-115`,
plus `_owner_auth`):
- `test_handler_uses_port_not_param`:
  - given a stub verifier that returns absent for any claim and a `tool.confirm` with
    `owner_authenticated: true`, then `approval_responses` holds `("once", False)` and the stub
    was called once with `("tool.confirm", params, OwnerAuthClaim(<address>, True, None))`;
  - given a stub that returns verified, with the claim absent, then `("once", True)`.
- `test_claim_carries_request_connection_id`: the stub receives an `OwnerAuthClaim` whose
  `connection_id` is the confirming client's `str(address)`.
- `test_verifier_exception_denies`: given a stub that raises, then `("once", False)`, the future
  is resolved `True` (the yes/no is unchanged), and `_decide` then denies a card with
  `requires_owner_auth`.
- `test_uninitialised_handler_keeps_t0_semantics`: built via `__new__` with no `_owner_auth`,
  `owner_authenticated: true` gives `True`, and `"true"` gives `False`.
- `test_wrong_client_still_refused_before_auth_is_read`: with a stub verifier as a spy, a
  `tool.confirm` from another address gets today's error and the verifier is never called.

`test_architecture_rules.py::TestOwnerAuthBoundary`:
- `test_no_direct_owner_authenticated_reads`. Scan every `agent_host/**/*.py` except
  `contracts/ports/owner_auth.py` for the regexes `\.get\(\s*["']owner_authenticated["']` and
  `\[\s*["']owner_authenticated["']\s*\]`. Expect no matches.
- `test_main_injects_owner_auth_verifier`. Parse `main.py` with `ast`; the
  `InfrastructureHandlers(...)` call has an `owner_auth` keyword.
- `test_asserted_adapter_imports_only_contracts`.

`test_clock.py`:
- `test_system_clock_wall_close_to_time_ns`;
- `test_system_clock_monotonic_never_decreases` (1000 reads);
- `test_manual_clock_advance_and_backwards_wall_jump` (`set_wall` lower, while monotonic is
  unchanged);
- `test_clock_port_is_runtime_checkable_shape` (`SystemClock` and `ManualClock` both have
  `wall_ms` and `monotonic_ms` returning `int`).

`test_redesign_protocol_doc.py` addition:
- `test_owner_auth_example_verifies_under_asserted_mode`: the doc example's claim verifies, and
  the same example with `"owner_authenticated": "true"` is invalid.

**Acceptance**
- `test_permission_grants.py`, `test_approval_contract.py`, `test_cu_live_ipc.py` and
  `tests/integration/shell_workload/*` pass unmodified.
- The full suite, ruff and mypy are green. `main.py` is under 1500 lines.

### WP0.6 · Swift feature set and reason-carrying errors (size S; depends on nothing)

The app half of D-11 and D-24 that every later phase gates on (P0-D19). No surface changes and no
`STUB(Txx)` is removed.

**Files**
- Modify `ui/AIAgentUI/IPC/IPCClient.swift`:
  - `@Published private(set) var backendFeatures: Set<String> = []`, set to `Set(auth.features)`
    right after `isAuthenticatedTransport = true` (`:1102`) and cleared to `[]` everywhere
    `isAuthenticatedTransport = false` is set (`:539`, `:1127`, `:1144`);
  - `func supports(_ feature: String) -> Bool { backendFeatures.contains(feature) }`;
  - `IPCRequestError` gains `case refused(reason: String, message: String, data: [String:
    AnyCodable] = [:])`, a computed `var reason: String?` (non-nil only for `.refused`) and
    `var refusalData: [String: AnyCodable]` (`[:]` otherwise); `errorDescription` returns
    `message` for it;
  - the RPC error path (`sendRPC` / `pendingRPCContinuations`) throws `.refused` when the error's
    `data["reason"]` (`ErrorData.data`, `MessageProtocol.swift:301-305`) is a string, and
    `.backend(message:code:)` exactly as today otherwise (old backends, transport errors).
- Modify `ui/AIAgentUI/State/AppState.swift`: `var backendFeatures: Set<String> {
  ipcClient.backendFeatures }` and `func supportsBackendFeature(_ name: String) -> Bool`, beside
  `shellAllowListService` (`:2708`); false while disconnected.
- Create `ui/Tests/AIAgentUITests/IPCTests/BackendFeatureSetTests.swift`.

**Tests**
- `featuresStoredAfterHelloAndClearedOnDisconnect`.
- `supportsIsFalseBeforeHello`.
- `requiredBackendFeaturesUnchanged` (source scan: the set at `IPCClient.swift:350` is
  byte-identical).
- `errorWithStringReasonThrowsRefused` (reason, message and the other `data` keys kept).
- `errorWithoutReasonStaysBackend` (old backends: `.backend(message:code:)` as today).

**Acceptance.** `swift build --package-path ui`, `swift test --package-path ui` (only the 8 known
`AXElementMapTests` may fail, display asleep) and `swift build -c release --package-path ui`.

**WP dependency graph**

```text
WP0.1 (hotfix, alone, first) ──┐
WP0.2 (sealed file) ───────────┤  independent
WP0.6 (Swift features/errors) ─┘
WP0.3 (doc + X-9) ──► WP0.4 (events, errors, broadcast auth, advertise_feature) ──► WP0.5 (owner auth, clock)
```

## 10. App integration (Swift)

- **No `STUB(Txx)` marker is removed in P0.** All 62 in `handoff/status/STUBS.md` remain, and
  `everyRemainingStubIsBackendBlocked` is unaffected.
- **WP0.6 adds the shared Swift foundations** every later phase uses by these exact names
  (P0-D19, A-13): `IPCClient.backendFeatures`, `IPCClient.supports(_:)`,
  `AppState.backendFeatures`, `AppState.supportsBackendFeature(_:)` and
  `IPCRequestError.refused(reason:message:data:)` with `IPCRequestError.reason`. No other spelling
  (`negotiatedFeatures`, `backendReason`, `refuse`) exists.
- **Feature gating:** none. P0 advertises no feature and adds nothing to
  `requiredBackendFeatures`.
- **Swift tests:** only WP0.6's `BackendFeatureSetTests.swift`. WP0.1–WP0.5 touch no Swift, so
  the Swift build and test steps of 00 §8.5 apply to WP0.6 only.
- **The app needs no change for WP0.1–WP0.5.** These visible differences need no code:
  1. **Error text the app shows.**
     - A composer attachment (`input_paths`) inside a blocked location now fails with
       `"Invalid request: Invalid input_paths[i]: Path '…' is in an always-blocked location
       (~/.ssh). …"`.
     - Before, it was `"… is outside allowed roots: …"`, or the prompt was accepted for
       `~/Library`, `~/.config` and the rest under the default home root.
     - It's displayed through `RunEventStream.swift:59-60` (`error.message`). No Swift code
       matches this text (verified by grep for "outside allowed roots" and "input_paths").
     - The model also sees the new text in `files` tool errors and may repeat it in chat.
  2. **`data.reason` on that error.** `ErrorData.data` (`MessageProtocol.swift:301-305`)
     already decodes it as `[String: AnyCodable]?`. Before WP0.6 the app ignores it; after, it
     surfaces as `IPCRequestError.reason` (no view branches on it in P0).
  3. **Broadcasts wait for `auth.hello`.** The app always authenticates first
     (`IPCClient.swift:1096-1108`), so nothing changes for it.
- **For later phases.**
  - `PermissionModels.swift:77`'s `alwaysBlocked = ["~/Library", "~/.ssh", "Keychains"]` and
    `PermissionStore.isBlocked` are narrower than the backend set. They stay display-only (C10)
    until P3 sends `blocked` labels in `folders.list`.
  - `IPCClient.handleSystemMessage` discards the request id (`IPCClient.swift:1398`). The first
    phase that consumes request-scoped events (P1 `approval.resolved` or P2 `task.*`) must
    thread it through and keep a per-request `task_seq` high-water mark.
- Every C1–C33 ruling is kept, and no Swift security test changes.

## 11. Rollout and compatibility

- **Merge order:**
  1. WP0.1 alone first. The owner can merge it immediately; it has no dependency.
  2. WP0.2, WP0.3 and WP0.6 in any order.
  3. WP0.4, then WP0.5.
- **New app + old backend:** the same as today. P0 adds nothing the app requires.
- **Old app + new backend:** works. The only visible change is the blocked-path error text, and
  only for paths that should never have been reachable. Unknown `data` is ignored.
- **Downgrade:**
  - P0 writes no new sealed file. `shell/allow.bin` keeps its AAD, key and JSON shape, so an
    older backend reads it normally.
  - Going back to a pre-P0 backend removes the always-blocked enforcement. That is the hotfix
    being reverted; don't downgrade below WP0.1 in production.
- **Restart:** the set is rebuilt from config at every start. Changing `AI_AGENT_MEMORY_ROOT` or
  `AI_AGENT_AUDIT_LOG_PATH` takes effect at the next start.
- **Owner-visible behaviour change from D-07, by design:** files under `~/Library` are refused.
  That includes `~/Library/Mobile Documents` (iCloud Drive) and `~/Library/CloudStorage`
  (Dropbox, Google Drive, OneDrive File Provider folders) until P3, where the owner can add
  exactly those folders back in Settings › Folders with owner auth (A-3). The backend's own
  checkout and `.env` are refused too (A-2). `~/Desktop`, `~/Documents` and `~/Downloads` are
  unaffected.

## 12. Definition of done

On top of 00 §8:

- [ ] WP0.1's regression tests fail on `redesign/main` and pass with the change. The PR shows
      both runs.
- [ ] Every `normalize_user_path` call site in `agent_host/` passes `blocked=`, or is the
      documented default. Check with
      `rg -n "normalize_user_path\(" agent_host | rg -v "blocked="`, which may list only the
      definition and the `functools.partial` in `main.py`.
- [ ] `CLAUDE.md` and `AGENTS.md` carry the new Security Invariants bullet.
- [ ] `test_shell_allow_store.py`, `test_permission_grants.py`, `test_approval_contract.py` and
      `test_cu_live_ipc.py` are byte-identical to `redesign/main` (`git diff --stat` empty for
      them).
- [ ] `docs/redesign-protocol.md` exists, and `tests/unit/test_redesign_protocol_doc.py` passes.
- [ ] `tests/regression/test_ui_only_methods_unreachable.py` exists with `UI_ONLY_METHODS` as
      its single list constant.
- [ ] No new `features` entry and no new handler registration. The only Swift diff is WP0.6
      (accessors and the error case; no surface, no stub).
- [ ] `main.py` is under 1500 lines, and the architecture tests (including
      `TestOwnerAuthBoundary`) are green.
- [ ] `handoff/status/STUBS.md` is unchanged (no stub removed in P0).

## 13. Open questions

None. Both earlier questions were decided after the spec was written:
- the backend's own `.env`, `.ai-agent-security/` and code are blocked (A-2, P0-D15);
- iCloud Drive and `~/Library/CloudStorage/*` stay blocked in P0, and P3 lets the owner add
  exactly those folders back (A-3).

## Proposed amendments

Both were accepted into `00-architecture.md` (2026-10-23):
- the former **A1** (block the backend's own secrets) is **A-2**, implemented in WP0.1
  (P0-D15);
- the former **A2** (card shell reads of always-blocked paths) is **A-4**, implemented in
  P4 WP4.3.
