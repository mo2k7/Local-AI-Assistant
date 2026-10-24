# 04 · Phase 3 — Folder access (R10)

Status: **draft for review**, 2026-10-23. Implements D-07 and the provider half of X-7.
Binding inputs, in order: `CLAUDE.md`, `docs/backend-plan/00-architecture.md`. Earlier notes:
`handoff/requests/BACKEND.md` §R10 (superseded where this file or 00 differs).

This is the most security-critical refactor in the plan. Every file and shell write check moves
from a list captured at startup to a snapshot read per operation. Read §6.1 and §8 before
writing any code, and write each WP's security tests first.

---

## 1. Outcome

After this phase the owner can:

- See, add, re-mode and remove the folders AI Agent may use, in **Settings › Folders** (T11) and
  in the first-run **Folders** step (T12). Each folder is **Read Only** or **Read and Change**.
  Adding a folder or loosening one asks for Touch ID or the login password; removing or narrowing
  is instant.
- See the backend's real **Always Blocked** list and each folder's live state: missing (deleted
  or unplugged), moved (something else is at that path now), unreachable (a network share that
  doesn't answer) or outside the `AI_AGENT_ALLOWED_ROOTS` ceiling.
- Rely on a change taking effect for the very next path check of every tool: the files tool,
  the chat shell, computer use's `run_shell` and prompt attachments (`input_paths`). Nothing
  needs a restart.
- Pick one of their folders from the composer's `@` menu, and see the shell's writable folders
  in the terminal footer.

UI stubs removed (all 11 R10 rows of `handoff/status/STUBS.md`):

| # | Where (file:line on `redesign/main`) | Task | Replaced by |
|---|---|---|---|
| 1 | `Services/Permissions/PermissionBackend.swift:12` | T01 | header comment rewritten; folders are live |
| 2 | `Services/Permissions/PermissionBackend.swift:98` | T01 | `loadFolders()` → `folders.list` |
| 3 | `Services/Permissions/PermissionBackend.swift:103` | T01 | `setFolderMode` → `folders.set_mode` |
| 4 | `Services/Permissions/PermissionBackend.swift:108` | T01 | `addFolder` → `folders.add` |
| 5 | `Services/Permissions/PermissionBackend.swift:113` | T01 | `removeFolder` → `folders.remove` |
| 6 | `Views/Composer/ComposerModel.swift:264` | T02 | `@` lists the owner's folders |
| 7 | `Views/Onboarding/OnboardingModel.swift:81` | T12 | design body copy when the list is live |
| 8 | `Views/Onboarding/OnboardingModel.swift:143` | T12 | folder count from the live list |
| 9 | `Views/Onboarding/OnboardingView.swift:204` | T12 | live rows, toggles, mode, Add Folder |
| 10 | `Views/Settings/FoldersPane.swift:22` | T11 | live list; text kept only for old backends |
| 11 | `Views/Shell/TerminalPanelView.swift:516` | T06 | "Allowed folders …" footer item |

Two markers counted under other R-items mention R10 in passing and are edited, not removed:
`Views/Settings/SettingsWindowView.swift:28` (R3: `canAddFolders` becomes feature-driven, the
marker stays for `canEditRuleExpiry`) and `Views/Palette/PaletteLiveCatalog.swift:18` (R7: the
"/ R10" mention is dropped, since Recent Files needs a file index, which no phase builds).

---

## 2. Scope

**In scope**

- Contracts: `RootsSnapshot`, `RootsProvider`, `PathDecision`, `ShellSandbox`, the `FolderStore`
  port and its value types.
- Path canonicalisation that is correct on case-insensitive APFS, for Unicode normalisation
  (NFC/NFD), for `/var` → `/private/var` and the other system aliases, and for the
  `/System/Volumes/Data` firmlink.
- The sealed folder store (`folders.bin`, X-1), the one-time seeding of existing installs, the
  `AI_AGENT_ALLOWED_ROOTS` ceiling, folder identity (device, inode, volume UUID) and a status
  monitor.
- Every consumer that captures roots by value today (§5 lists all 18 sites) reads a snapshot per
  operation instead: the files tool and its parts, the prompt's `input_paths`, the CLI one-shot
  path, the chat shell (classification, base PATH, run payload), computer use's shell context.
- Read-only semantics for both tools, including read-only folders nested inside read-and-change
  folders (shell sandbox carve-outs, capability-gated).
- What happens to running shells, pending applies and computer-use runs when a folder is removed
  or narrowed.
- IPC: `folders.list`, `folders.add`, `folders.set_mode`, `folders.remove`; broadcast
  `folders.changed`; the D-24 reasons they use.
- The cloud-drive carve-out (A-3, P3-D24): `folders.add` recognises exactly
  `~/Library/Mobile Documents/com~apple~CloudDocs` (iCloud Drive) and a direct child of
  `~/Library/CloudStorage/` (Dropbox, Google Drive, OneDrive); once the owner adds one with owner
  auth, only that subtree is reachable, in the chosen mode.
- Swift: the 11 stubs in §1, `LivePermissionBackend` folder methods, the `NSOpenPanel` picker,
  owner auth through `TouchIDGateModel`, `PermissionStore.isBlocked` from the backend's list, the
  shell sandbox carve-outs.
- Tests: `test_folder_store.py`, `test_folders_ipc.py`, `test_roots_provider_propagation.py`,
  `test_readonly_roots.py`, path-traversal extensions, the no-captured-roots AST guard.

**Out of scope**

- The always-blocked set itself and its first enforcement: P0 WP0.1. P3 moves it into the
  snapshot without changing its contents.
- Per-action permission levels and the policy gate (`files.change`, "Commands outside allowed
  folders"): P4 (D-08). P4 reads `RootsSnapshot`; it does not change it.
- `files edit_copy` and `doc_context`: P7. They call `normalize_user_path(..., access="write")`
  and `access="read"` defined here.
- Persisted undo (`files.undo`, D-05): P2 builds it; P3 only switches its "inside current write
  roots" check to the snapshot (WP3.3).
- Signed owner auth: P8 (D-01). P3 goes through `OwnerAuthVerifier` only.
- A file index for `@` file suggestions or palette Recent Files: not planned.
- Anything else under `~/Library`: only the two cloud-drive shapes of A-3 are addable
  (P3-D24); the rest of `~/Library` stays blocked whatever the owner does.

---

## 3. Preconditions

Merged before WP3.1 starts:

- **P0** in full: WP0.1 (always-blocked set enforced in `_path_security.py`), X-1
  `SealedDocument`, X-2 `IPCBridge.broadcast_lifecycle`, X-3 error-reason helper, X-4
  `OwnerAuthVerifier` + `AssertedOwnerAuth`, X-5 `Clock`, X-9 UI-only reachability test, X-10
  `docs/redesign-protocol.md` + doc test, and P0's Swift `IPCClient.backendFeatures` and
  `IPCRequestError.refused` / `.reason` (WP0.6).
- **P2** WP that adds `files.undo` (D-05), because WP3.3 migrates its write-root check.
- `poetry install`; `poetry run pytest` green; record pass/skip counts in the WP3.1 PR.

P0 names this spec uses (P0 is canonical for X-1…X-10, A-13):

| Name | From | Used for |
|---|---|---|
| `contracts/ports/roots.py` `BlockedSet` / `BlockedEntry` (with `path`, `liftable`), `fold_path`, `BlockedSet.match(path)`, `BlockedSet.with_lifted(keys)`; the composed set from `composition.build_blocked_paths(config)`; `_path_security.blocked_failure(display, entry)` | P0 WP0.1 | `RootsSnapshot.blocked`, the A-3 lift, the blocked refusal text |
| `SealedDocument(path, key, aad, max_bytes)`, `.load() -> SealedLoad(state, document)`, `.save(document)` raising `AdapterError` | P0 X-1 | `folders.bin` |
| `memory_manager.store.purpose_key("folders")` = `hmac(master, b"folders-key:v1")` | P0 X-1 | store key |
| `IPCBridge.broadcast_lifecycle(domain, action, payload) -> int` (async) | P0 X-2 | `folders.changed` |
| `contracts/types/ipc_errors.py` `reason_error(request_id, reason, message, *, extra=None) -> ErrorMessage` | P0 X-3 | every refusal |
| `OwnerAuthVerifier.verify(method, params, OwnerAuthClaim) -> OwnerAuthResult` (`.verified`), `OwnerAuthClaim.from_params(connection_id, params)`, `owner_auth_error_reason(result)` | P0 X-4 | add / widen |
| `Clock.wall_ms() -> int` | P0 X-5 | `added_at_ms` |
| `tests/regression/test_ui_only_methods_unreachable.py` `UI_ONLY_METHODS` | P0 X-9 | extended with `folders.*` |
| Swift `IPCClient.backendFeatures: Set<String>`, `IPCRequestError.reason: String?` | P0 WP0.6 | gating, error mapping |

**App feature gate:** the app enables every folder surface only when `"folders.list"` is in the
`auth.hello` `features` (D-11). The shell carve-outs are gated separately by the app's
`device.register` capability `shell.read_only_paths` (§6.3.5).

---

## 4. Decisions applied

| 00 decision | How P3 applies it |
|---|---|
| D-07 | Everything below. `RootsSnapshot` is served by `SealedFolderStore`; modes `readOnly`/`readWrite`; longest match; seeding once; env ceiling; blocked set inside the snapshot; `folders.add` refusals; Touch ID for add and widening. A-3: the cloud-drive carve-out (P3-D24). A-5: the fifth field `withheld`. A-6: narrowing always applies (P3-D25). |
| D-09 | `folders.bin`, purpose key `folders`, AAD `folders:v1`, `{schema_version, version, folders[]}`. Fail closed on `damaged`. |
| D-01 | `folders.add` and widening `folders.set_mode` call `OwnerAuthVerifier.verify`. No handler reads `owner_authenticated` itself. |
| D-10 | `folders.changed` is a broadcast through `broadcast_lifecycle` and carries the global `seq`. |
| D-11 | Swift enables folders only when `folders.list` is advertised; every replaced stub keeps the honest unavailable state for older backends. |
| D-21 | `folders.*` are IPC handlers only. X-9 is extended to prove it. |
| D-22 | Audit before acknowledge for every widening; records carry SHA-256 and lengths of paths, never paths. A narrowing applies even when its audit or write fails (A-6, P3-D25). |
| D-23 | `docs/redesign-protocol.md` §Folders with `<!-- example: -->` blocks; `docs/shell-protocol.md` and `docs/computer-use-live-protocol.md` updated for the new optional shell fields. |
| D-24 | Reasons used: `invalid_params`, `not_found`, `owner_auth_required`, `owner_auth_invalid`, `blocked_path`, `outside_ceiling`, `version_conflict`, `store_unavailable`, `cap`. |
| D-05 | The undo "inside the current write roots and not blocked" check becomes `normalize_user_path(..., access="write")` on a fresh snapshot. |

**Spec-level decisions.**

| Id | Decision | Why |
|---|---|---|
| P3-D1 | Paths are canonicalised with libc `realpath(3)` on the longest existing prefix (Python's `realpath` first, to resolve dangling links). **Allow-side** comparisons (inside a folder, longest match) are exact on canonical strings. **Deny-side** comparisons (blocked, withheld, carve-outs, protected ancestors) use P0's `fold_path`: `/System/Volumes/Data` stripped, NFC, case-folded. There is no second fold function. | Python's `os.path.realpath` keeps the caller's case and normalisation (verified: `/USERS/ME/LIBRARY` stays upper-case), so a case-sensitive deny check is bypassable on APFS. Folding the deny side can only over-deny; exact allow can only under-allow. |
| P3-D2 | A folder grants access to a path only if the folder itself is part of that path's **existing** canonical prefix. | An unmounted volume or a deleted folder grants nothing at once, before the monitor notices; a destination under a missing root is never "inside". |
| P3-D3 | A folder whose status is not `ok` is **withheld**: it denies its whole subtree, even under an active outer folder. `RootsSnapshot` gains a fifth field, `withheld`. | A read-only folder that disappears (or is mounted over) must never fall back to an outer read-and-change folder: losing a folder can only narrow access. |
| P3-D4 | `folders.add` refuses a path with a user symlink anywhere in it (`invalid_params`, `data.resolved_path`). The system aliases `/tmp`, `/var`, `/etc` resolve silently. Seeded env roots are resolved, as today. | The model can plant `~/Downloads/Photos → ~` and ask the owner to add "Photos"; the Touch ID prompt would show the link, not what it grants. |
| P3-D5 | Folder identity is `(volume UUID, inode)`, falling back to `(st_dev, inode)` when the volume has no UUID. Different identity at the path → `moved` (owner re-adds). Gone → `missing`; it reactivates by itself only when the same identity returns. | Rename/replace and same-named external disks must not silently inherit a grant. `st_dev` of external volumes changes across remounts; the volume UUID does not. |
| P3-D6 | Beyond D-07's list, `folders.add` refuses exactly `/private`, `/private/var`, `/Volumes`, `/Users`, and the subtrees `/dev`, `/cores`. `readWrite` (add or widen) is refused at or under `/usr`, `/bin`, `/sbin`, `/opt`, `/Applications` and every directory on the owner's PATH. | Writable program folders let the agent plant binaries the owner runs outside any sandbox (the reasoning behind shell Rulings 46/58/77j M2). Read Only stays allowed. |
| P3-D7 | The ceiling clips: a stored folder inside the ceiling is unchanged; a stored folder that contains ceiling roots is limited to them (`limited_to`); anything else is `outside_ceiling` (withheld). | "The env can only narrow access" (D-07), including for folders stored before the env changed. |
| P3-D8 | Two counters: the **store version** (persisted, on the wire, used for `expected_version`) and the **snapshot generation** (`RootsSnapshot.version`, in memory, bumped whenever the effective roots change, including status changes). | Status changes must invalidate shell sandboxes without pretending the owner changed anything. |
| P3-D9 | Seeding is decided by the table in §6.3.3: a `folders.seeded_at_ms` row in `memory.db` (new `app_meta` table) marks "seeded once"; a `folders.fresh` intent file written before `memory.db` exists marks a fresh install. A missing `folders.bin` after seeding is `damaged`, never a re-seed. | A deleted or lost store must fail closed, not re-grant home. |
| P3-D10 | Fresh installs start empty. A **fresh** install is seeded from `AI_AGENT_ALLOWED_ROOTS` only with the explicit opt-in `AI_AGENT_FOLDERS_SEED_FROM_ENV=1` (`source: "env"`), for headless and CLI use and for tests. | Secure default (D-07) unchanged; a daemon or CLI with no app could otherwise never get a folder. See §13 Q2. |
| P3-D11 | Read-only folders inside read-and-change folders reach the shell sandbox as `read_only_paths` (SBPL `require-not`), only for apps that report `shell.read_only_paths`. For older apps the backend drops every write root that contains a carve-out. | Precise for new apps, never looser for old ones. `require-not` verified with `sandbox-exec` on 2026-10-23. |
| P3-D12 | A narrowing of write access restarts **every** chat shell (`shell.end` with `roots_generation`) and refuses each chat's next command once with a restart notice. Widening is lazy (the app recreates a chat's shell on its next run). | A running job must not keep writing into a removed folder; a model that `cd`'d must not run its next relative command in another folder. |
| P3-D13 | A chat-shell run is refused if the generation changed between classification and send; the app refuses a `shell.run` whose `roots_generation` is below the last `shell.end` generation. | Closes the race between a narrowing and a run already being sent. |
| P3-D14 | Computer use reads the sandbox per act, its pre-check refuses a `run_shell` whose generation changed since assessment, the first `run_shell` after a change is refused with a restart notice, and a narrowing while a `run_shell` is in flight stops the session. No computer-use wire change. | Same guarantees as the chat shell, through the existing stop path. |
| P3-D15 | Mutation order: validate → policy (store plan) → owner auth → `expected_version` → audit → write → snapshot swap → event-bus publish → reply → broadcast. | Policy before auth avoids Touch ID for a path that will be refused; audit before write and reply (D-22). |
| P3-D16 | At most 64 folders (`cap`). Paths at most 1,024 UTF-8 bytes. | Bounded probes and file size. |
| P3-D17 | The macOS app keeps **no** security-scoped bookmarks. It is not App-Sandboxed (`ui/AIAgentUI/App/AIAgent.entitlements`: `com.apple.security.app-sandbox` = false), so `NSOpenPanel` URLs need no scope; only the path string goes to the backend. | C10: bookmarks are never authority, and the app has no use for them. |
| P3-D18 | Destructive file operations (move/rename/delete source, overwrite destination) refuse a path that is a configured folder or an ancestor of one, or an ancestor of a blocked path. | Generalises "The allowed root itself cannot be changed" (`changes.py:51`); moving `~/Projects` must not drag a read-only `~/Projects/ref` with it. |
| P3-D19 | Trashing a source on a different device from `~/.Trash` tries `<write root>/.ai-agent-trash` first. | `shutil.move` across devices copies the whole tree onto the boot disk. External volumes become ordinary folders here. |
| P3-D20 | `source` is `owner`, `migrated` or `env`. BACKEND.md's meaning of `env` (a list entry for env roots) is dropped: the env is a ceiling. | D-07. |
| P3-D21 | The status monitor runs every 5 s with a 1 s probe timeout per folder (3 s in `folders.add`), and on every `folders.list`. | Hung network mounts must never block a path check. |
| P3-D22 | The composer's `@` menu suggests the owner's active folders (not files) plus the Finder picker. | `folders.list` is the only index there is. |
| P3-D23 | `display_path` escapes C0/C1 controls and Unicode format characters as `\uXXXX`; `folders.add` refuses control characters. | Bidi and zero-width names must not spoof a Touch ID prompt or a list row (same rule as `changes.py:_display`). |
| P3-D24 | **Cloud-drive carve-out (A-3).** For each account home `h`, `folders.add` recognises exactly two shapes inside the `~/Library` block: `h/Library/Mobile Documents/com~apple~CloudDocs` and `h/Library/CloudStorage/<one component>` (`cloud_drive_root(c, homes)` in `memory/folder_paths.py`, deny-side folded comparison). Such a path is addable (owner auth, either mode) when the only blocked entries covering it are `liftable` (P0's `~/Library` entries). The snapshot's `blocked` is `base.with_lifted(L)`, where `L` is every stored folder with `source == "owner"`, status `ok` and a cloud-drive shape path. Everything else under `~/Library` stays unaddable: a subfolder of a cloud drive is addable only by the normal rules once its cloud-drive root is lifted, and a seeded (`migrated`/`env`) or withheld cloud folder lifts nothing. | A-3: these stay blocked until the owner adds them explicitly; once added, only that subtree is reachable, in the chosen mode. Lifting only owner-sourced, active, exact shapes means an env root, a migration, a missing volume or a crafted path can never open `~/Library`. |
| P3-D25 | **Narrowing always applies (A-6).** `folders.remove` and `folders.set_mode` to `readOnly` commit in memory (snapshot swap, event-bus publish, broadcast) even when the audit record or the store write fails. A failed audit still writes the store. A failed store write moves `folders.bin` aside (`os.replace` to `folders.bin.damaged-<ms>`) so the next start finds the seeded marker without a store and fails closed (`damaged`, no roots, P3-D9). Either failure adds `"audit": "store_unavailable"` to the normal result. Widening keeps the strict order (audit first; any failure refuses with `store_unavailable`, nothing changes). | Access must never stay wider than the owner asked because a log or a disk failed, and a restart must not resurrect a removed folder. |

---

## 5. Current code (verified)

Every place roots are captured by value on `redesign/main`, plus the code they flow into.
Verified 2026-10-23 with `grep -rn "allowed_roots\|roots=\|_roots\b" agent_host`.

| # | Site | What it does today |
|---|---|---|
| 1 | `agent_host/config.py:53-59`, `:111`, `:150-153`, `:213-218` | `allowed_roots` from `AI_AGENT_ALLOWED_ROOTS` (comma list, `expanduser`) or `[Path.home()]`. No way to tell "env set" from the default. |
| 2 | `agent_host/composition.py:30-33` | `roots_list` resolved from `config.allowed_roots` once; passed to `FilesPlugin(allowed_roots=…)` (`:36`), returned (`:84`) and logged by `main.py:317-328`. |
| 3 | `agent_host/adapters/tools/files/plugin.py:115-138`, `:247-251` | `self.allowed_roots` tuple; handed to `FileChanges` and `FileFinder`; read/info normalise against it. |
| 4 | `agent_host/adapters/tools/files/changes.py:34-52`, `:140-143`, `:159-172` | `self.roots`; builds `FilePlanBuilder` and `FileOperationEngine` with it; `path()` refuses the root itself; apply re-validates every snapshotted path with `exists=False` (`:140-143`). |
| 5 | `agent_host/adapters/tools/files/plan.py:70-79`, `:149-160`, `:219-256` | `self._allowed_roots`; every op's src/dest normalised against it. |
| 6 | `agent_host/adapters/tools/files/operation_engine.py:51-62`, `:150-163`, `:486-521` | `self._allowed_roots`; trash fallback `<root>/.ai-agent-trash`; per-op re-validation at execution time. |
| 7 | `agent_host/adapters/tools/files/find.py:24-36`, `:45-48`, `:74-81` | `self.roots`; Spotlight `-onlyin` each root; hits re-validated; relative path from the first matching root. |
| 8 | `agent_host/adapters/tools/files/scan.py:89-99`, `:163`, `:197-201`, `:250-255`, `:313-333`, `:353-380` | `self._allowed_roots`; walks each root; checks file symlinks; reads file heads for content snippets **before** `find.py` filters hits. |
| 9 | `agent_host/composition.py:167-212` | `register_shell`: `roots` resolved once; `build_base_path(roots=roots)` freezes the base PATH (`:171-176`); `ShellSessionClient(allowed_roots=…)` (`:183-185`); `plugin.configure(allowed_roots=roots)` (`:190-191`); `assess` closure over `roots` (`:205-207`); `ComputerShellContext(allowed_roots=tuple(client.allowed_roots))` (`:209-212`). |
| 10 | `agent_host/adapters/tools/shell/session_client.py:192-218`, `:220-234`, `:313-330` | `self.base_path`, `self.allowed_roots`; a fresh session's PATH is the base PATH; every `shell.run` payload carries both. |
| 11 | `agent_host/adapters/tools/shell/plugin.py:189`, `:218-247`, `:284-295`, `:339-345`, `:448`, `:456`, `:469-482` | `self._roots`; `_wired()` requires non-empty roots; classification, git config/creation checks and the writable-program check use it. |
| 12 | `agent_host/contracts/types/computer_shell.py:56-82` | `ComputerShellContext.allowed_roots` field and `sandbox_payload()`. |
| 13 | `agent_host/core/handlers/infrastructure.py:497-501` | `input_paths` checked with `list(self._config.allowed_roots)` and the injected `normalize_path_fn` (`main.py:618`). |
| 14 | `agent_host/core/handlers/infrastructure.py:1185-1190`, `:1206` | The computer-use actuator gets `self._computer_shell.sandbox_payload()` once per session. |
| 15 | `agent_host/computer_use/live_ipc.py:258-266`, `:292-293` | `IPCActuator` keeps `dict(shell_sandbox)` for the whole session and copies it into every `run_shell` act. |
| 16 | `agent_host/computer_use/live_session.py:541-547`, `:1154-1160`, `:2057-2061`, `:2236-2270` | `_shell_assess` (the closure from #9) and `_shell_cwd`; rights for `run_shell` come from it. |
| 17 | `agent_host/main.py:1096-1103` | CLI one-shot: `cli_roots` from `config.allowed_roots` into `FilesPlugin`. |
| 18 | `agent_host/adapters/tools/_helpers.py:63-64` | `_path_within_any_root`: dead code, no callers. |

Code the consumers call into:

| Site | What it does today |
|---|---|
| `agent_host/adapters/tools/_path_security.py:21-117` | `normalize_user_path(raw, *, allowed_roots, must_exist, operate_on_symlink_path, check_target_root)`: Python `resolve()` then `path == root or root in path.parents` (case- and normalisation-sensitive). P0 WP0.1 adds the blocked check here. |
| `agent_host/adapters/tools/shell/program_paths.py:74-87`, `:109-139`, `:146-190` | `is_writable` (folded), `build_base_path`, `programs_from_writable_dirs` — all take roots per call. |
| `agent_host/adapters/tools/shell/classifier.py:2952-2970`, `:1439` | `classify(..., allowed_roots=…)`; a write is "inside" when exactly under a root (`fold_case=False`). |
| `agent_host/adapters/tools/shell/computer_use.py:60-109` | `assess_for_computer_use(command, *, cwd, allowed_roots, home, base_path)`. |
| `agent_host/adapters/tools/shell/ipc_handlers.py:89-100` | `on_session_deleted` → `client.end_session` (the `shell.end` path P3 reuses). |
| `ui/AIAgentUI/Services/Shell/ShellIPCHandler.swift:396-421`, `:317-331` | The app recreates a chat's `ShellSession` when `allowed_roots`/`home`/`base_path` change (killing its jobs) and refuses a cwd outside the new roots (M-5). |
| `ui/AIAgentUI/Services/Shell/SandboxProfile.swift:201-215` | `make(writeRoots:…)`: `(allow file-write* (subpath root) …)`, later rules win. |
| `ui/AIAgentUI/Services/ComputerUse/Live/ComputerUseShell.swift:85-104`, `:160-172` | Parses `act.shell`; replaces the session when the sandbox changes. |
| `agent_host/main.py:258`, `:278-283`, `:317-328`, `:588-622`, `:809-811`, `:828-832`, `:937-941`, `:967-978` | Composition points (§6.4). `main.py` has 1,395 lines; `test_main_py_line_count_under_threshold` fails at 1,500. |

Facts verified on this machine for the design (2026-10-23, Python 3.13 venv, macOS 27.2):

- `os.path.realpath("/USERS/<me>/LIBRARY")` returns the input unchanged; libc `realpath(3)`
  returns `/Users/<me>/Library`. A folder created NFC and opened NFD resolves to the on-disk
  (NFC) name through libc `realpath`; Python `realpath` keeps NFD.
- `/var`, `/tmp`, `/etc` resolve to `/private/…`; `/` and the home folder report the same
  `st_dev`; every APFS volume root has inode 2.
- `Foundation.NSURL` resource keys (`NSURLVolumeUUIDStringKey`, `…IsLocalKey`,
  `…IsInternalKey`, `…IsRemovableKey`, `…SupportsCaseSensitiveNamesKey`) are importable
  (pyobjc Cocoa comes with the existing `pyobjc-framework-quartz` dependency) and cost ≈ 0.6 ms.
- SBPL `(allow file-write* (require-all (subpath R) (require-not (subpath R/ro))) (subpath R/ro/rw))`
  denies writes in `R/ro`, allows `R` and `R/ro/rw`, and denies creating a hard link to a file in
  `R/ro`.

---

## 6. Design

### 6.1 Contracts (Ring 0, stdlib only)

#### `agent_host/contracts/ports/roots.py` (extend P0's module)

```python
"""Folder access (D-07, X-7): the snapshot every path check reads, once per operation.

Strings, not Paths: every path here is canonical (§6.3.1) and compared as text. Allow-side
checks (``is_under``) are exact; deny-side checks (``is_under_folded``) use P0's ``fold_path``
(case, Unicode normalisation, the /System/Volumes/Data firmlink), so they can only over-deny.
P0's ``BlockedEntry``, ``BlockedSet`` and ``fold_path`` stay at the top of this module.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Literal, Protocol, runtime_checkable

FolderMode = Literal["readOnly", "readWrite"]
Access = Literal["read", "write"]
DecisionReason = Literal["ok", "no_folders", "outside", "read_only", "blocked", "withheld"]


def is_under(path: str, base: str) -> bool:
    """Exact, component-wise: ``path`` is ``base`` or inside it (allow side)."""
    if base == "/":
        return path.startswith("/")
    return path == base or path.startswith(base + "/")


def is_under_folded(path: str, base: str) -> bool:
    """Folded containment (deny side), with P0's fold_path."""
    return is_under(fold_path(path), fold_path(base))


def depth(path: str) -> int:
    return 0 if path == "/" else path.count("/")


@dataclass(frozen=True)
class PathDecision:
    allowed: bool
    reason: DecisionReason
    #: The governing folder (``ok``/``read_only``) or the withheld folder (``withheld``).
    root: str | None = None
    #: The label of the always-blocked entry that matched (``blocked``), e.g. "~/.ssh".
    matched: str | None = None


@dataclass(frozen=True)
class RootsSnapshot:
    """What every path check reads, taken once per operation.

    ``version`` is the snapshot *generation*: in memory, monotonic per process, bumped on any
    change of the effective roots (an owner change or a folder's status). It is not the store
    version on the wire. ``read_roots`` are every active folder (both modes); ``write_roots``
    the active ``readWrite`` ones (a subset). ``blocked`` is P0's always-blocked ``BlockedSet``
    (WP0.1), with ``lifted`` set to the owner-added cloud-drive folders (A-3, P3-D24).
    ``withheld`` are configured folders whose status is not ``ok``: they deny their subtree.
    Exactly these five fields (A-5).
    """

    version: int
    read_roots: tuple[str, ...]
    write_roots: tuple[str, ...]
    blocked: BlockedSet
    withheld: tuple[str, ...] = ()

    def __post_init__(self) -> None:
        """Raise ValueError unless: version >= 0; every root path is absolute, has no NUL, no
        trailing "/" (except "/"), no "//", "/./" or "/../"; each tuple is sorted and unique;
        set(write_roots) <= set(read_roots); read_roots and withheld are disjoint; every
        ``blocked.lifted`` key is the fold_path of a read root."""

    def blocked_match(self, canonical: str) -> BlockedEntry | None:
        """``self.blocked.match(canonical)``: the blocked entry covering ``canonical`` (folded,
        lifted cloud-drive folders honoured), or None."""

    def governing(self, canonical: str, existing_prefix: str) -> tuple[str | None, bool]:
        """The longest configured folder governing ``canonical``: ``(folder, is_withheld)``.

        An active folder R counts only if ``is_under(canonical, R)`` and
        ``is_under(existing_prefix, R)`` (P3-D2). A withheld folder W counts if
        ``is_under_folded(canonical, W)``. The deepest wins; at equal depth a withheld folder
        wins. ``(None, False)`` when nothing matches."""

    def decide(self, canonical: str, existing_prefix: str, access: Access) -> PathDecision:
        """1. blocked_match → blocked (``matched`` = the entry's label). 2. no read_roots and
        no withheld → no_folders.
        3. governing() → none: outside; withheld: withheld. 4. access == "write" and the
        governing folder not in write_roots → read_only. 5. ok."""

    def protected_inside(self, canonical: str) -> str | None:
        """A read root, withheld folder or blocked path equal to or inside ``canonical``
        (folded), i.e. what a move, rename or delete of ``canonical`` would drag along."""

    def outermost_read_roots(self) -> tuple[str, ...]:
        """read_roots not inside another read root (for walks and Spotlight)."""

    def carve_outs(self) -> tuple[str, ...]:
        """Read-only and withheld folders strictly inside a write root, sorted: what the shell
        sandbox must exclude from its writable areas."""


def write_narrowed(old: RootsSnapshot, new: RootsSnapshot) -> bool:
    """True when something writable under ``old`` is not under ``new``: an old write root W
    with ``not new.decide(W, W, "write").allowed``, a new carve-out, or a new blocked path."""


@runtime_checkable
class RootsProvider(Protocol):
    def snapshot(self) -> RootsSnapshot:
        """The current snapshot. Cheap (an attribute read), never blocks, never raises."""
        ...
```

#### `agent_host/contracts/ports/folder_store.py` (new)

```python
"""The owner-managed folder list (D-07): port and value types. Stdlib only."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Literal, Protocol

from agent_host.contracts.ports.roots import FolderMode, RootsSnapshot

FolderSource = Literal["owner", "migrated", "env"]
FolderStatus = Literal["ok", "missing", "moved", "unavailable", "outside_ceiling"]
VolumeKind = Literal["internal", "external", "network", "unknown"]
StoreState = Literal["ok", "damaged"]
FolderAction = Literal["add", "update", "set_mode", "remove", "recover"]
FolderRefusalReason = Literal[
    "invalid_params", "not_found", "blocked_path", "outside_ceiling",
    "version_conflict", "store_unavailable", "cap",
]
MAX_FOLDERS = 64


@dataclass(frozen=True)
class FolderEntry:
    path: str                       # canonical absolute path (the entry's identity)
    display_path: str               # "~/Downloads"; controls and format chars escaped
    mode: FolderMode
    source: FolderSource
    added_at_ms: int
    updated_at_ms: int
    status: FolderStatus
    volume: VolumeKind
    limited_to: tuple[str, ...] | None   # display paths of the ceiling roots it is clipped to


@dataclass(frozen=True)
class BlockedLocation:
    """One `folders.list` blocked row. Built from P0's BlockedSet entries (one per label,
    ``path`` = the entry's unfolded ``path``). Named apart from P0's matching ``BlockedEntry``."""
    path: str
    display_path: str


@dataclass(frozen=True)
class CeilingEntry:
    path: str
    display_path: str
    exists: bool


@dataclass(frozen=True)
class FolderListing:
    version: int                     # store version; 0 when damaged
    store_state: StoreState
    folders: tuple[FolderEntry, ...]  # sorted by path
    blocked: tuple[BlockedLocation, ...]
    ceiling: tuple[CeilingEntry, ...] | None
    max_folders: int = MAX_FOLDERS

    def to_wire(self) -> dict[str, Any]:
        """The `folders.list` result object (§7.1), keys exactly as documented."""


@dataclass(frozen=True)
class FolderPlan:
    """A validated change, not yet applied. Built by the store, carried by the use case."""
    action: FolderAction
    path: str
    display_path: str
    mode: FolderMode | None          # None for remove
    previous_mode: FolderMode | None # None for add and recover
    source: FolderSource | None
    widens: bool                     # needs owner auth
    noop: bool                       # nothing would change (no audit, no broadcast)
    base_version: int
    token: Any = field(default=None, compare=False, repr=False)  # adapter-private (identity)


@dataclass(frozen=True)
class FolderCommit:
    listing: FolderListing
    old: RootsSnapshot
    new: RootsSnapshot
    write_narrowed: bool
    saved: bool = True               # False: a narrowing applied in memory only (A-6, P3-D25)


class FolderRefused(Exception):
    """A refused plan or commit. ``reason`` is a D-24 reason."""

    def __init__(self, reason: FolderRefusalReason, message: str, *,
                 resolved_path: str | None = None) -> None:
        super().__init__(message)
        self.reason = reason
        self.message = message
        self.resolved_path = resolved_path


class FolderStore(Protocol):
    def listing(self) -> FolderListing: ...
    def plan_add(self, raw_path: str, mode: FolderMode) -> FolderPlan: ...
    def plan_set_mode(self, path: str, mode: FolderMode) -> FolderPlan: ...
    def plan_remove(self, path: str) -> FolderPlan: ...
    def commit(self, plan: FolderPlan, *, expected_version: int | None) -> FolderCommit: ...
    def recheck(self) -> FolderCommit | None: ...
```

`plan_*`, `commit` and `recheck` may block (filesystem, disk, network mounts); the core calls
them through `run_blocking`. `listing()` never blocks.

#### `agent_host/contracts/types/shell_sandbox.py` (new)

```python
"""What a sandboxed shell command may write, for one run (chat shell and computer use)."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

#: device.register capability: the app applies `read_only_paths` (SBPL require-not) and
#: honours `roots_generation` (docs/shell-protocol.md §1).
CAP_SHELL_READ_ONLY_PATHS = "shell.read_only_paths"


@dataclass(frozen=True)
class ShellSandbox:
    generation: int                    # RootsSnapshot.version it was derived from
    write_roots: tuple[str, ...]       # canonical write roots the profile allows
    read_only_paths: tuple[str, ...]   # carve-outs inside write_roots (empty for old apps)
    home: str
    base_path: str

    @property
    def key(self) -> tuple[tuple[str, ...], tuple[str, ...], str, str]:
        """What the app compares to decide whether a chat's shell must be recreated."""
        return (self.write_roots, self.read_only_paths, self.home, self.base_path)

    def payload(self) -> dict[str, Any]:
        """The wire keys: `allowed_roots` (= write_roots), `home`, `base_path`, plus
        `read_only_paths` when non-empty."""
```

The field is `write_roots`, not `allowed_roots`, so that after this phase the only attribute
read of `.allowed_roots` in `agent_host` is `Config`'s (the WP3.5 guard relies on it); the wire
key stays `allowed_roots`.

#### `agent_host/contracts/types/computer_shell.py` (modify)

`ComputerShellContext` loses `allowed_roots`, `base_path` and `sandbox_payload()`:

```python
#: assess(command, cwd, sandbox): the rights the command needs, or the refusal for the model.
ShellAssessor = Callable[[str, str, ShellSandbox], ComputerShellRights | str]


@dataclass(frozen=True)
class ComputerShellContext:
    home: str
    #: The current sandbox; the argument says whether the app applies read_only_paths.
    sandbox_for: Callable[[bool], ShellSandbox]
    redact: Callable[[str], str]
    assess: ShellAssessor | None = None
    read_only_paths_supported: bool = False

    def sandbox(self) -> ShellSandbox:
        return self.sandbox_for(self.read_only_paths_supported)

    def bound(self, read_only_paths_supported: bool) -> "ComputerShellContext":
        """Per computer-use session: the context for that app connection's capability."""
        return dataclasses.replace(self, read_only_paths_supported=read_only_paths_supported)
```

All three modules import only `__future__`, `dataclasses`, `typing`, `unicodedata` and other
`agent_host.contracts` modules (`test_no_imports_from_outer_rings`,
`test_no_external_framework_imports`).

### 6.2 Core (Ring 1)

#### `agent_host/core/use_cases/manage_folders.py` (new)

```python
class FoldersUseCases:
    def __init__(
        self,
        *,
        store: FolderStore,
        owner_auth: OwnerAuthVerifier,
        ipc_bridge: Any,
        audit: Callable[[str, dict[str, Any]], bool],   # True when the record was written
        event_bus: EventBus | None,
        run_blocking: Callable[..., Awaitable[Any]],
        db_timeout_seconds: float,
        monitor_interval_s: float = 5.0,
    ) -> None: ...

    async def handle_list(self, request: IncomingRequest, client: ClientConnection) -> None: ...
    async def handle_add(self, request: IncomingRequest, client: ClientConnection) -> None: ...
    async def handle_set_mode(self, request: IncomingRequest, client: ClientConnection) -> None: ...
    async def handle_remove(self, request: IncomingRequest, client: ClientConnection) -> None: ...
    def start_monitor(self) -> asyncio.Task[None]: ...
    async def stop_monitor(self) -> None: ...
```

It imports contracts only: `ports.folder_store`, `ports.roots`, `ports.owner_auth`,
`ports.event_bus`, `types.events.Event`, `types.ipc_messages`, `types.ipc_errors`,
`ports.client_connection`.

**Mutations** (`handle_add`, `handle_set_mode`, `handle_remove`) all follow this algorithm,
under one `asyncio.Lock` (`self._mutation_lock`) so two windows are serialised:

1. Parse `request.params` (unknown keys ignored, BACKEND §0.1):
   - `path`: `str`, 1–1,024 UTF-8 bytes, else `invalid_params`.
   - `mode` (add, set_mode): exactly `"readOnly"` or `"readWrite"`, else `invalid_params`.
   - `expected_version`: absent, `null`, or an `int` ≥ 0 that is not a `bool`, else
     `invalid_params`.
2. `plan = await run_blocking(store.plan_add | plan_set_mode | plan_remove, …,
   timeout_seconds=db_timeout_seconds)`. A `FolderRefused` becomes
   `reason_error(request.id, e.reason, e.message, extra={"resolved_path": …} when set)` (X-3). A
   `TimeoutError` from `run_blocking` becomes `store_unavailable`.
3. If `plan.widens`: `result = owner_auth.verify("folders.add" | "folders.set_mode",
   request.params, OwnerAuthClaim.from_params(str(client.address), request.params))` (the
   method as a string literal, P8 §6.2.5). Not `result.verified` → `reason_error(…,
   owner_auth_error_reason(result), result.message or <default>)` (`owner_auth_required` or
   `owner_auth_invalid`; P8 adds `expired`, `busy`). `folders.add` always widens; `set_mode`
   widens when `previous_mode == "readOnly"` and `mode == "readWrite"`; `remove` never widens.
4. If `plan.noop`: reply `store.listing().to_wire()` and stop (no audit, no event, no version
   bump).
5. If `expected_version` is an int, `store.listing().store_state == "ok"` and
   `expected_version != store.listing().version` → `version_conflict`.
6. Audit `folders_changed` (§6.2 audit table). `False` → for a widening, `store_unavailable`,
   nothing changed; for a narrowing (P3-D25, A-6), remember `audit_failed = True` and continue.
7. `commit = await run_blocking(store.commit, plan, expected_version=…)` inside
   `asyncio.shield` (a client disconnect must not cancel a commit half-way; the thread finishes
   either way). `FolderRefused` → audit `folders_change_failed` (best effort) and reply its
   reason. For a narrowing, `commit` never refuses for a write failure: it applies the change in
   memory, moves `folders.bin` aside and returns the commit with `saved = False` (§6.3.3).
8. If `commit.new.version != commit.old.version`: publish
   `Event(event_type="folders.changed", source="folders", payload={"generation":
   commit.new.version, "narrowed": commit.write_narrowed, "cause": plan.action})` on the event
   bus. Subscribers (shell, computer use) run synchronously and only schedule tasks.
9. Reply `ResultMessage.create(request.id, json.dumps(payload))` with `payload =
   commit.listing.to_wire()`, plus `"audit": "store_unavailable"` when `audit_failed` or not
   `commit.saved` (narrowing only, A-6).
10. `await ipc_bridge.broadcast_lifecycle("folders", "changed", {"version":
    commit.listing.version, "store_state": commit.listing.store_state, "cause": plan.action})`.

**`handle_list`:** run `store.recheck()` through `run_blocking` (timeout 5 s; a timeout is
ignored and the current listing is returned). If it returned a commit with a new generation,
do steps 8 and 10 with `cause: "status"`. Reply `store.listing().to_wire()`. No owner auth;
reads change nothing.

**Monitor:** `start_monitor()` creates a task that loops: sleep `monitor_interval_s`, run
`store.recheck()` through `run_blocking` (timeout 5 s), and on a new generation audit
`folders_status` (best effort) and do steps 8 and 10 with `cause: "status"`. Exceptions are
logged and the loop continues. `stop_monitor()` cancels and awaits it.

**Audit records** (event names are new `EventType`-style strings; D-22: no path text):

| Event | When | Fields |
|---|---|---|
| `folders_changed` | step 6, before every committed change | `action`, `path_sha256`, `path_chars`, `mode`, `previous_mode`, `source`, `owner_authenticated` (bool: the verifier said ok), `base_version`, `new_version` |
| `folders_change_failed` | step 7 failure | `action`, `path_sha256`, `base_version`, `reason` |
| `folders_status` | monitor or list found status changes | `changes: [{path_sha256, status, previous_status}]`, `generation` |
| `folders_seeded` | startup seeding (§6.3.3) | `count`, `source` (`migrated` or `env`), `ceiling` (bool) |
| `folders_store_damaged` | startup load | `cause`: `unreadable`, `missing_after_seed`, `no_key` |

`path_sha256` is the hex SHA-256 of the canonical path's UTF-8 bytes.

#### `agent_host/core/handlers/infrastructure.py` (modify)

- Constructor gains `roots_provider: RootsProvider | None = None`. `None` means no folders: every
  `input_paths` entry is refused.
- `input_paths` (`:497-501`): `self._normalize_path(raw_path, roots=snapshot, access="read",
  must_exist=True)` where `snapshot = self._roots_provider.snapshot()` is taken **once per
  prompt** before the loop. The `self._config.allowed_roots` read is removed.
- `run_computer_session` (`:1185-1206`): build `shell_ctx = self._computer_shell.bound(
  CAP_SHELL_READ_ONLY_PATHS in self._runtime.client_capabilities_for(client.address))` when a
  context is set; `IPCActuator(…, shell_sandbox=(lambda: shell_ctx.sandbox().payload()) if
  shell_ctx else None)`; `LiveSession(…, shell_context=shell_ctx)`.
- New `def on_folders_changed(self, event: Event) -> None`: if
  `event.payload.get("narrowed") is True` and `self._computer_live is not None` and
  `self._computer_live.shell_act_in_flight`: `self._computer_live.abort(CU_ROOTS_STOP_TEXT)` then
  `self._stop_computer_use()`. `CU_ROOTS_STOP_TEXT = "Folder access changed while a command was
  running, so the task was stopped. Check what the command changed before trying again."`

### 6.3 Adapters (Ring 2)

#### 6.3.1 `agent_host/memory/folder_paths.py` (new; shared by `adapters/tools` and `adapters/storage`)

```python
@dataclass(frozen=True)
class CanonicalPath:
    path: str             # canonical existing prefix + the given remaining components
    existing_prefix: str  # longest existing ancestor-or-self, canonical
    exists: bool          # path == existing_prefix

class PathCanonError(ValueError):
    """Unusable path (empty, NUL, too long, unresolvable). ``errno`` set when from the OS."""

def canonical_path(raw: str, *, must_exist: bool, cwd: str | None = None) -> CanonicalPath: ...
def display_path(canonical: str, home: str) -> str: ...
def escape_for_display(text: str) -> str: ...
def cloud_drive_root(canonical: str, homes: Sequence[str]) -> str | None:
    """A-3 (P3-D24): the cloud-drive root ``canonical`` is equal to or inside, else None. The
    roots are, per home h, h/Library/Mobile Documents/com~apple~CloudDocs and
    h/Library/CloudStorage/<one component>; compared with fold_path (deny side)."""

@dataclass(frozen=True)
class FolderIdentity:
    dev: int
    ino: int
    volume_uuid: str | None
    volume: VolumeKind

def probe_identity(canonical: str) -> FolderIdentity: ...   # raises OSError
```

`canonical_path` algorithm:

1. Refuse (`PathCanonError`): not a `str`; empty or whitespace only; contains `"\x00"`;
   `len(raw.encode("utf-8", "surrogateescape")) > 1024`.
2. `p = os.path.expanduser(raw)`; if not absolute, `p = os.path.join(cwd or os.getcwd(), p)`
   (today's `Path.cwd()` behaviour, kept).
3. `r = os.path.realpath(p)` (resolves every symlink it can, dangling ones through their text,
   then `.`/`..`).
4. Walk up from `r` while `os.lstat` raises `FileNotFoundError` or `NotADirectoryError`,
   collecting the missing tail components. Any other `OSError` → `PathCanonError`.
5. `c = _libc_realpath(e)` for the existing prefix `e`: ctypes `libc.realpath(os.fsencode(e),
   buf[1024])`, decoded with `os.fsdecode`. Failure → `PathCanonError` with its errno.
6. `path = os.path.join(c, *tail)` (or `c`); `exists = not tail`.
7. `must_exist and not exists` → `PathCanonError(errno=ENOENT)`.

`cloud_drive_root`: fold `canonical`; for each home, return the matching root's canonical
spelling when the folded path equals or is under `fold(h/Library/Mobile Documents/com~apple~
CloudDocs)`, or when it equals or is under `fold(h/Library/CloudStorage)/<c>` for a non-empty
first component `c` (the root is then `h/Library/CloudStorage/<c>`); `h/Library/CloudStorage`
itself is not a root.

`display_path`: `"~"` for the home folder, `"~/" + rest` under it, else the path; then
`escape_for_display`, which replaces every character of Unicode category `Cc` or `Cf` with
`\uXXXX` (lower-case hex, 4 digits; astral code points as their UTF-16 surrogate pair).

`probe_identity`: `st = os.lstat(canonical)` (raises); `S_ISDIR` required (else
`NotADirectoryError`); volume info from `Foundation.NSURL.fileURLWithPath_(canonical)
.resourceValuesForKeys_error_([UUID, IsLocal, IsInternal, IsRemovable], None)`:
`network` when not local, `external` when not internal or removable, else `internal`.
`Foundation` is imported lazily; if the import or the call fails, `volume_uuid=None`,
`volume="unknown"`.

#### 6.3.2 `agent_host/adapters/tools/_path_security.py` (rewrite of the public API)

```python
def normalize_user_path(
    raw_path: str,
    *,
    roots: RootsSnapshot,
    access: Access,
    must_exist: bool,
    operate_on_symlink_path: bool = False,
    check_target_root: bool = True,
    protect_ancestors: bool = False,
) -> Result[Path]: ...
```

The `allowed_roots` parameter and `path_within_roots` are deleted; P0's blocked parameter is
subsumed by `roots.blocked`. `serialize_stat` is unchanged.

1. `target = canonical_path(raw_path, must_exist=must_exist)`; `PathCanonError` →
   `Failure(VALIDATION, "Invalid path '<raw>': <reason>")` (today's wording).
2. `lexical = Path(os.path.normpath(os.path.join(os.getcwd(), os.path.expanduser(raw_path))))`;
   `link_op = operate_on_symlink_path and lexical.is_symlink()`.
3. If `link_op` (the operation acts on the link itself, as delete and move do today):
   `parent = canonical_path(str(lexical.parent), must_exist=must_exist)`;
   `subject = os.path.join(parent.path, lexical.name)`; `d = roots.decide(subject,
   parent.existing_prefix, access)`, refused → `Failure(PERMISSION, <message for d>)`. When
   `check_target_root` is also true, the link's target must pass `roots.decide(target.path,
   target.existing_prefix, access)` too (today's TOCTOU rule).
4. Otherwise (not a link, or the operation follows it): `subject = target.path`;
   `d = roots.decide(target.path, target.existing_prefix, access)`, refused → PERMISSION. This
   also applies when a caller passes `check_target_root=False` for a path that isn't a link:
   the item and its target are the same thing.
5. If `protect_ancestors` and `(inner := roots.protected_inside(subject))` →
   `Failure(PERMISSION, ancestor message)`.
6. `Success(Path(subject))`.

Model-facing messages (exact text; `{p}` is the canonical path, roots are display paths):

| Reason | Message |
|---|---|
| `no_folders` | `No folders are allowed yet, so nothing can be read or changed. Ask the owner to add one in Settings › Folders.` |
| `outside` | `'{p}' is outside the folders you can use ({roots}). The owner can add folders in Settings › Folders.` — `{roots}`: `outermost_read_roots()`, at most 10, then `and N more` |
| `read_only` | `'{p}' is in a Read Only folder ({root}), so it can't be changed. The owner can allow changes in Settings › Folders.` |
| `blocked` | P0's `blocked_failure(lexical, entry)` unchanged: `Path '{p}' is in an always-blocked location ({label}). The agent can never read or change anything there, by any path or link; do not retry.`, with `context = {"reason": "blocked_path", "blocked": label}` (so `input_paths` keeps P0's `data.blocked`). |
| `withheld` | `'{p}' is in a folder that is missing, moved or unavailable right now ({root}). The owner can check it in Settings › Folders.` |
| ancestor (folder) | `'{p}' contains a folder from the owner's folder list ({inner}), so it can't be moved, renamed or deleted.` |
| ancestor (blocked) | `'{p}' contains an always-blocked location ({inner}), so it can't be moved, renamed or deleted.` |

All are `ErrorCode.PERMISSION`, `source="path_security"`. Every refusal sets
`context["reason"]` (`blocked_path` for `blocked`, `outside_roots` for the others) so callers
(P7's `doc_context`, P2's undo) branch on it, never on message text.

#### 6.3.3 `agent_host/adapters/storage/folder_store.py` (new): `SealedFolderStore`

Implements both `FolderStore` and `RootsProvider`.

```python
class SealedFolderStore:
    MAX_BYTES = 262_144
    PROBE_TIMEOUT_S = 1.0
    ADD_PROBE_TIMEOUT_S = 3.0

    @classmethod
    def open(
        cls,
        *,
        document: SealedDocument,          # folders.bin, AAD b"folders:v1"
        meta: AppMeta | None,              # memory.db app_meta (None: no key source)
        fresh_intent: Path,                # <memory_root.parent>/folders.fresh
        db_preexisted: bool,
        seed_roots: Sequence[Path],        # Config.allowed_roots
        seed_from_env: bool,               # Config.folders_seed_from_env
        ceiling: tuple[str, ...] | None,   # canonical existing env roots, or None
        blocked: BlockedSet,               # composition.build_blocked_paths(config) (P0)
        home: str,                         # canonical home
        program_dirs: tuple[str, ...],     # canonical owner PATH dirs + developer bin
        clock: Clock,
        audit: Callable[[str, dict[str, Any]], bool],
        probe: Callable[[str], FolderIdentity] = probe_identity,
    ) -> "SealedFolderStore": ...

    def snapshot(self) -> RootsSnapshot: ...       # attribute read, no lock
    def listing(self) -> FolderListing: ...
    def plan_add(self, raw_path: str, mode: FolderMode) -> FolderPlan: ...
    def plan_set_mode(self, path: str, mode: FolderMode) -> FolderPlan: ...
    def plan_remove(self, path: str) -> FolderPlan: ...
    def commit(self, plan: FolderPlan, *, expected_version: int | None) -> FolderCommit: ...
    def recheck(self) -> FolderCommit | None: ...
```

State: `_folders: tuple[StoredFolder, ...]`, `_store_version: int`, `_store_state`,
`_status: dict[str, FolderStatus]`, `_generation: int`, `_snapshot: RootsSnapshot`,
`_lock: threading.Lock` (held by `commit` and the apply half of `recheck`), and a
`ThreadPoolExecutor(max_workers=4, thread_name_prefix="folder-probe")` for probes.
`snapshot()` returns `self._snapshot`, an immutable object replaced in one assignment.

**Persistence: `folders.bin`** in `config.memory_root.parent` (0600 in a 0700 directory),
`SealedDocument(path, key=purpose_key("folders"), aad=b"folders:v1", max_bytes=262_144)`.

```json
{
  "schema_version": 1,
  "version": 7,
  "folders": [
    {"path": "/Users/me/Downloads", "mode": "readWrite", "source": "owner",
     "added_at_ms": 1761200000000, "updated_at_ms": 1761200000000,
     "identity": {"dev": 16777233, "ino": 412233, "volume_uuid": "59BEFCC7-E49F-4622-888C-5FBEE5F35000",
                  "volume": "internal"}}
  ]
}
```

| Field | Type | Constraint |
|---|---|---|
| `schema_version` | int | exactly `1`; anything else → `damaged` |
| `version` | int | ≥ 1 |
| `folders` | array | 0–64 entries, sorted by `path`, unique `path` |
| `.path` | string | absolute, canonical form (no trailing `/`, no `//`, `.`, `..`), ≤ 1,024 UTF-8 bytes, no `Cc` character |
| `.mode` | string | `readOnly` \| `readWrite` |
| `.source` | string | `owner` \| `migrated` \| `env` |
| `.added_at_ms`, `.updated_at_ms` | int | ≥ 0, `updated_at_ms >= added_at_ms` |
| `.identity.dev` | int | ≥ 0 |
| `.identity.ino` | int | ≥ 1 |
| `.identity.volume_uuid` | string \| null | 36 chars `[0-9A-F-]` when present |
| `.identity.volume` | string | `internal` \| `external` \| `network` \| `unknown` |

Any unknown key at any level, any type or constraint violation → `damaged`. Every write is the
whole document, through `SealedDocument.save` (atomic `os.replace`, fsync).

**`AppMeta`** (`agent_host/memory/store.py`): new table `CREATE TABLE IF NOT EXISTS app_meta
(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at REAL NOT NULL)` created in `_init_db`,
plus `app_meta_get(key) -> str | None` and `app_meta_set(key, value) -> None` on the store and
a thin `AppMeta` wrapper the composition passes in. Key used: `folders.seeded_at_ms`.

**Fresh-install intent:** `composition.mark_fresh_install(config) -> bool` runs before
`run_preflight_migration`. It returns `True` when `config.memory_root / "memory.db"` exists
(the install pre-existed). Otherwise it creates `config.memory_root.parent` (0700) and the file
`folders.fresh` (`O_CREAT | O_EXCL | O_NOFOLLOW`, 0600, content `{"created_at_ms": n}`) and
returns `False`.

**Open: the seeding decision** (evaluated once in `open`, rows top to bottom, first match wins;
`load = document.load()`):

| `load.state` | marker | intent file | db pre-existed | Action | Store state |
|---|---|---|---|---|---|
| any | no key source (`meta is None`) | – | – | audit `folders_store_damaged{cause:"no_key"}` | `damaged` |
| `ok` (parses) | any | any | any | use it; set the marker if absent; delete the intent file | `ok` |
| `ok` (fails v1 parse) or `damaged` | any | any | any | audit `folders_store_damaged{cause:"unreadable"}` | `damaged` |
| `missing` | present | any | any | audit `folders_store_damaged{cause:"missing_after_seed"}` | `damaged` |
| `missing` | absent | present | any | fresh: empty doc v1 (or env seed when `seed_from_env`, `source:"env"`), write, set marker, delete intent | `ok` |
| `missing` | absent | absent | no | fresh, as above | `ok` |
| `missing` | absent | absent | yes | migrate: seed `seed_roots` as `readWrite`, `source:"migrated"`, write, set marker | `ok` |

Seeding resolves each root with `canonical_path(must_exist=True)` and `probe_identity`; roots
that fail either are skipped and logged (by count, not path). Duplicates collapse. More than 64
→ the first 64 by path; the rest logged. Seeded entries bypass the `folders.add` refusal rules
(D-07: no behaviour change); the blocked set still applies to every access. The audit
`folders_seeded` record is written **before** the document; if it fails, the store starts
empty in memory, nothing is written and the marker is not set, so the next start decides again.
If only the document write fails, the in-memory state is the decided one, the marker is not
set, and the failure is logged.

**Status probe** (`recheck` and `open`), per folder, in the executor with
`PROBE_TIMEOUT_S` (a probe still running from the previous round counts as timed out):

| Observation | Status |
|---|---|
| `lstat` raises `FileNotFoundError`/`NotADirectoryError` | `missing` |
| timeout, `PermissionError`, `TimeoutError`, `EIO` or any other `OSError` | `unavailable` |
| not a real directory (a symlink, a file) | `moved` |
| `canonical_path(path).path != path` (an ancestor became a link, the case changed) | `moved` |
| `ino` differs, or `volume_uuid` known and differs, or (no UUID) `dev` differs | `moved` |
| none of the above | `ok` |

`outside_ceiling` is not probed: it is computed from the ceiling (below). `recheck` runs the
probes without the lock, then takes the lock and applies the statuses only if
`_store_version` is unchanged since it started (otherwise it discards them; the next round
redoes them).

**Snapshot build** (after `open`, every `commit`, every applied `recheck`):

1. For each stored folder `f`:
   - effective paths `E(f)`: `[f.path]` if the ceiling is `None` or `f.path` is under a ceiling
     root; else the ceiling roots under `f.path` (`limited_to`); `[]` if none (status
     `outside_ceiling`).
   - if status is not `ok` or `E(f)` is empty → `f.path` goes to `withheld`;
   - else each `p` in `E(f)` becomes active with `f.mode`. When several folders yield the same
     `p`, the deepest folder's mode wins. An active `p` equal to a withheld path is dropped
     (withheld wins).
2. `read_roots` = sorted active paths; `write_roots` = those with `readWrite`; `blocked` =
   `base_blocked.with_lifted(L)` where `L` = the paths of stored folders with `source ==
   "owner"`, status `ok` and `cloud_drive_root(path, homes) == path` (P3-D24); `withheld` =
   sorted.
3. If `(read_roots, write_roots, blocked, withheld)` differs from the current snapshot's,
   `_generation += 1`. Assign `self._snapshot`.

A `damaged` store yields `RootsSnapshot(gen, (), (), base_blocked, ())` (nothing lifted).

**`plan_add(raw_path, mode)`** (no lock; reads an immutable copy of the state):

1. `raw_path` must start with `/`, contain no `Cc` character and no `..` component →
   else `invalid_params` ("Use the folder's full path."). `.` components and repeated `/` are
   then collapsed.
2. Walk the components from `/`: `lstat` each prefix. A symlink whose prefix is not `/tmp`,
   `/var` or `/etc` → `invalid_params`, `resolved_path = canonical_path(raw).path`, message
   `"<raw> is a link to <resolved>. Add that folder instead."`. `ENOENT` → `not_found`. The final
   component not a directory → `invalid_params` ("Choose a folder, not a file.").
3. `c = canonical_path(raw_path, must_exist=True).path`.
4. Refused (`blocked_path`):
   - `c` in `{"/", "/private", "/private/var", "/Volumes", "/Users"}`;
   - `c` under `/System`, `/Library`, `/private/etc`, `/private/var/db`, `/dev`, `/cores`;
   - `c` a proper ancestor of `home` (folded);
   - `snapshot.blocked_match(c)`, **unless** `cloud_drive_root(c, homes) == c` (exactly one of
     the two A-3 shapes, P3-D24; `homes` = the canonical home plus P0's `account_homes()`) and
     `base_blocked.with_lifted([c]).match(c) is None` (only liftable entries cover it).
     In that case the add proceeds (owner auth as for any add); refusing it instead says "Only
     iCloud Drive or a whole folder in ~/Library/CloudStorage can be added from ~/Library.";
   - `mode == "readWrite"` and `c` under `/usr`, `/bin`, `/sbin`, `/opt`, `/Applications` or any
     `program_dirs` entry (message: "AI Agent can't be allowed to change files in a folder
     that holds programs. Add it as Read Only.").
5. `ceiling is not None` and `c` not under a ceiling root → `outside_ceiling`.
6. Identity: `probe(c)` in the executor with `ADD_PROBE_TIMEOUT_S`; timeout or `OSError` →
   `not_found` ("The folder couldn't be reached.").
7. `store_state == "damaged"` → `action="recover"`, `widens=True` (the new document holds only
   this folder); stop here.
8. Existing entry with `path == c`: same mode and status `ok` → `noop`. Otherwise
   `action="update"` (mode and identity refreshed, `updated_at_ms` set): this is also how the
   owner re-confirms a `missing`, `moved` or `unavailable` folder. `widens=True`.
9. New entry: 64 entries already → `cap`. `action="add"`, `source="owner"`, `widens=True`.

**`plan_set_mode(path, mode)`**: `damaged` → `store_unavailable`; no entry with exactly `path`
→ `not_found`; same mode → `noop`; to `readWrite`: the program-folder rule of step 4 →
`blocked_path`, `widens=True`; to `readOnly`: `widens=False`.

**`plan_remove(path)`**: `damaged` → `store_unavailable`; no entry → `not_found`;
`widens=False`.

**`commit(plan, *, expected_version)`** under `_lock`:

1. `plan.base_version != _store_version` → `version_conflict` (another commit got in between;
   the use-case lock makes this a defence only). `expected_version` is not re-checked here.
2. Build the new folder tuple. Version: `_store_version + 1`; for `recover`,
   `max(_last_known_version + 1, 1)` where `_last_known_version` is the highest version seen
   in this process.
3. `document.save(doc)`; `AdapterError` →
   - widening (`plan.widens`) or `recover`: `store_unavailable` ("Couldn't save the folder list.
     Nothing changed."). In-memory state is untouched;
   - narrowing (`remove`, `set_mode` to `readOnly`; P3-D25, A-6): continue with step 4 in memory,
     then `os.replace(folders.bin, folders.bin.damaged-<wall_ms>)` inside the 0700 directory (a
     rename needs no free space), so the next start sees the seeded marker without a store and is
     `damaged` (no roots, P3-D9); return the commit with `saved=False`. If the rename fails too,
     log CRITICAL (the next start may load the older, wider list; the owner is told by the
     reply's `audit` marker).
4. Update memory; the changed entry's status is `ok` (probed in the plan); rebuild the snapshot.
5. Return `FolderCommit(listing, old, new, write_narrowed(old, new))`.

#### 6.3.4 Files tool (`agent_host/adapters/tools/files/`)

Constructors take the provider; no class stores roots or a snapshot:

```python
FilesPlugin(*, roots: RootsProvider, plan_store: Any, spotlight: SpotlightPort | None = None,
            scanner: Scanner | None = None, search_scan_limit: int = 20000,
            operation_journal: Any = None)
FileChanges(roots: RootsProvider, *, plan_store: Any, operation_journal: Any = None)
FilePlanBuilder(*, plan_store: Any, roots: RootsProvider)
FileOperationEngine(*, plan_store: Any, roots: RootsProvider, operation_journal: Any | None = None)
FileFinder(roots: RootsProvider, *, spotlight: SpotlightPort | None = None,
           scanner: Scanner | None = None, scan_limit: int = 20000)
FileScanner(roots: RootsProvider, *, max_entries: int = 20000, deadline_seconds: float = 2.0,
            lstat: Callable[[str], Any] = os.lstat,
            read_head: Callable[[Path, int], bytes] = _read_head)
```

The attribute holding it is `self._roots_provider` everywhere (the AST guard in WP3.5 refuses
any attribute named `*roots`).

**Access per operation** (the same table drives propose, apply pre-validation and the engine):

| Operation | Source | Destination |
|---|---|---|
| `read`, `info`, `find` hits, scanner symlink hits, `input_paths` | `read` | – |
| `copy` (plan or direct) | `read` | `write`; `protect_ancestors` when `overwrite_policy == "overwrite"` |
| `move`, `rename` (plan or direct) | `write`, `protect_ancestors`, symlink-path rules as today | `write`; `protect_ancestors` when overwriting |
| `delete` (plan) | `write`, `protect_ancestors`, symlink-path rules as today | – |
| `create_folder` | `write` | – |
| in-memory undo (`FileChanges.reverse`) | current: `write` + `protect_ancestors`; original: `write` | – |
| `files.undo` (P2, D-05) | as the reverse of the recorded op: `write` | – |

**Snapshot per operation:**

- `FilesPlugin.execute` read/info: one `snapshot()` per call.
- `FilePlanBuilder._execute_inner` (propose): one snapshot for the whole proposal.
- `FileChanges.propose`: the same snapshot for the fingerprint loop. `self.snapshots[plan_id]`
  becomes `dict[Path, tuple[tuple | None, Access, bool]]` (fingerprint, access,
  protect_ancestors), so apply re-validates with the access each path needs.
- `FileChanges.apply` (`:140-143`): one fresh snapshot; **every** recorded path is
  re-validated before the engine runs; the first refusal raises `ValueError("A folder in this
  plan is no longer allowed (<message>). Nothing was changed; propose a new plan.")`. Nothing
  runs.
- `FileOperationEngine._execute_inner`: a fresh snapshot **per op** (`:486-521`), so a removal
  during an apply stops every later op; the op's result carries the refusal message.
- `FileFinder.find`: snapshot A for Spotlight (`outermost_read_roots()`) and the scanner; a
  fresh snapshot B validates every hit (a folder removed during the scan contributes nothing).
- `FileScanner.query`: one snapshot for the walk. Walk only `outermost_read_roots()`. Prune a
  directory when `decide(child, child, "read").reason in {"blocked", "withheld"}`; skip a file
  the same way **before** `_read_head`, so no byte of a blocked or withheld file is read.
  `_relative_parent`, `_path_is_excluded`, `_path_within_allowed_roots` and
  `_ordered_walk_targets` take the snapshot as an argument.
- `FileChanges.path(raw, *, exists, access, protect)` replaces `path(raw, *, exists)`; the
  `result.value in self.roots` check (`:50-51`, `:169-170`) is replaced by `protect_ancestors`.

**Trash** (`operation_engine.py:150-163`): `_trash_directory_candidates(src_path, snapshot)`.
`root = snapshot.decide(src, src, "write").root`. If `os.stat(src).st_dev !=
os.stat(Path.home()).st_dev`, the order is `[<root>/.ai-agent-trash, ~/.Trash]`; otherwise
`[~/.Trash, <root>/.ai-agent-trash]` as today.

#### 6.3.5 Shell (`agent_host/adapters/tools/shell/`)

**`sandbox_scope.py` (new):**

```python
class ShellSandboxFactory:
    def __init__(self, *, home: str, owner_path: str, developer_bin: str | None,
                 temp_dirs: tuple[str, ...] = DEFAULT_TEMP_DIRS) -> None: ...

    def for_snapshot(self, snapshot: RootsSnapshot, *,
                     read_only_paths_supported: bool) -> ShellSandbox: ...
```

1. `W = snapshot.write_roots`, `C = snapshot.carve_outs()`.
2. Supported: `allowed = W`, `ro = C`. Not supported (old app): `allowed = tuple(w for w in W if
   not any(is_under_folded(c, w) and c != w for c in C))`, `ro = ()`.
3. `base_path = build_base_path(owner_path, developer_bin=…, roots=allowed, home=home,
   read_only=ro)`.
4. Return `ShellSandbox(snapshot.version, allowed, ro, home, base_path)`. Cache the last four
   results keyed by `(snapshot.version, read_only_paths_supported)`.

**`program_paths.py`:** `is_writable`, `build_base_path` and `programs_from_writable_dirs` gain
`read_only: Sequence[str | Path] = ()`. `is_writable` (deny side: "writable" means "flag it"):
roots match folded as today; a read-only path excludes only when it matches **exactly** on
`_resolve` output and is deeper than the deepest matching root. Temp folders stay writable.

**`classifier.py`:** `classify(command, *, cwd, allowed_roots, home, read_only_paths=())`
(parameters are per call and stay). `_Analysis` renames its attribute `self.roots`
(`:1322`) to `self.write_areas` (the WP3.5 guard refuses attributes named `*roots`) and keeps
the resolved read-only list as `self.read_only_areas`. In `write()` (`:1439`): `inside = <exact
under a write area>` and not `<folded under a read-only area deeper than that write area>`. A
write into a carve-out is therefore an outside write: high risk, owner auth, exact path in
`extra_write_paths` (`docs/shell-protocol.md` §5), never `offers_always`.

**`computer_use.py`:** `assess_for_computer_use(command, *, cwd, sandbox: ShellSandbox,
home)`: `classify(…, allowed_roots=sandbox.write_roots, read_only_paths=
sandbox.read_only_paths)`, `base_path=sandbox.base_path`, git checks with
`roots=sandbox.write_roots`.

**`session_client.py`:**

```python
ShellSessionClient(*, home: str, roots: RootsProvider, done_grace_s=…, stop_wait_s=…,
                   background_start_s=…, max_sessions=…, output_keep_chars=…, poll_s=…)
```

The provider is held as `self._roots_provider`. `ShellSession` gains `sandbox_key: tuple |
None = None` and `restart_pending: bool = False`; a fresh session has `cwd=home`, `path=None`.

```python
def sync_sandbox(self, session: ShellSession, sandbox: ShellSandbox) -> str | None:
    """Called under session.lock before classification. Returns a refusal text or None."""
```

1. `session.restart_pending`: clear it; `cwd = home`; `path = sandbox.base_path`;
   `sandbox_key = sandbox.key`; mark every job `running=False`; return `SHELL_RESTARTED_TEXT`.
2. `sandbox_key is None` (first run): `path = sandbox.base_path`, `sandbox_key = sandbox.key`;
   return None.
3. `sandbox_key != sandbox.key` (the app will recreate this chat's shell and kill its jobs):
   `path = sandbox.base_path`; mark every job `running=False`; `sandbox_key = sandbox.key`. If
   `cwd != home` and `cwd` is not under a `sandbox.write_roots` entry (folded, as the app's
   `isInside`), set `cwd = home` and return `SHELL_RESTARTED_TEXT`. Else return None.

`run(session, *, sandbox: ShellSandbox, with_generation: bool, …)` replaces
`self.base_path`/`self.allowed_roots` with `**sandbox.payload()` and adds `"roots_generation":
sandbox.generation` when `with_generation` is true (the plugin passes the app's
`shell.read_only_paths` capability). Immediately before `send_event`: if
`self._roots_provider.snapshot().version != sandbox.generation`, return
`RunOutcome(run_id, refused=ROOTS_CHANGED_TEXT)` without sending.

```python
def restart_all(self, generation: int) -> None:
    """A write narrowing: every chat shell restarts (P3-D12)."""
```

For every session: `restart_pending = True`, every job `running=False`; abort every waiting
run with `RUN_STOPPED_ROOTS_TEXT`; then spawn `shell.end {session_id, roots_generation:
generation, reason: "roots_narrowed"}` through each session's `send_control` (quietly, as
`end_session` does). Sessions are kept (so the notice reaches the model); waiting runs end with
an error result.

Texts (model-facing):

```python
SHELL_RESTARTED_TEXT = (
    "The shell restarted because folder access changed: it now starts in your home folder, and "
    "earlier cd and exported variables are gone. Nothing was run. Run the command again (use "
    "absolute paths, or cd first).")
ROOTS_CHANGED_TEXT = (
    "Folder access changed while this command was waiting, so nothing was run. Run it again to "
    "get a fresh check.")
RUN_STOPPED_ROOTS_TEXT = (
    "Folder access changed while the command was running, so the shell was stopped. Check what "
    "the command changed before running it again.")
```

**`plugin.py`:** `configure(*, client, allow_store, roots: RootsProvider, sandboxes:
ShellSandboxFactory, home, audit, classify_fn, output_filters)` (the `allowed_roots` keyword is
removed). `_wired()` = client, home, roots provider and factory set; empty write roots are fine
(every write is then an outside write). `_run`:

1. `snapshot = roots.snapshot()`; `sandbox = sandboxes.for_snapshot(snapshot,
   read_only_paths_supported=CAP_SHELL_READ_ONLY_PATHS in ctx.client_capabilities)`.
2. Under `session.lock`: `notice = client.sync_sandbox(session, sandbox)`; a notice → audit
   decision `shell_restarted`, return `_failure(notice, refused=notice)`.
3. Classify with `allowed_roots=sandbox.write_roots`, `read_only_paths=
   sandbox.read_only_paths`; `_plan` uses `sandbox.write_roots` for `git_config_run`,
   `git_creation`, `programs_from_writable_dirs(..., read_only=sandbox.read_only_paths)` and
   `sandbox.base_path` for `path_folder_grant`.
4. `client.run(…, sandbox=sandbox, with_generation=<capability>)`. A `ROOTS_CHANGED_TEXT`
   refusal is audited as decision `roots_changed`.

`permission_class` (request_permission) uses `read_only_paths_supported=False` (the stricter
fallback, since the connection is unknown there).

**`ipc_handlers.py`:** `def on_folders_changed(self, event: Any) -> None`: when
`event.payload.get("narrowed") is True` and `event.payload.get("generation")` is an `int`, call
`self._client.restart_all(event.payload["generation"])`; anything else is ignored.

**Wire** (`docs/shell-protocol.md`, all optional, capability-gated):

- §1: capability `shell.read_only_paths`.
- §2.1 `shell.run`: `read_only_paths` ([string], absolute, canonical; folders inside
  `allowed_roots` the profile must exclude from every writable area) and `roots_generation`
  (int ≥ 1). The base PATH sentence becomes "recomputed whenever the write roots change".
- §2.3 `shell.end`: `roots_generation` and `reason: "roots_narrowed"`; the app then refuses any
  later `shell.run` whose `roots_generation` is lower.
- §7: decisions `roots_changed` and `shell_restarted`.

#### 6.3.6 Computer use

- `live_ipc.IPCActuator(…, shell_sandbox: Callable[[], Mapping[str, Any] | None] | None)`: the
  callable runs at every `run_shell` act; its result is deep-copied into `message["shell"]`.
  `None` (no callable, or the callable returns `None`) leaves the key out, as today.
- `live_session.LiveSession`:
  - `self._shell_context = shell_context`; `self._shell_cwd = shell_context.home`;
    `self._shell_generation: int | None = None`.
  - `_shell_rights` (`:2236`): `sandbox = self._shell_context.sandbox()`. If
    `self._shell_generation is not None and sandbox.generation != self._shell_generation`: set
    `_shell_generation = sandbox.generation`, `_shell_cwd = sandbox.home`,
    `_shell_cwd_uncertain = False`, return `(action, CU_SHELL_RESTARTED_TEXT)`. Else set
    `_shell_generation = sandbox.generation` and call `assess(command, self._shell_cwd,
    sandbox)` (and the M9 probe with the same sandbox).
  - `_precheck` (`:1772`): for `run_shell`, if `self._shell_context.sandbox().generation !=
    self._shell_generation`: append `HistoryItem(action, False, CU_ROOTS_CHANGED_TEXT,
    notice=True)` and return `(state, None)` (nothing is done; the model re-plans).
  - New read-only property `shell_act_in_flight: bool`: true from `_send` of a `run_shell` until
    its result (or `_ActUnknown`) returns, set and cleared next to `self._in_flight`.
- Texts: `CU_SHELL_RESTARTED_TEXT = "Not run: folder access changed, so the shell restarted in
  your home folder (earlier cd and exports are gone). Run the command again with absolute
  paths."`, `CU_ROOTS_CHANGED_TEXT = "Not run: folder access changed after this command was
  approved. Plan the step again."`
- `docs/computer-use-live-protocol.md` §2 table (`:87`) and §4 (`:1038-1041`): `act.shell` may
  carry `read_only_paths` (same meaning as the chat shell). No other wire change.

### 6.4 Composition

All new wiring lives in `agent_host/composition.py`; `main.py` grows by at most 14 lines.

```python
def mark_fresh_install(config: Config) -> bool: ...

def build_folder_access(
    config: Config, memory_manager: Any, audit_logger: Any, *,
    db_preexisted: bool, clock: Clock, blocked: BlockedSet, home: str | None = None,
) -> SealedFolderStore: ...   # blocked: P0's build_blocked_paths(config), built once in main.py

def register_folders(
    server: Any, store: SealedFolderStore, *, ipc_bridge: Any, audit_logger: Any,
    event_bus: Any, owner_auth: OwnerAuthVerifier, run_blocking: Callable[..., Awaitable[Any]],
    db_timeout_seconds: float,
) -> FoldersUseCases: ...
```

`build_folder_access`: `home = canonical_path(str(Path.home()), must_exist=True).path`;
ceiling = canonical existing directories of `config.allowed_roots` when
`config.allowed_roots_env` (non-existing ones dropped with a warning; an empty result is an
empty ceiling, which allows nothing); `program_dirs` = canonical existing directories of
`os.environ["PATH"]` plus `developer_bin_dir()`; `blocked` is the `blocked` argument (P0's
`build_blocked_paths(config)`, the set `main.py` already builds once as `blocked_paths`); the key
from
`memory_manager.store.purpose_key("folders")` (absent → `meta=None` → `damaged`); `audit` wraps
`audit_logger.log_event` and returns `False` on `AuditLogError`.

`register_folders` builds `FoldersUseCases` and registers `folders.list`, `folders.add`,
`folders.set_mode`, `folders.remove`.

`_build_strict_tool_executor(config, event_bus, *, roots: RootsProvider, …) -> ToolExecutor`
(the roots list is no longer returned). `register_shell(…, *, roots: RootsProvider, …)` builds
`factory = ShellSandboxFactory(home=str(home), owner_path=…, developer_bin=…)` once (the
existing `owner_path`/`developer_bin` arguments, `composition.py:171-176`),
`ShellSessionClient(home=str(home), roots=roots)`, `plugin.configure(…, roots=roots,
sandboxes=factory)`, subscribes `handlers.on_folders_changed` to `"folders.changed"`, and hands
computer use the context below. `home` becomes `Path(canonical_path(str(Path.home()),
must_exist=True).path)` (libc spelling, the same string the folder store uses).

```python
computer_shell(ComputerShellContext(
    home=str(home),
    sandbox_for=lambda supported: factory.for_snapshot(roots.snapshot(),
                                                       read_only_paths_supported=supported),
    redact=redact,
    assess=lambda command, cwd, sandbox: assess_for_computer_use(
        command, cwd=cwd, sandbox=sandbox, home=home),
))
```

`Config` (`agent_host/config.py`) gains `allowed_roots_env: bool = False` (set by `from_env`
when `AI_AGENT_ALLOWED_ROOTS` is non-empty) and `folders_seed_from_env: bool = False`
(`AI_AGENT_FOLDERS_SEED_FROM_ENV`, parsed with `_parse_bool_env`, default false).
`.env.example:8` explains both.

**`main.py` insertion points** (anchors are the current statements):

| Where | Change |
|---|---|
| before the `try:` at `:258` (`run_preflight_migration`) | `db_preexisted = mark_fresh_install(config)` |
| after the MemoryManager block (`:278-283`) | `folder_store = build_folder_access(config, memory_manager, audit_logger, db_preexisted=db_preexisted, clock=clock, blocked=blocked_paths)` (P0's `blocked_paths`, whose `build_blocked_paths(config)` line moves above the MemoryManager block; any exception → log, `EXIT_CONFIG_ERROR`) |
| `:317-328` | `tool_executor = _build_strict_tool_executor(config, event_bus, roots=folder_store, …)`; the log line prints `len(folder_store.snapshot().read_roots)` |
| `:588-622` `InfrastructureHandlers(` | add `roots_provider=folder_store` |
| `:809-811` `register_shell(` | add `roots=folder_store`; then `event_bus.subscribe("folders.changed", infra.on_folders_changed)` |
| after `:832` (`notes.list_versions`) | `folders_uc = register_folders(server, folder_store, ipc_bridge=ipc_bridge, audit_logger=audit_logger, event_bus=event_bus, owner_auth=owner_auth, run_blocking=runtime.run_blocking_with_timeout, db_timeout_seconds=db_timeout_seconds)` |
| after `:939` (`self_check_task = …`) | `folders_uc.start_monitor()` |
| in `finally` (`:967`) | `await folders_uc.stop_monitor()` |
| CLI `main()`: before the `try:` at `:1065`; after `:1085-1089`; `:1096-1103` | `mark_fresh_install`; `build_folder_access(…)` (move the audit-logger block `:1118-1135` above the plugin block so seeding can audit); `FilesPlugin(roots=folder_store, …)` |

`owner_auth` and `clock` are the instances P0 creates in `run_server`.

### 6.5 Concurrency and failure modes

| Situation | Behaviour | Test |
|---|---|---|
| Crash during `commit` before `os.replace` | Old document intact; restart loads it. The audit log may show a `folders_changed` whose write didn't land; `folders.list` shows the truth. | `test_folder_store.py::test_commit_crash_before_replace_keeps_old_document` |
| Crash after `os.replace`, before the reply | New document persisted; the app resyncs on reconnect (`folders.list`). | `test_folder_store.py::test_reopen_after_commit_sees_new_version` |
| `folders.bin` tampered, wrong key/AAD, symlinked, group-readable, too big, bad schema | `damaged`: no roots, `store_state: "damaged"`; only an owner-authenticated `folders.add` writes a new list. | `test_folder_store.py::test_tampered_store_is_damaged_and_grants_nothing` and siblings |
| `folders.bin` missing after seeding | `damaged`, never re-seeded. | `test_folder_store.py::test_missing_after_seed_is_damaged_not_reseeded` |
| Crash on first start after `memory.db` was created, before `folders.bin` | Intent file present → still fresh (empty). | `test_folder_store.py::test_crash_after_db_created_before_store_stays_fresh` |
| Disk full or unwritable on commit | Widening: `store_unavailable`; snapshot unchanged. Narrowing (A-6): applied in memory, `folders.bin` moved aside so the next start is `damaged`, reply carries `audit: "store_unavailable"`. | `test_folders_ipc.py::test_store_write_failure_refuses_widening_and_keeps_snapshot`, `::test_narrowing_write_failure_applies_in_memory_and_next_start_is_damaged` |
| Audit write fails | Widening: `store_unavailable`; nothing changed (D-22). Narrowing (A-6): applied and saved; reply carries `audit: "store_unavailable"`. | `test_folders_ipc.py::test_audit_failure_refuses_widening`, `::test_audit_failure_still_applies_narrowing` |
| Two windows change folders at once | Serialised by the use-case lock; a stale `expected_version` → `version_conflict`; every window gets `folders.changed`. | `test_folders_ipc.py::test_two_windows_serialised_and_stale_version_refused` |
| Client disconnects mid-request | The commit completes (shielded); other windows get the broadcast. | `test_folders_ipc.py::test_disconnect_mid_commit_still_commits_and_broadcasts` |
| Folder removed while a task reads | The next call refuses (`outside`/`withheld`). One call whose check already passed completes. | `test_roots_provider_propagation.py::test_removed_folder_refuses_next_read_without_restart` |
| Folder removed between propose and apply | Apply pre-validation refuses the whole plan; nothing runs. | `test_readonly_roots.py::test_apply_after_folder_removed_changes_nothing` |
| Folder removed during apply | Later ops refused per op; earlier ops stay done (trash-based, undoable while write roots allow). | `test_roots_provider_propagation.py::test_mid_apply_removal_stops_later_ops` |
| Write narrowing while a chat command runs | Every chat shell restarts (`shell.end`); waiting runs end with `RUN_STOPPED_ROOTS_TEXT`; each chat's next command gets the restart notice once. | `test_shell_session_client.py::test_narrowing_restarts_all_sessions_and_aborts_runs` |
| Narrowing races a run being sent | Generation checked before send; the app refuses `roots_generation` below the last `shell.end`. | `test_shell_tool.py::test_generation_change_before_send_refuses_run`; Swift `runOlderThanEndGenerationIsRefused` |
| Narrowing while computer use runs a command | Session stopped through `abort` + `_stop_computer_use`; the app kills the process group on stop. | `test_cu_live_session.py::test_narrowing_stops_session_with_shell_in_flight` |
| Network share hangs | Probe times out → `unavailable` → withheld; path checks never stat folders (snapshot is in memory). A tool call that itself canonicalises a path on the hung share can block its worker until the tool timeout (as today). | `test_folder_store.py::test_probe_timeout_marks_unavailable_and_withholds` |
| External volume unplugged | Paths under it grant nothing at once (P3-D2); within 5 s `missing` → withheld; replugged with the same volume UUID and inode → `ok` again. | `test_folder_store.py::test_missing_folder_reactivates_on_same_identity` |
| Another disk mounted with the same name | Volume UUID differs → `moved`; owner must re-add. | `test_folder_store.py::test_identity_change_marks_moved_and_withholds` |
| Folder renamed, new folder created at the old path | `moved` (inode differs) → withheld. | same as above |
| Read-only folder deleted or mounted over inside a read-and-change folder | Withheld → its subtree is denied, never inherited from the outer folder. | `test_roots_snapshot.py::test_withheld_entry_denies_subtree_under_active_parent` |
| Monitor task raises | Logged; next tick retries; snapshot unchanged. | `test_folders_ipc.py::test_monitor_survives_recheck_exception` |
| Backend restart | Store reloaded; generation restarts at 1; app sessions were ended on disconnect (shell-protocol §4). | `test_folder_store.py::test_reopen_after_commit_sees_new_version` |
| Old app, new backend | No folder UI; capability absent → old-app carve-out fallback; `shell.end` extra keys ignored. | `test_shell_sandbox_scope.py::test_old_app_fallback_drops_roots_containing_carve_outs` |
| New app, old backend | `folders.list` absent → existing unavailable states; capability ignored. | Swift `foldersUnavailableWithoutFeature` |
| Seeding audit fails | Empty in memory, nothing written, marker unset; next start decides again. | `test_folder_store.py::test_seed_audit_failure_fails_closed` |

---

## 7. Wire contract

All methods are JSON-RPC requests over the authenticated socket. Results are
`ResultMessage.create(id, json.dumps(payload))`; the payload below is the decoded
`result.content`. Errors use `ErrorMessage.create(id, code, message, data={"reason": …})`
(D-24). These examples go into `docs/redesign-protocol.md` §Folders.

### 7.1 `folders.list`

Params: none (unknown keys ignored). Result: the listing.

| Field | Type | Meaning |
|---|---|---|
| `version` | int ≥ 0 | Store version; `0` when `store_state` is `damaged`. |
| `store_state` | `"ok"` \| `"damaged"` | `damaged`: no folder is usable until one is added. |
| `folders` | [Folder] | Sorted by `path`. |
| `blocked` | [{`path`, `display_path`}] | The always-blocked set (P0). Display and early feedback only. |
| `ceiling` | [{`path`, `display_path`, `exists`}] \| null | The `AI_AGENT_ALLOWED_ROOTS` ceiling, or `null` when unset. |
| `max_folders` | int | `64`. |

Folder:

| Field | Type | Meaning |
|---|---|---|
| `path` | string | Canonical absolute path. The identity used by `set_mode` and `remove`. |
| `display_path` | string | `~/…` under home; controls and format characters escaped `\uXXXX`. |
| `mode` | `"readOnly"` \| `"readWrite"` | |
| `source` | `"owner"` \| `"migrated"` \| `"env"` | |
| `added_at_ms`, `updated_at_ms` | int | Unix epoch ms. |
| `status` | `"ok"` \| `"missing"` \| `"moved"` \| `"unavailable"` \| `"outside_ceiling"` | Anything but `ok` grants nothing and blocks its subtree. |
| `volume` | `"internal"` \| `"external"` \| `"network"` \| `"unknown"` | |
| `limited_to` | [string] \| null | Display paths of the ceiling roots this folder is clipped to. |

<!-- example: folders.list.params -->
```json
{"jsonrpc": "2.0", "id": "req-41", "method": "folders.list", "params": {}}
```

<!-- example: folders.list.result -->
```json
{
  "version": 4,
  "store_state": "ok",
  "folders": [
    {"path": "/Users/me", "display_path": "~", "mode": "readOnly", "source": "migrated",
     "added_at_ms": 1761200000000, "updated_at_ms": 1761300000000, "status": "ok",
     "volume": "internal", "limited_to": null},
    {"path": "/Users/me/Downloads", "display_path": "~/Downloads", "mode": "readWrite",
     "source": "owner", "added_at_ms": 1761300000000, "updated_at_ms": 1761300000000,
     "status": "ok", "volume": "internal", "limited_to": null},
    {"path": "/Volumes/Photos/2026", "display_path": "/Volumes/Photos/2026", "mode": "readOnly",
     "source": "owner", "added_at_ms": 1761300500000, "updated_at_ms": 1761300500000,
     "status": "missing", "volume": "external", "limited_to": null}
  ],
  "blocked": [
    {"path": "/Users/me/.ssh", "display_path": "~/.ssh"},
    {"path": "/Users/me/Library", "display_path": "~/Library"}
  ],
  "ceiling": null,
  "max_folders": 64
}
```

<!-- example: folders.list.result.damaged -->
```json
{"version": 0, "store_state": "damaged", "folders": [],
 "blocked": [{"path": "/Users/me/Library", "display_path": "~/Library"}],
 "ceiling": null, "max_folders": 64}
```

### 7.2 `folders.add`

| Param | Type | Required | Meaning |
|---|---|---|---|
| `path` | string | yes | Absolute path of an existing folder, no symlink component (system aliases allowed), 1–1,024 UTF-8 bytes. |
| `mode` | `"readOnly"` \| `"readWrite"` | yes | |
| `owner_authenticated` | `true` | yes | Checked by `OwnerAuthVerifier` (D-01). |
| `expected_version` | int \| null | no | The `version` the window last loaded. |

Result: the listing. Adding an existing folder updates its mode and re-confirms its identity
(the fix for `missing`/`moved`); the same mode on an `ok` folder is a no-op.

<!-- example: folders.add.params -->
```json
{"jsonrpc": "2.0", "id": "req-42", "method": "folders.add",
 "params": {"path": "/Users/me/Documents/Taxes", "mode": "readOnly",
            "owner_authenticated": true, "expected_version": 4}}
```

<!-- example: error.invalid_params.folders_add_symlink -->
```json
{"jsonrpc": "2.0", "id": "req-43", "type": "error",
 "error": {"code": -32602,
           "message": "/Users/me/Downloads/Photos is a link to /Users/me. Add that folder instead.",
           "data": {"reason": "invalid_params", "resolved_path": "/Users/me"}}}
```

<!-- example: error.blocked_path.folders_add -->
```json
{"jsonrpc": "2.0", "id": "req-44", "type": "error",
 "error": {"code": -32600, "message": "~/Library is always blocked.",
           "data": {"reason": "blocked_path"}}}
```

Errors:

| Reason | When |
|---|---|
| `invalid_params` | Bad types; not absolute; `..`; control character; too long; a file, not a folder; a symlink (with `data.resolved_path`). |
| `not_found` | The path doesn't exist or couldn't be reached within 3 s. |
| `blocked_path` | `/`, `/System…`, `/Library…`, `/private/etc…`, `/private/var/db…`, `/dev…`, `/cores…`, exactly `/private`, `/private/var`, `/Volumes`, `/Users`; an ancestor of home; inside the always-blocked set; `readWrite` at or under a program folder (P3-D6). |
| `outside_ceiling` | `AI_AGENT_ALLOWED_ROOTS` is set and the path is not inside it. |
| `owner_auth_required` / `owner_auth_invalid` | The verifier refused. |
| `version_conflict` | `expected_version` is stale. |
| `cap` | 64 folders already. |
| `store_unavailable` | The audit record or the store write failed; nothing changed. |

Idempotent: repeating an add with the same path and mode returns the same listing.

### 7.3 `folders.set_mode`

| Param | Type | Required | Meaning |
|---|---|---|---|
| `path` | string | yes | A `path` exactly as `folders.list` returned it. |
| `mode` | `"readOnly"` \| `"readWrite"` | yes | |
| `owner_authenticated` | `true` | only for `readOnly` → `readWrite` | |
| `expected_version` | int \| null | no | |

<!-- example: folders.set_mode.params -->
```json
{"jsonrpc": "2.0", "id": "req-45", "method": "folders.set_mode",
 "params": {"path": "/Users/me/Downloads", "mode": "readOnly"}}
```

Errors: `invalid_params`, `not_found`, `blocked_path` (widening a program folder),
`owner_auth_required`, `owner_auth_invalid`, `version_conflict`, `store_unavailable` (a widening
whose audit or write failed, or a damaged store). Same mode → no-op. A narrowing
(`readWrite → readOnly`) whose audit or write failed still applies and returns the listing with
`"audit": "store_unavailable"` (A-6, P3-D25).

<!-- example: folders.set_mode.result -->
```json
{"version": 5, "store_state": "ok", "folders": [], "blocked": [], "ceiling": null,
 "max_folders": 64, "audit": "store_unavailable"}
```

### 7.4 `folders.remove`

| Param | Type | Required |
|---|---|---|
| `path` | string | yes |
| `expected_version` | int \| null | no |

<!-- example: folders.remove.params -->
```json
{"jsonrpc": "2.0", "id": "req-46", "method": "folders.remove",
 "params": {"path": "/Volumes/Photos/2026"}}
```

Errors: `invalid_params`, `not_found`, `version_conflict`, `store_unavailable` (damaged store
only). No owner auth. A removal whose audit or write failed still applies (A-6): the result is the
listing plus `"audit": "store_unavailable"`. Not idempotent: a second remove of the same path is
`not_found` (the app reloads either way). Results of `folders.add`, `folders.set_mode` and
`folders.remove` are listings, so their `<method>.result` examples (P0 naming rule) are listings
like `folders.list.result`; the WP3.6 doc adds `folders.add.result` and `folders.remove.result`.

### 7.5 Event `folders.changed` (broadcast)

`SystemMessage` lifecycle event through `broadcast_lifecycle`, carrying the global `seq`
(D-10). Sent after the reply to the requesting connection, once per committed change and once
per status recheck that changed the effective roots.

| Payload field | Type | Meaning |
|---|---|---|
| `version` | int | Store version after the change (unchanged for `status`). |
| `store_state` | `"ok"` \| `"damaged"` | |
| `cause` | `"add"` \| `"update"` \| `"set_mode"` \| `"remove"` \| `"recover"` \| `"status"` | |

<!-- example: event.folders.changed -->
```json
{"jsonrpc": "2.0", "id": "6f1c2d3e-4a5b-4c6d-8e7f-90a1b2c3d4e5", "type": "system",
 "system": {"event": "lifecycle", "domain": "folders", "action": "changed",
            "payload": {"version": 5, "store_state": "ok", "cause": "add"}, "seq": 118}}
```

### 7.6 Shell additions (`docs/shell-protocol.md`)

<!-- example: shell.run.read_only_paths -->
```json
{
  "run_id": "shell-1d2e3f40-5a6b-4c7d-8e9f-0a1b2c3d4e5f",
  "session_id": "session-7",
  "command": "touch notes.txt",
  "timeout_s": 120,
  "background": false,
  "extra_write_paths": [],
  "allow_network": false,
  "allow_open": false,
  "privileged": false,
  "privileged_argv": [],
  "git_argv": [],
  "env_overrides": {},
  "base_path": "/usr/bin:/bin:/usr/sbin:/sbin",
  "allowed_roots": ["/Users/me"],
  "read_only_paths": ["/Users/me/Documents"],
  "roots_generation": 9,
  "home": "/Users/me",
  "cwd": "/Users/me/proj"
}
```

<!-- example: shell.end.roots_narrowed -->
```json
{"session_id": "session-7", "roots_generation": 10, "reason": "roots_narrowed"}
```

### 7.7 Backward compatibility

- Old app + new backend: the app never calls `folders.*`; seeded folders reproduce today's
  roots; `read_only_paths`/`roots_generation` are never sent to it (no capability); extra
  `shell.end` keys are ignored by its handler.
- New app + old backend: `folders.list` is absent from `features`, so every folder surface
  shows today's unavailable state; the app's capability is ignored.
- The model sees no new tool, schema or argument (D-21).

---

## 8. Security analysis

| Threat | Mitigation | Test (file::name) |
|---|---|---|
| Case or Unicode variant bypasses the blocked set (`~/LIBRARY/Keychains`, NFD `~/.ssh`) | libc canonicalisation + folded deny comparisons | `tests/unit/test_path_canonical.py::test_blocked_match_is_case_and_normalization_insensitive` |
| Firmlink spelling `/System/Volumes/Data/Users/me/.ssh` | P0's `fold_path` strips the firmlink; allow side never matches it | `test_path_canonical.py::test_firmlink_spelling_never_allows_and_still_blocks` |
| `..` or a symlink escapes a read-and-change folder into a read-only one | Resolution before the decision; longest match | `tests/regression/test_readonly_roots.py::test_symlink_into_readonly_write_refused`, `test_path_canonical.py::test_dotdot_into_readonly_write_refused` |
| A read-only folder disappears or is mounted over and access falls back to the outer read-and-change folder | Withheld folders deny their subtree | `tests/unit/test_roots_snapshot.py::test_withheld_entry_denies_subtree_under_active_parent` |
| Path under an unplugged volume or deleted folder treated as inside | Root must be in the existing prefix | `test_roots_snapshot.py::test_root_must_be_in_existing_prefix` |
| Moving or trashing a parent drags a configured or blocked folder along | `protect_ancestors` | `test_readonly_roots.py::test_trash_folder_containing_configured_folder_refused` |
| A consumer keeps an old list after a removal | Snapshot per operation; AST guard; propagation suite | `tests/regression/test_no_captured_roots.py::*`, `tests/unit/test_roots_provider_propagation.py::*` |
| Shell keeps writing into a removed folder | `restart_all` + `shell.end`; generation checks on both sides | `test_shell_session_client.py::test_narrowing_restarts_all_sessions_and_aborts_runs`, Swift `runOlderThanEndGenerationIsRefused` |
| Shell writes into a read-only folder nested in a writable one | Outside-write classification (high, Touch ID) + SBPL `require-not` | `test_shell_classifier.py::test_write_into_read_only_carve_out_is_outside_write`, Swift `carveOutDeniesWriteButRootAllows` |
| Old app can't apply carve-outs | Fallback drops write roots containing carve-outs | `test_shell_sandbox_scope.py::test_old_app_fallback_drops_roots_containing_carve_outs` |
| Planting a program in a newly writable PATH folder | Base PATH recomputed per generation; `readWrite` refused on program folders | `test_shell_sandbox_scope.py::test_base_path_recomputed_when_write_roots_change`, `test_folders_ipc.py::test_add_readwrite_refused_in_program_folders` |
| Computer-use command runs under a stale sandbox | Per-act sandbox, pre-check, restart notice, stop on narrowing | `test_cu_live_session.py::test_cu_precheck_refuses_on_generation_change`, `::test_narrowing_stops_session_with_shell_in_flight` |
| Model tricks the owner into granting more than they see (symlinked "subfolder") | Symlinks refused with the real path | `test_folders_ipc.py::test_add_refuses_symlink_with_resolved_path` |
| Bidi/zero-width folder names spoof the Touch ID text or the list | `display_path` escaping; control chars refused | `test_folders_ipc.py::test_display_path_escapes_format_characters` |
| Local process adds a folder without the owner | `OwnerAuthVerifier` on add/widen; authenticated socket | `test_folders_ipc.py::test_add_requires_owner_auth`, `::test_owner_auth_must_be_json_true`, `::test_verifier_refusal_wins_over_asserted_true` |
| Model calls `folders.*` | UI-only handlers, no schema or routing | `tests/regression/test_ui_only_methods_unreachable.py::test_folders_methods_unreachable` |
| Tampered or deleted store re-grants home | Sealed, fail closed, seed marker | `test_folder_store.py::test_tampered_store_is_damaged_and_grants_nothing`, `::test_missing_after_seed_is_damaged_not_reseeded` |
| Env ceiling bypassed by stored folders | Ceiling clipping at snapshot build and at add | `test_folders_ipc.py::test_add_outside_ceiling_refused`, `test_folder_store.py::test_ceiling_clips_and_marks_outside` |
| The cloud-drive carve-out (A-3) opens more of `~/Library` than the owner added | Exactly two shapes; only owner-sourced, active folders lift; only `liftable` entries are skipped; lifted keys must be read roots | `test_folders_ipc.py::test_other_library_paths_still_refused`, `test_roots_snapshot.py::test_withheld_or_seeded_cloud_root_lifts_nothing`, `::test_non_liftable_entry_inside_cloud_root_still_blocks`, P0 `test_blocked_set.py::test_lifted_key_must_sit_inside_liftable_entry` |
| A failed audit or write keeps access wider than the owner asked (A-6) | Narrowing applies in memory; a failed write moves the store aside so the next start is `damaged` | `test_folders_ipc.py::test_audit_failure_still_applies_narrowing`, `::test_narrowing_write_failure_applies_in_memory_and_next_start_is_damaged` |
| Same-named external disk inherits a grant | Volume UUID + inode identity | `test_folder_store.py::test_identity_change_marks_moved_and_withholds` |
| Scanner reads heads of blocked files before filtering | Prune and skip before `_read_head` | `tests/unit/test_files_scan_safety.py::test_scan_never_reads_blocked_or_withheld_files` |
| Audit leaks folder names | SHA-256 and length only | `test_folders_ipc.py::test_audit_records_hash_not_path` |
| A security-scoped bookmark smuggled as authority | Path is re-validated independently; unknown keys ignored | `test_folders_ipc.py::test_bookmark_param_grants_nothing` |

**Residuals (documented, accepted):** (1) one file operation whose check passed just before a
removal completes; (2) a scan that started before a removal may read file heads in that folder
for at most its 2 s deadline (nothing from it is returned); (3) an old app (no capability) can
start a command sent at the instant of a narrowing until the following `shell.end` kills it;
(4) hard links the owner made earlier between a read-and-change and a read-only folder are
writable through the read-and-change name (the agent cannot create new ones: the sandbox denies
`ln` from a carve-out, verified); (5) downgrading to a pre-P3 backend restores env/home roots
(§11); (6) a Read and Change cloud-drive folder (A-3) is writable by the files tool, but the
app's shell profile keeps `~/Library` in `defaultDeniedWrites`, so shell commands can't write
there (fail closed; this plan doesn't change the profile).

**What the UI must NOT do**

- Persist folders, modes or the blocked list (UserDefaults, files, Keychain) (C4).
- Send a security-scoped bookmark, or treat one as a grant (C10, P3-D17).
- Send `owner_authenticated: true` except right after Touch ID or the password succeeded for
  that exact add or widening; ask for Touch ID for a removal or a narrowing.
- Treat `PermissionStore.isBlocked` as enforcement; skip the backend because it said "not
  blocked".
- Show a list it didn't just load after `version_conflict` or `folders.changed`.
- Show the path the owner picked as the granted one; after `folders.add` it shows the backend's
  `display_path`.

**What the model can and cannot reach**

- It cannot call `folders.*`, see the store, or write `~/Library` (blocked for files, denied for
  the shell).
- It cannot make a removed, missing or read-only folder writable through files, the shell or
  computer use.
- It can rename things inside read-and-change folders, which can only make a configured folder
  `missing`/`moved` (less access, never more).
- It sees display paths of the owner's outermost folders in "outside" errors (as today, capped
  at 10).

---

## 9. Work packages

Order: WP3.1 → WP3.2 → WP3.3 → WP3.4 → WP3.5 → WP3.6 → WP3.8. WP3.7 (Swift sandbox) has no
backend dependency (old backends never send the new fields), so it may land any time, and must
land before WP3.6 ships to owners. Nothing is advertised to the
app before WP3.6, so WP3.1–WP3.5 change no app-visible behaviour except the blocked set P0
already enforces.

### WP3.1 · Canonical paths and the snapshot contract (M, depends on P0)

**Files.**
- Create `agent_host/memory/folder_paths.py` (§6.3.1).
- Extend `agent_host/contracts/ports/roots.py` (§6.1).
- Create `agent_host/contracts/types/shell_sandbox.py`.
- Modify `agent_host/adapters/tools/_path_security.py`: add `normalize_user_path(…, roots=…,
  access=…)` (§6.3.2). Keep the old `allowed_roots=` signature for this WP only, as a wrapper
  that builds `RootsSnapshot(0, roots, roots, blocked, ())` from the list (every root
  `readWrite`; `blocked` is P0's injected `BlockedSet` or `default_blocked_set()`), so all
  callers keep working. WP3.3 deletes it.
- Create `tests/unit/test_path_canonical.py`, `tests/unit/test_roots_snapshot.py`.

**Steps.** Write the tests first. Implement `is_under`, `is_under_folded` (on P0's `fold_path`),
`RootsSnapshot` and its methods (with `blocked: BlockedSet`), `write_narrowed`, `canonical_path`
with libc `realpath`, `display_path`, `cloud_drive_root`, `probe_identity`. Implement the new
`normalize_user_path` (its blocked refusal is P0's `blocked_failure`).

**Tests** (each: Given / When / Then).
- `test_path_canonical.py::test_case_variant_resolves_to_on_disk_spelling` — folder `Data` /
  canonicalise `DATA/x` / path is `…/Data/x`.
- `::test_nfd_and_nfc_resolve_to_on_disk_spelling` — `café` created NFC / canonicalise its NFD
  spelling / result equals the NFC path.
- `::test_var_tmp_etc_aliases_resolve_to_private` — `/var/folders/…`, `/tmp/x` / canonicalise /
  `/private/var/folders/…`, `/private/tmp/x`.
- `::test_non_existing_tail_keeps_given_components` — `root/a` exists, `root/a/b/c` doesn't /
  canonicalise / `existing_prefix == root/a`, `exists` false, tail kept.
- `::test_dangling_symlink_resolves_through_target` — dangling `root/l → /elsewhere/x` /
  canonicalise `root/l` / path under `/elsewhere`.
- `::test_rejects_nul_empty_and_overlong` — `""`, `"a\x00b"`, 1,025 bytes / canonicalise /
  `PathCanonError`.
- `::test_blocked_match_is_case_and_normalization_insensitive` — blocked `~/Library`, `~/.ssh` /
  decide `~/LIBRARY/Keychains/x` and an NFD-spelled variant / `blocked`.
- `::test_firmlink_spelling_never_allows_and_still_blocks` — home is a read root / decide
  `/System/Volumes/Data<home>/x` and `…/.ssh/id` / `outside` and `blocked`.
- `::test_dotdot_into_readonly_write_refused` — `rw` readWrite, `rw/ro` readOnly / normalise
  `rw/x/../ro/f` for write and for read / write refused `read_only`, read allowed.
- `::test_display_path_escapes_controls_and_format_chars` — a name with U+202E and U+0007 /
  `display_path` / both appear as `‮`, `\u0007`.
- `test_roots_snapshot.py::test_containment_is_component_wise` — root `/a/Downloads` / decide
  `/a/Downloadsx/f` / `outside`.
- `::test_longest_match_readonly_inside_readwrite_denies_write` — `~` rw, `~/Docs` ro / write
  `~/Docs/f` / `read_only`.
- `::test_longest_match_readwrite_inside_readonly_allows_write` — `~` ro, `~/Downloads` rw /
  write `~/Downloads/f` / allowed.
- `::test_withheld_entry_denies_subtree_under_active_parent` — `~` rw, `~/Docs` withheld / read
  or write `~/Docs/f` / `withheld`.
- `::test_root_must_be_in_existing_prefix` — root `/Volumes/USB/P` absent from disk / decide
  `/Volumes/USB/P/new` with `existing_prefix="/Volumes"` / `outside`.
- `::test_protected_inside_finds_roots_withheld_and_blocked` — roots and blocked under `~/a` /
  `protected_inside("~/a")` / returns one of them; `~/b` returns None.
- `::test_carve_outs_are_readonly_and_withheld_inside_write_roots` — rw `~`, ro `~/D`, withheld
  `~/E`, ro `/x` / `carve_outs()` / `("~/D", "~/E")`.
- `::test_write_narrowed_detects_removed_root_new_carve_out_and_blocked` — pairs of snapshots
  / `write_narrowed` / true for each narrowing, false for a pure widening.
- `::test_snapshot_rejects_malformed_tuples` — unsorted, relative, `write ⊄ read`,
  read ∩ withheld, a lifted key that is not a read root / construct / `ValueError`.
- `::test_lifted_cloud_root_allows_only_its_subtree` (A-3) — base set with `~/Library`, CloudDocs
  an owner `ok` read root and lifted / decide inside it ok; `~/Library/Keychains/x` `blocked`.
- `::test_withheld_or_seeded_cloud_root_lifts_nothing` — the same folder `missing`, or with
  `source: "migrated"` / decide inside it / `blocked`.
- `::test_non_liftable_entry_inside_cloud_root_still_blocks` — a memory root inside CloudDocs /
  decide inside the memory root / `blocked`.
- `test_path_canonical.py::test_cloud_drive_root_shapes` — exactly the two shapes per home,
  case- and NFD-insensitive; `~/Library/CloudStorage` alone is None.
- `::test_longest_match_property_against_oracle` — 2,000 cases from `random.Random(seed)`,
  seeds 1–4 (trees of 1–8 folders with random modes and statuses; paths with `..`, case and NFD
  variants) / `decide` / equals an independent brute-force oracle in the test.

**Acceptance.** `poetry run pytest tests/unit/test_path_canonical.py
tests/unit/test_roots_snapshot.py -q` passes; full suite, `ruff`, `mypy agent_host`,
`test_architecture_rules.py` green; counts reported against the baseline.

### WP3.2 · Sealed folder store, seeding, identity and ceiling (L, depends on WP3.1)

**Files.**
- Create `agent_host/contracts/ports/folder_store.py`.
- Create `agent_host/adapters/storage/folder_store.py` (`SealedFolderStore`, `AppMeta`).
- Modify `agent_host/memory/store.py`: `app_meta` table in `_init_db`; `app_meta_get`,
  `app_meta_set`.
- Modify `agent_host/config.py`: `allowed_roots_env`, `folders_seed_from_env`.
- Modify `agent_host/composition.py`: `mark_fresh_install`, `build_folder_access`.
- Modify `agent_host/main.py`: the two startup lines (`mark_fresh_install`,
  `build_folder_access`) in `run_server` and the CLI path; the store is built but no consumer
  reads it yet.
- Modify `.env.example`.
- Create `tests/unit/test_folder_store.py`.

**Steps.** Tamper and fail-closed tests first. Then the document parser, the seeding table, the
probe and status rules, snapshot build, `plan_*`, `commit`, `recheck`.

**Tests** (`tests/unit/test_folder_store.py`; probes are injected fakes unless named "real";
each: Given / When / Then):
- `test_fresh_install_starts_empty_and_sets_marker` — no `memory.db` before start / `open` /
  empty, version 1, marker set, intent file gone.
- `test_fresh_install_seed_from_env_opt_in` — fresh, `seed_from_env=True`, env roots / `open` /
  those roots `readWrite`, `source: "env"`.
- `test_existing_install_seeds_allowed_roots_readwrite_migrated` — `memory.db` pre-existed, no
  store / `open` / `[home]` `readWrite`, `source: "migrated"`, audit `folders_seeded`.
- `test_existing_install_with_env_seeds_env_roots_and_sets_ceiling` — env set / `open` / env
  roots seeded, `listing().ceiling` lists them.
- `test_seed_skips_missing_and_non_directory_roots` — seed list with a file and a missing path /
  `open` / only the folder seeded.
- `test_seed_resolves_symlinked_env_root` — env root is a link / `open` / its target is stored
  (today's `resolve()` behaviour).
- `test_missing_after_seed_is_damaged_not_reseeded` — marker set, store deleted / `open` /
  `damaged`, no roots, no file written.
- `test_crash_after_db_created_before_store_stays_fresh` — intent file and `memory.db` present,
  no store / `open` / fresh (empty), intent removed.
- `test_seed_audit_failure_fails_closed` — audit returns False / `open` on an existing install /
  no roots in memory, nothing written, marker unset.
- `test_tampered_store_is_damaged_and_grants_nothing` — one ciphertext byte flipped / `open` /
  `damaged`; `snapshot()` has no roots; files read refused.
- `test_wrong_key_or_aad_is_damaged` — store written with another key, then another AAD /
  `open` / `damaged`.
- `test_symlinked_store_file_is_damaged` — `folders.bin` is a symlink / `open` / `damaged`.
- `test_group_readable_store_file_is_damaged` — mode 0640 / `open` / `damaged`.
- `test_oversized_store_is_damaged` — 262,145 bytes / `open` / `damaged`.
- `test_unknown_schema_version_is_damaged` — valid ciphertext of `schema_version: 2` / `open` /
  `damaged`.
- `test_unknown_keys_are_damaged` — an extra key at top level, then in an entry / `open` /
  `damaged`.
- `test_duplicate_relative_or_unsorted_paths_are_damaged` — each case / `open` / `damaged`.
- `test_commit_crash_before_replace_keeps_old_document` — `os.replace` patched to raise /
  `commit` / `store_unavailable`; reopen shows the old version.
- `test_reopen_after_commit_sees_new_version` — a committed add / reopen / same listing, version.
- `test_identity_change_marks_moved_and_withholds` — folder replaced (new inode, or new volume
  UUID) / `recheck` / status `moved`, path in `withheld`, generation +1.
- `test_missing_folder_reactivates_on_same_identity` — probe says missing, then the same identity
  / two `recheck`s / `missing` then `ok`.
- `test_volume_dev_change_with_same_uuid_stays_ok` — `dev` differs, UUID and inode equal /
  `recheck` / `ok`.
- `test_probe_timeout_marks_unavailable_and_withholds` — probe blocks 2 s / `recheck` returns
  within 1.5 s / `unavailable`, withheld.
- `test_ceiling_clips_and_marks_outside` — stored `~` rw and `/x` ro, ceiling `~/W` / snapshot /
  read roots `(~/W)`, `~` has `limited_to`, `/x` is `outside_ceiling` and withheld.
- `test_damaged_store_recovered_by_add` — damaged store / `plan_add` + `commit` / `recover`,
  state `ok`, one folder.
- `test_status_change_bumps_generation_not_store_version` — a status flip / `recheck` /
  `snapshot().version` +1, `listing().version` unchanged.
- `test_real_probe_on_tmp_folder` — real `probe_identity` on `tmp_path` / probe / `ino > 1`,
  `volume` is one of the four values.

**Acceptance.** `poetry run pytest tests/unit/test_folder_store.py -q`; full suite green (the
store now exists on disk for `run_server` tests but nothing reads it); `ruff`, `mypy`.

### WP3.3 · Files tool, `input_paths` and the CLI on the provider (L, depends on WP3.2)

**Files.**
- Modify `agent_host/adapters/tools/files/plugin.py`, `changes.py`, `plan.py`,
  `operation_engine.py`, `find.py`, `scan.py` (§6.3.4).
- Modify `agent_host/adapters/tools/_path_security.py`: delete the `allowed_roots=` wrapper and
  `path_within_roots`.
- Delete `_path_within_root`/`_path_within_any_root` from `agent_host/adapters/tools/_helpers.py`.
- Modify `agent_host/core/handlers/infrastructure.py` (`roots_provider`, `input_paths`).
- Modify `agent_host/composition.py` (`_build_strict_tool_executor(roots=…)`; the `blocked=`
  kwarg P0 added goes away, the snapshot carries the set) and `main.py`
  (`_build_strict_tool_executor`, `InfrastructureHandlers`, CLI `FilesPlugin`, and
  `normalize_path_fn=normalize_user_path` without P0's `functools.partial(…, blocked=…)`).
- Modify P2's `files.undo` path check to `access="write"` on a fresh snapshot.
- Create `tests/support/roots.py`: `static_roots(*read_write: Path, read_only: Sequence[Path] =
  (), withheld: Sequence[Path] = (), blocked: BlockedSet | None = None) -> RootsProvider`
  (canonicalises with `canonical_path`; `blocked=None` uses P0's `default_blocked_set()`) and
  `MutableRoots` (a provider whose snapshot tests replace). P0's
  `tests/regression/test_always_blocked.py` fixture moves to `roots=static_roots(home,
  blocked=build_blocked_set(home=home, …))`; its assertions stay unchanged.
- Update every test that constructs a files class with `allowed_roots=` (`tests/conftest.py:194-196`
  and the `tests/unit/test_files_*.py` files) to `roots=static_roots(…)`. Keep
  `Config(allowed_roots=…)` and add `allowed_roots_env=True, folders_seed_from_env=True` in the
  `run_server` tests that need file access (`test_ipc_runtime.py`,
  `test_memory_session_history_rpc_regression.py`, `test_startup_reliability.py`,
  `test_tool_catalog.py`, `test_audit_guard.py`). The shell call sites move in WP3.4.
- Create `tests/regression/test_readonly_roots.py`; extend `test_files_read.py`,
  `test_files_changes.py`, `test_files_direct_changes.py`, `test_files_scan_safety.py`,
  `test_files_find.py`; create the files half of `tests/unit/test_roots_provider_propagation.py`.

**Steps.** Write `test_readonly_roots.py` and the traversal extensions first (they fail on the
wrapper because every wrapped root is read-and-change). Then migrate classes bottom-up: engine,
plan builder, changes, scanner, finder, plugin; then infrastructure and composition.

**Tests** (`R` = a readWrite folder, `O` = a readOnly folder; each: Given / When / Then).
- `test_readonly_roots.py::test_read_find_info_allowed_in_readonly_folder` — file in `O` /
  `read`, `find`, `info` / all succeed.
- `::test_propose_move_out_of_readonly_refused` — file in `O` / propose move to `R` / refused
  `read_only`.
- `::test_propose_delete_in_readonly_refused` — file in `O` / propose delete / refused.
- `::test_copy_from_readonly_into_readwrite_allowed` — file in `O` / propose copy to `R`, apply
  with approval / copy exists, source intact.
- `::test_copy_into_readonly_refused` — file in `R` / propose copy into `O` / refused.
- `::test_direct_create_rename_copy_in_readonly_refused` — targets in `O` / direct
  `create_folder`, `rename`, `copy` / each refused, nothing on disk changes.
- `::test_apply_after_folder_set_readonly_changes_nothing` — approved plan moving files in `R`,
  then `R` set readOnly / apply / `ValueError` "no longer allowed", every file in place.
- `::test_apply_after_folder_removed_changes_nothing` — same, with `R` removed / apply / nothing
  changed.
- `::test_inmemory_undo_into_readonly_refused` — direct rename in `R`, then `R` readOnly / undo /
  refused, file still renamed.
- `::test_files_undo_into_readonly_refused` — P2 `files.undo` record in `R`, then `R` readOnly /
  undo / `cantUndo` with reason `outside_roots`.
- `::test_trash_folder_containing_configured_folder_refused` — `R/sub` is `O` / propose delete
  of `R/sub`'s parent folder / refused (ancestor message).
- `::test_symlink_into_readonly_write_refused` — folder link `R/l → O` / direct `create_folder
  R/l/new` and copy `R/a` to `R/l/a` / both refused `read_only`; renaming the link `R/l` itself
  (a symlink-path op inside `R`) works.
- `::test_withheld_folder_refuses_read_and_write` — `O` status `missing` inside `R` / read and
  write under `O` / `withheld`.
- `::test_no_folders_message_names_settings` — empty store / read / message is
  `NO_FOLDERS_TEXT`.
- `test_roots_provider_propagation.py::test_removed_folder_refuses_next_read_without_restart`
  — mutable provider with `R` / read, remove `R`, read / ok then refused.
- `::test_added_folder_readable_without_restart` — empty provider / read, add `R`, read /
  refused then ok.
- `::test_mid_apply_removal_stops_later_ops` — 3-op plan, a hook removes `R` after op 1 / apply /
  op 1 done, ops 2–3 failed with the refusal.
- `::test_input_paths_checked_against_current_snapshot` — prompt with `input_paths=[R/f]`, `R`
  removed first / `handle_prompt` / invalid_request naming the path.
- `::test_find_drops_hits_from_folder_removed_during_scan` — scanner fake that removes `R`
  mid-scan / `find` / no hit under `R`.
- `test_files_read.py::test_read_case_variant_of_blocked_path_refused` — home is `R` / read
  `~/.SSH/config` / refused `blocked`.
- `test_files_read.py::test_read_nfd_variant_of_blocked_path_refused` — blocked dir with an
  accented name / read its NFD spelling / refused.
- `test_files_changes.py::test_destination_under_unmounted_root_refused` — root path deleted /
  propose copy into it / refused, nothing created.
- `test_files_changes.py::test_trash_on_other_device_uses_root_trash_first` — `st_dev` patched
  to differ / delete / item lands in `R/.ai-agent-trash`.
- `test_files_scan_safety.py::test_scan_never_reads_blocked_or_withheld_files` — counting
  `read_head`, files under `~/.ssh` and a withheld folder / `find` with `include_hidden` / count
  is 0 for them.
- `test_files_find.py::test_nested_read_roots_walked_once` — `~` and `~/Downloads` both read
  roots / `find` / each file visited once (counting `lstat`).
- `tests/unit/test_cli_folders.py::test_cli_one_shot_uses_folder_store` — env includes `/x`,
  store doesn't / CLI `FilesPlugin` reads `/x/f` / refused.

**Acceptance.** The listed tests pass; full suite green with no new skips; `grep -rn
"allowed_roots" agent_host/adapters/tools/files agent_host/core` prints nothing.

### WP3.4 · Shell and computer-use shell on the provider (L, depends on WP3.3)

**Files.**
- Create `agent_host/adapters/tools/shell/sandbox_scope.py`.
- Modify `shell/program_paths.py`, `classifier.py`, `computer_use.py`, `session_client.py`,
  `plugin.py`, `ipc_handlers.py` (§6.3.5).
- Modify `agent_host/contracts/types/computer_shell.py`, `agent_host/computer_use/live_ipc.py`,
  `agent_host/computer_use/live_session.py` (§6.3.6).
- Modify `agent_host/core/handlers/infrastructure.py` (`run_computer_session`,
  `on_folders_changed`), `agent_host/composition.py` (`register_shell`), `main.py`
  (`register_shell(roots=…)`, event subscription).
- Modify `docs/shell-protocol.md` §1, §2.1, §2.3, §7 and its examples;
  `docs/computer-use-live-protocol.md` §2 table and §4; keep their doc tests green.
- Create `tests/unit/test_shell_sandbox_scope.py`; extend `test_shell_session_client.py`,
  `test_shell_tool.py`, `test_shell_classifier.py`, `test_shell_computer_use.py`,
  `test_cu_live_session.py`, `test_shell_ipc_handlers.py`.

**Steps.** Security tests first (carve-out classification, narrowing restart, generation
checks). Then factory, classifier and PATH helpers, client, plugin, computer use, composition,
docs.

**Tests** (each: Given / When / Then).
- `test_shell_classifier.py::test_write_into_read_only_carve_out_is_outside_write` — `~` rw,
  `~/Docs` carve-out / classify `touch ~/Docs/a` / `~/Docs/a` in `outside_writes`; the plan is
  high risk, `requires_owner_auth`, `offers_always` false.
- `test_shell_classifier.py::test_write_into_readwrite_inside_carve_out_is_inside` —
  `~/Docs/Shared` rw inside the carve-out / classify `touch ~/Docs/Shared/a` / no outside write.
- `test_shell_sandbox_scope.py::test_read_only_paths_sent_only_with_capability` — snapshot with a
  carve-out / `for_snapshot(supported=True|False)` / `read_only_paths` set only when True.
- `::test_old_app_fallback_drops_roots_containing_carve_outs` — `~` rw, `~/D` ro, `~/D/S` rw /
  unsupported / `write_roots == ("~/D/S",)`.
- `::test_base_path_recomputed_when_write_roots_change` — owner PATH has `~/bin`, then `~` turns
  rw / `for_snapshot` per generation / `~/bin` present, then absent.
- `::test_is_writable_carve_out_compares_exactly_roots_folded` — a case-variant spelling of a
  carve-out / `is_writable` / True (flagged; the safe direction).
- `test_shell_tool.py::test_classify_and_payload_share_one_generation` — capability on / a run /
  the classifier's roots equal the payload's `allowed_roots`, `roots_generation` equals the
  sandbox's.
- `test_shell_tool.py::test_generation_change_before_send_refuses_run` — the provider changes
  during the approval wait / the run / `refused` = `ROOTS_CHANGED_TEXT`, audit decision
  `roots_changed`, no `shell.run` sent.
- `test_shell_tool.py::test_shell_wired_with_no_write_roots` — empty write roots / `ls` and
  `touch ~/x` / `ls` runs card-free; `touch` is an outside write.
- `test_shell_tool.py::test_payload_has_roots_generation_with_capability` — capability on and
  off / a run / key present only when on.
- `test_shell_session_client.py::test_narrowing_restarts_all_sessions_and_aborts_runs` — two
  sessions, one waiting run / `restart_all(7)` / `shell.end{roots_generation: 7}` sent to both;
  the run ends with `RUN_STOPPED_ROOTS_TEXT`.
- `test_shell_session_client.py::test_next_command_after_narrowing_refused_once` — after
  `restart_all` / two `sync_sandbox` calls / first returns `SHELL_RESTARTED_TEXT` with
  `cwd=home`, second None.
- `test_shell_session_client.py::test_widening_is_lazy_and_keeps_cwd_inside_new_roots` — cwd
  `~/proj` inside old and new roots / `sync_sandbox` with a wider sandbox / None, cwd kept, path
  = new base PATH, jobs marked ended.
- `test_shell_session_client.py::test_sandbox_change_with_cwd_outside_refuses_and_resets_home` —
  cwd under a removed root / `sync_sandbox` / `SHELL_RESTARTED_TEXT`, `cwd == home`.
- `test_shell_ipc_handlers.py::test_folders_changed_narrowed_calls_restart_all` — event with
  `narrowed: true` and `false` / `on_folders_changed` / `restart_all` called once, for true only.
- `test_shell_computer_use.py::test_assess_uses_sandbox_carve_outs` — sandbox with a carve-out /
  `assess_for_computer_use("touch ~/Docs/a")` / rights list `~/Docs/a` in `extra_write_paths`.
- `test_cu_live_session.py::test_cu_act_shell_payload_read_per_act` — two `run_shell` acts with
  a provider change between / acts sent / each carries its own sandbox.
- `test_cu_live_session.py::test_cu_precheck_refuses_on_generation_change` — approved
  `run_shell`, generation bumped before `_precheck` / step / no act sent, history note
  `CU_ROOTS_CHANGED_TEXT`.
- `test_cu_live_session.py::test_cu_first_run_after_change_refused_with_restart_notice` — one
  run done, generation bumped / next `run_shell` / refused with `CU_SHELL_RESTARTED_TEXT`,
  `_shell_cwd == home`.
- `test_cu_live_session.py::test_narrowing_stops_session_with_shell_in_flight` — a `run_shell`
  act pending / infra `on_folders_changed(narrowed=True)` / session aborted with
  `CU_ROOTS_STOP_TEXT` and stopped; with no act in flight nothing happens.

**Acceptance.** Listed tests, the shell and computer-use doc tests, the full suite, `ruff`,
`mypy` and architecture tests pass. `grep -rn "allowed_roots" agent_host` prints only
`config.py`, `composition.py` (inside `build_folder_access`), `contracts/types/shell_sandbox.py`
(the wire key in `payload()`), the `classify` parameter in `shell/classifier.py`, and
docstrings.

### WP3.5 · No-capture guard and the propagation suite (S, depends on WP3.4)

**Files.**
- Create `tests/regression/test_no_captured_roots.py`.
- Complete `tests/unit/test_roots_provider_propagation.py` with a composition-level test.

**The AST guard** parses every `agent_host/**/*.py` and fails on:
1. An `Attribute` load of `.allowed_roots` outside `agent_host/config.py` and the function
   `build_folder_access` in `agent_host/composition.py`.
2. An attribute assignment target (`self.<name>`, `cls.<name>`, `<obj>.<name>`, plain or
   annotated) whose name matches `(?i)(^|_)roots$|^_?base_path$` (so `roots`, `_roots`,
   `allowed_roots`, `_allowed_roots`, `base_path`; not `memory_root`) outside
   `agent_host/config.py`, `agent_host/adapters/storage/folder_store.py` and
   `agent_host/contracts/`.
3. An assignment of a call to `.snapshot()` or `.for_snapshot(...)` to any attribute
   (`self.x = provider.snapshot()`) outside `folder_store.py`.
4. A class-body annotated field whose name matches the rule-2 pattern outside
   `agent_host/config.py` and `agent_host/contracts/`.
5. A module-level assignment to a name matching the rule-2 pattern.

**Tests** (each: Given / When / Then).
- `test_no_captured_roots.py::test_no_allowed_roots_reads_outside_config_and_seeding` — the
  tree / rule 1 / no finding.
- `::test_no_roots_attributes_assigned_outside_provider` — the tree / rule 2 / no finding.
- `::test_no_snapshot_stored_on_attributes` — the tree / rule 3 / no finding.
- `::test_no_class_level_roots_fields_outside_contracts` — the tree / rule 4 / no finding.
- `::test_no_module_level_roots` — the tree / rule 5 / no finding.
- `::test_guard_catches_planted_captures` — five synthetic sources, one per rule / the checker /
  exactly five findings, one per rule.
- `test_roots_provider_propagation.py::test_full_composition_follows_one_provider` — build the
  real composition with a `MutableRoots`; replace the snapshot (remove a folder, set one
  read-only); then files read/propose/apply, `input_paths`, the next `shell.run` payload and the
  computer-use `act.shell` payload all reflect it without restart.

**Acceptance.** `poetry run pytest tests/regression/test_no_captured_roots.py
tests/unit/test_roots_provider_propagation.py -q` passes; deleting the
`self._roots_provider.snapshot()` call in any consumer makes the propagation test fail.

### WP3.6 · `folders.*` IPC, broadcast and monitor — the feature goes live (M, depends on WP3.5)

**Files.**
- Create `agent_host/core/use_cases/manage_folders.py`.
- Modify `agent_host/composition.py` (`register_folders`) and `main.py` (registration, monitor
  start/stop).
- Modify `docs/redesign-protocol.md` (§Folders with the §7 examples, named per P0's rule:
  `<method>.params` / `<method>.result`, `event.folders.changed`).
- Modify `tests/regression/test_ui_only_methods_unreachable.py` (`folders.list`, `folders.add`,
  `folders.set_mode`, `folders.remove` in `UI_ONLY_METHODS`).
- Modify `CLAUDE.md` Security Invariants: "Path sandboxing via `allowed_roots`" becomes "Path
  sandboxing via the owner's folder list (`RootsProvider` snapshot per operation: Read Only /
  Read and Change, the always-blocked set, the `AI_AGENT_ALLOWED_ROOTS` ceiling)".
- Create `tests/unit/test_folders_ipc.py`.

**Steps.** Auth-matrix and refusal tests first. Then the use case, composition, docs.

**Tests** (`tests/unit/test_folders_ipc.py`: real `SealedFolderStore` on `tmp_path` with a test
key, the real `AssertedOwnerAuth`, fake client and bridge, recording audit; each: Given / When /
Then):
- `test_add_requires_owner_auth` — no `owner_authenticated` / `folders.add` /
  `owner_auth_required`, store unchanged, no audit.
- `test_add_with_owner_auth_ok` — `owner_authenticated: true` / add `tmp/A` readOnly / listing
  has it; reply then broadcast.
- `test_owner_auth_must_be_json_true` — `1`, `"true"`, `"yes"` / add / `owner_auth_required`.
- `test_verifier_refusal_wins_over_asserted_true` — verifier stub that refuses with
  `owner_auth_invalid` / add with `true` / `owner_auth_invalid`.
- `test_set_mode_widening_requires_auth` — `A` readOnly / set `readWrite` without auth /
  `owner_auth_required`; with auth / ok.
- `test_set_mode_narrowing_instant` — `A` readWrite / set `readOnly` without auth / ok.
- `test_remove_instant` — `A` listed / remove without auth / ok, gone.
- `test_add_refuses_root_system_library_private_etc_var_db` — `/`, `/System/Library`,
  `/Library/Fonts`, `/private/etc`, `/private/var/db/x` / add / `blocked_path` each.
- `test_add_refuses_exact_private_volumes_users` — `/private`, `/private/var`, `/Volumes`,
  `/Users` / add / `blocked_path`.
- `test_add_refuses_home_ancestors` — fake home `/T/Users/me` with `/T/Users` / add `/T/Users` /
  `blocked_path`.
- `test_add_refuses_blocked_paths_and_descendants` — `~/Library`, `~/Library/Mobile Documents`,
  `~/.ssh` / add / `blocked_path`.
- `test_add_allows_private_tmp_and_var_folders` — `tmp_path` under `/private/var/folders` / add /
  ok.
- `test_add_refuses_symlink_with_resolved_path` — link `R/Photos → home` / add `R/Photos` /
  `invalid_params`, `data.resolved_path == home`.
- `test_add_refuses_file_and_missing` — a file; a missing path / add / `invalid_params`;
  `not_found`.
- `test_add_readwrite_refused_in_program_folders` — `/usr/local/x`, a dir on PATH / add
  readWrite / `blocked_path`; readOnly / ok.
- `test_add_outside_ceiling_refused` — ceiling `tmp/W` / add `tmp/X` / `outside_ceiling`.
- `test_add_cap_64` — 64 folders / add a 65th / `cap`.
- `test_add_refuses_control_characters` — path with `\n` / add / `invalid_params`.
- `test_display_path_escapes_format_characters` — folder named with U+202E / add / the
  listing's `display_path` shows `‮`.
- `test_bookmark_param_grants_nothing` — `{path: <blocked>, bookmark: "…"}` / add /
  `blocked_path` (the extra key changes nothing).
- `test_home_readonly_downloads_readwrite_longest_match` — add `~` readOnly and `~/Downloads`
  readWrite / files `create_folder` in each / refused in `~`, ok in `~/Downloads`.
- `test_add_existing_path_reconfirms_moved_folder` — `A` status `moved` / add `A` with auth /
  status `ok`, identity refreshed, `cause: "update"`.
- `test_case_and_nfd_variants_add_the_same_entry` — `A` listed / add its upper-case and NFD
  spellings / one entry, no-op.
- `test_two_windows_serialised_and_stale_version_refused` — two concurrent adds; then a set_mode
  with the old `expected_version` / both adds succeed in turn; the stale one is
  `version_conflict`.
- `test_disconnect_mid_commit_still_commits_and_broadcasts` — the client task cancelled during
  `commit` / await / store has the change; other clients got `folders.changed`.
- `test_broadcast_folders_changed_with_seq` — two changes / broadcasts / `seq` strictly
  increasing, payload `{version, store_state, cause}`.
- `test_event_bus_published_before_reply` — recording bus and client / remove a readWrite folder /
  `folders.changed` event (`narrowed: true`) recorded before the reply bytes.
- `test_audit_before_ack` — recording audit and client / add / the audit record precedes the
  reply.
- `test_audit_failure_refuses_widening` — audit returns False / add / `store_unavailable`;
  listing unchanged.
- `test_audit_failure_still_applies_narrowing` (A-6) — audit returns False / remove and
  set_mode readOnly / both applied and saved, snapshot narrowed, reply has `audit:
  "store_unavailable"`, `folders.changed` broadcast.
- `test_audit_records_hash_not_path` — add / audit record / contains `path_sha256` and
  `path_chars`, no substring of the path.
- `test_store_write_failure_refuses_widening_and_keeps_snapshot` — `SealedDocument.save` raises
  / add / `store_unavailable`; `snapshot()` unchanged; `folders_change_failed` audited.
- `test_narrowing_write_failure_applies_in_memory_and_next_start_is_damaged` (A-6) —
  `SealedDocument.save` raises / remove / reply has the listing and `audit:
  "store_unavailable"`, `snapshot()` no longer has the folder, `folders.bin.damaged-*` exists;
  reopen → `damaged`, no roots.
- `test_add_icloud_drive_root_lifts_only_its_subtree` (A-3) — fake home with
  `Library/Mobile Documents/com~apple~CloudDocs/a.txt` / add the CloudDocs folder readOnly with
  auth / ok; files read of `a.txt` ok; `~/Library/Mobile Documents/x` and
  `~/Library/Keychains/x` still `blocked`.
- `test_add_cloudstorage_provider_root` (A-3) — `~/Library/CloudStorage/Dropbox` readWrite with
  auth / ok; `create_folder` inside it ok.
- `test_cloud_shapes_need_owner_auth` — no claim / add CloudDocs / `owner_auth_required`.
- `test_other_library_paths_still_refused` — `~/Library/CloudStorage`, `~/Library/Mobile
  Documents`, `~/Library/CloudStorage/Dropbox/sub` (root not added), `~/Library/Application
  Support` / add / `blocked_path` each.
- `test_subfolder_of_added_cloud_root_follows_normal_rules` — CloudDocs added / add
  `CloudDocs/Work` readOnly / ok.
- `test_removed_cloud_root_blocks_again` — CloudDocs added then removed / read inside it /
  `blocked`.
- `test_damaged_lists_no_folders_and_state_damaged` — damaged store / list / `version: 0`,
  `store_state: "damaged"`, `folders: []`.
- `test_set_mode_remove_on_damaged_store_unavailable` — damaged / set_mode, remove /
  `store_unavailable`.
- `test_add_with_auth_recovers_damaged_store` — damaged / add with auth / `cause: "recover"`,
  state `ok`.
- `test_list_rechecks_and_broadcasts_status_change` — a folder deleted on disk / `folders.list` /
  its status `missing`; one `folders.changed` with `cause: "status"`.
- `test_monitor_survives_recheck_exception` — `recheck` raises once / two monitor ticks / second
  tick runs; no crash.
- `tests/regression/test_ui_only_methods_unreachable.py::test_folders_methods_unreachable` —
  the four methods / model declarations, schema ids, `tool_parser` / none names them; parser
  rejects them.

**Acceptance.** Listed tests and `tests/unit/test_redesign_protocol_doc.py` pass; `auth.hello`
`features` contains the four methods (`tests/unit/test_ipc_runtime.py::
test_hello_advertises_folders_methods`); full suite, `ruff`, `mypy`, architecture tests green;
`main.py` < 1,500 lines.

### WP3.7 · Swift: shell sandbox carve-outs and roots generation (M, no backend dependency; ships before WP3.6 reaches owners)

**Files.**
- Modify `ui/AIAgentUI/Services/Shell/ShellWire.swift`: `ShellCapabilities.readOnlyPaths =
  "shell.read_only_paths"` added to `current()`; `runFields` gains `read_only_paths`,
  `roots_generation`.
- Modify `ui/AIAgentUI/Services/Shell/ShellIPCHandler.swift`: `ShellRunPayload` gains
  `readOnlyPaths: [String]` (absolute, else refuse "invalid read_only_paths") and
  `rootsGeneration: Int?` (non-negative Int, else refuse); `SessionConfig` gains
  `readOnlyPaths`; `productionSession` passes them; `minimumRootsGeneration: Int` (reset when
  the connection epoch changes) raised by `shell.end`'s `roots_generation`; a `shell.run` with a
  lower `roots_generation` is refused with "The shell's folder access changed after this command
  was sent, so nothing was run. Run it again."
- Modify `ui/AIAgentUI/Services/Shell/ShellSession.swift`: `init(sessionId:allowedRoots:
  readOnlyPaths:home:path:)`; profile built with them.
- Modify `ui/AIAgentUI/Services/Shell/SandboxProfile.swift`: `make(writeRoots:readOnlyPaths:
  deniedWrites:…)`. For each write root R, its writable area is `(subpath R')` when no
  read-only path lies strictly inside R, else `(require-all (subpath R') (require-not (subpath
  S)) …)` with one `require-not` per spelling `S` of each read-only path inside R (the
  `spellings([canonicalPath, lexical])` rule `denyFilters` uses). The same `areas` feed
  `gitAllowRule`, so the `.git` allowlist never reopens a carve-out. `extraWritePaths`
  (owner-approved) keep their current order and can allow an exact path inside a carve-out.
- Modify `ui/AIAgentUI/Services/ComputerUse/Live/ComputerUseShell.swift`: `Sandbox` gains
  `readOnlyPaths` (optional `read_only_paths`, absolute) passed to `ShellSession`.
- Tests: create `ui/Tests/AIAgentUITests/ShellTests/ShellReadOnlyCarveOutTests.swift`; extend
  `ShellIPCHandlerTests.swift`, `ComputerUseTests/ComputerUseShellTests.swift`.

**Tests** (swift-testing; "real" runs `/usr/bin/sandbox-exec`; each: Given / When / Then):
- `carveOutDeniesWriteButRootAllows` (real) — root `R`, carve-out `R/ro` / `touch R/a`,
  `touch R/ro/b` / first succeeds, second fails EPERM.
- `nestedReadWriteInsideCarveOutAllowsWrite` (real) — `R/ro/rw` is also a write root /
  `touch R/ro/rw/c` / succeeds.
- `hardLinkFromCarveOutIsDenied` (real) — file `R/ro/secret` / `ln R/ro/secret R/h` / EPERM.
- `approvedExtraWritePathInsideCarveOutIsAllowed` (real) — `extraWritePaths = [R/ro/x]` /
  `touch R/ro/x`, `touch R/ro/y` / first succeeds, second fails.
- `gitAllowlistDoesNotReopenCarveOut` (real) — a repository under `R/ro` / write
  `.git/objects/aa` / EPERM.
- `payloadParsesReadOnlyPathsAndRejectsRelative` — `read_only_paths: ["rel"]` / parse / refused
  "invalid read_only_paths"; absolute list / parsed.
- `sessionRecreatedWhenReadOnlyPathsChange` — same roots, different `read_only_paths` / second
  run / session replaced, jobs reported ended.
- `runOlderThanEndGenerationIsRefused` — `shell.end{roots_generation: 5}` / `shell.run` with 4
  and with 5 / 4 refused with the generation text, 5 runs.
- `minimumGenerationResetsOnReconnect` — minimum 5, connection lost and back / run with 1 /
  runs.
- `capabilitiesIncludeReadOnlyPaths` — `ShellCapabilities.current()` / read / contains
  `shell.read_only_paths`.
- `computerUseSandboxParsesReadOnlyPaths` — `act.shell` with `read_only_paths` / `Sandbox.parse`
  / carries them; a relative entry → nil (no sandbox, the run is refused).

**Acceptance.** `swift build --package-path ui`, `swift test --package-path ui` (only the 8
known `AXElementMapTests` may fail, display asleep), `swift build -c release --package-path ui`.

### WP3.8 · Swift: folder IPC and the folder surfaces — removes the 11 R10 stubs (L, depends on WP3.6, WP3.7)

Detailed in §10. **Files**: `IPC/IPCClient.swift`, `IPC/MessageProtocol.swift`,
`Services/Permissions/PermissionBackend.swift`, `Services/Permissions/PermissionStore.swift`,
new `Services/Permissions/FolderAccessListing.swift`, new `State/FolderAccessFeed.swift`,
`State/AppState.swift` (`case "folders"`), `Views/Settings/FoldersPane.swift`,
`Views/Settings/SettingsWindowView.swift`, `Views/Settings/ToolPermissionsModel.swift`
(messages), `Views/Onboarding/OnboardingModel.swift`, `OnboardingView.swift`, `SetupRows.swift`,
`OnboardingServices.swift`, `Views/Composer/ComposerModel.swift`, `ComposerView.swift`,
`Views/MainInputAreaView.swift`, `Views/Shell/TerminalPanelView.swift`, `TerminalPanelModel.swift`,
`Views/Palette/PaletteLiveCatalog.swift` (comment), `Fixtures`/`RedesignFixtures` (InMemory
backend), `handoff/status/STUBS.md`.

**Steps.** Tests first: decoding, gating, auth flow, error mapping, isBlocked. Then IPC, backend,
store, feed, views. Remove each marker in the same commit that wires its path.

**Tests.** The Swift tests listed in §10.

**Acceptance.** Swift build/test/release as WP3.7; `everyRemainingStubIsBackendBlocked` green;
`grep -rn "STUB(" ui/AIAgentUI | grep -c R10` prints `0`; STUBS.md shows R10 = 0.

---

## 10. App integration (Swift)

**Markers removed:** the 11 in §1. Markers edited: `Views/Settings/SettingsWindowView.swift:28`
(now "no `rules.update` (BACKEND.md R3)"), `Views/Palette/PaletteLiveCatalog.swift:18` (drops
"/ R10").

**IPC (`ui/AIAgentUI/IPC/IPCClient.swift`, `MessageProtocol.swift`).**

```swift
struct IPCFolderList: Decodable, Equatable, Sendable {
    let version: Int
    let storeState: String                 // "ok" | "damaged"
    let folders: [IPCFolderEntry]
    let blocked: [IPCFolderPath]
    let ceiling: [IPCCeilingRoot]?
    let maxFolders: Int
    enum CodingKeys: String, CodingKey {
        case version, folders, blocked, ceiling
        case storeState = "store_state", maxFolders = "max_folders"
    }
}
struct IPCFolderEntry: Decodable, Equatable, Sendable {
    let path: String, displayPath: String, mode: FolderAccess.Mode, source: String
    let addedAtMs: Int64, updatedAtMs: Int64, status: String, volume: String
    let limitedTo: [String]?
    enum CodingKeys: String, CodingKey {
        case path, mode, source, status, volume
        case displayPath = "display_path", addedAtMs = "added_at_ms"
        case updatedAtMs = "updated_at_ms", limitedTo = "limited_to"
    }
}
struct IPCFolderPath: Decodable, Equatable, Sendable {
    let path: String, displayPath: String
    enum CodingKeys: String, CodingKey { case path; case displayPath = "display_path" }
}
struct IPCCeilingRoot: Decodable, Equatable, Sendable {
    let path: String, displayPath: String, exists: Bool
    enum CodingKeys: String, CodingKey { case path, exists; case displayPath = "display_path" }
}

@MainActor
protocol FolderAccessIPC: AnyObject {
    var supportsFolderAccess: Bool { get }          // backendFeatures.contains("folders.list")
    func foldersList() async throws -> IPCFolderList
    func foldersAdd(path: String, mode: FolderAccess.Mode, ownerAuthenticated: Bool,
                    expectedVersion: Int?) async throws -> IPCFolderList
    func foldersSetMode(path: String, mode: FolderAccess.Mode, ownerAuthenticated: Bool,
                        expectedVersion: Int?) async throws -> IPCFolderList
    func foldersRemove(path: String) async throws -> IPCFolderList
}
extension IPCClient: FolderAccessIPC {}
```

`owner_authenticated` is sent only when `ownerAuthenticated` is true, and only as the JSON
literal `true`. `expected_version` is sent only when non-nil. The params are built only by
`nonisolated static func IPCClient.foldersAddParams(path: String, mode: String,
expectedVersion: Int?) -> [String: AnyCodable]` and `foldersSetModeParams(path:mode:
expectedVersion:)` (`foldersRemove` needs no signature): P8 WP8.6 signs exactly these
dictionaries, so no call site may inline them. Results decode with
`decodeJSONPayload`. A `-32601` / "method not found" maps to `.unavailable` (existing
`LivePermissionBackend.permissionError`).

**Listing model (`Services/Permissions/FolderAccessListing.swift`, new):**

```swift
struct FolderAccessListing: Equatable, Sendable {
    enum Status: String, Sendable { case ok, missing, moved, unavailable, outsideCeiling = "outside_ceiling" }
    enum StoreState: String, Sendable { case ok, damaged }
    struct Entry: Identifiable, Equatable, Sendable {
        var id: String { absolutePath }
        let access: FolderAccess      // access.path = display_path (the frozen contract's meaning)
        let absolutePath: String
        let status: Status            // unknown strings decode as .unavailable
        let source: String
        let volume: String
        let limitedTo: [String]
    }
    struct Blocked: Equatable, Sendable {
        let absolutePath: String
        let displayPath: String
    }
    let version: Int
    let storeState: StoreState
    let entries: [Entry]
    let blocked: [Blocked]
    let ceiling: [String]?           // display paths
    init(_ wire: IPCFolderList)
}
```

**`PermissionBackend` (folder half) becomes:**

```swift
func loadFolders() async throws -> FolderAccessListing
func setFolderMode(_ mode: FolderAccess.Mode, for path: String, ownerAuthenticated: Bool,
                   expectedVersion: Int?) async throws -> FolderAccessListing
func addFolder(_ path: String, mode: FolderAccess.Mode, ownerAuthenticated: Bool,
               expectedVersion: Int?) async throws -> FolderAccessListing
func removeFolder(_ path: String) async throws -> FolderAccessListing
```

`path` here is always the **absolute** path. `LivePermissionBackend.init(shell:folders:)` takes
`(any FolderAccessIPC)?`; with `nil` or `supportsFolderAccess == false` every folder method
throws `.unavailable(unavailableMessage)` (the honest old-backend state). `AppState` gains
`var folderAccessService: any FolderAccessIPC { ipcClient }` next to `shellAllowListService`
(`State/AppState.swift:2708`), and the three construction sites (`App/AIAgentUIApp.swift:165`,
`Views/Settings/SettingsWindowView.swift:98`, `Views/Onboarding/OnboardingServices.swift:137`)
pass `folders: appState.folderAccessService`. `InMemoryPermissionBackend` mirrors the backend
rules for Previews and tests.

**`PermissionStore`:** `folders: [FolderAccess]` stays (views read `folder.path` = display
path). New `private(set) var folderListing: FolderAccessListing?`. `setFolderMode`,
`removeFolder` map the display path to `absolutePath` through `folderListing`;
`addFolder(_ path:)` expands `~`/`~/` with `url(forDisplayPath:home:)`. Add and widening pass
`expectedVersion: folderListing?.version`; remove passes none. New errors:

```swift
enum FolderRefusal: Equatable, Sendable {
    case blocked, outsideCeiling, symlink(resolvedPath: String?), notAFolder, notFound,
         versionConflict, storeUnavailable, tooMany
}
// PermissionError gains: case folderRefused(FolderRefusal)
```

mapped from `IPCRequestError.reason`: `blocked_path` → `.blocked`, `outside_ceiling` →
`.outsideCeiling`, `invalid_params` with `resolved_path` → `.symlink`, other `invalid_params` →
`.notAFolder`, `not_found` → `.notFound`, `version_conflict` → `.versionConflict` (and the
store reloads), `store_unavailable` → `.storeUnavailable`, `cap` → `.tooMany`,
`owner_auth_required`/`owner_auth_invalid` → `.needsTouchID("folders")`.

`isBlocked(_ url:)`: when `folderListing` is loaded, true if the URL (standardised and with
symlinks resolved) is equal to or under any `blocked.absolutePath`, compared case-insensitively;
otherwise the existing static check. The `Keychains` component check stays in both cases. The
exact A-3 shapes (`~/Library/Mobile Documents/com~apple~CloudDocs`, a direct child of
`~/Library/CloudStorage/`) are not early-refused: the picker lets the owner choose them and the
backend decides (P3-D24). Display and early feedback only (C10).

**`FolderAccessFeed` (`State/FolderAccessFeed.swift`, new):** `@MainActor @Observable final
class FolderAccessFeed { static let shared; private(set) var listing: FolderAccessListing?;
private(set) var changeCount = 0; func refresh(using: any FolderAccessIPC) async }`. Kept out of
`AppState` so a folder change doesn't re-render chat views. `AppState` calls `refresh` after a
successful `auth.hello` when `supportsFolderAccess`, and in `handleSystemEvent`'s new
`case "folders":` (after the `seq` guard). `refresh` sets `listing = nil` when unsupported.
`SettingsRootView` and the onboarding host run `.onChange(of: FolderAccessFeed.shared.changeCount)
{ Task { await store.reloadFolders() } }`.

**Feature gating:** `SettingsCapabilities.live` becomes `static func live(features:
Set<String>) -> SettingsCapabilities` with `canAddFolders: features.contains("folders.list")`
(`canEditRuleExpiry` unchanged, R3). `OnboardingCapabilities` gains `canAddFolders` the same way.

**Settings › Folders (`FoldersPane.swift`):**
- Rows from `store.folderListing` when loaded: mode pill, remove button, and a second line for
  any status other than `ok`: missing "Missing. It may have been moved, renamed or unplugged.";
  moved "Changed on disk. Add it again to allow it."; unavailable "Not reachable right now.";
  outside ceiling "Outside AI_AGENT_ALLOWED_ROOTS, so it's off."; and for `limitedTo` "Limited
  to <paths> by AI_AGENT_ALLOWED_ROOTS.". A network volume shows "Network folder" as the
  sub-line when its status is `ok`.
- `storeState == .damaged`: notice "The folder list couldn’t be read, so AI Agent can’t use any
  folder. Add a folder to start a new list." Add Folder stays enabled.
- A ceiling adds the group note "Only folders inside <ceiling paths> can be added
  (AI_AGENT_ALLOWED_ROOTS)."
- Always Blocked rows: the backend's `blocked` display paths with the existing detail strings
  for `~/Library` and `~/.ssh` (others no detail), then the existing "Keychains" row.
- Add Folder: the existing `NSOpenPanel` (directories only, no multiple selection,
  `resolvesAliases = false` so a link reaches the backend's check), early `isBlocked` feedback,
  Touch ID through `TouchIDGateModel.perform(requiresOwnerAuth: true, …)` with the message "Let
  AI Agent read files in <display path>." (Read Only is the default mode, as today), then
  `store.addFolder(url.path, mode: .readOnly, ownerAuthenticated: true)`. Only the path string
  leaves the app; no bookmark is created or kept. After success the toast uses the backend's
  `display_path`.
- Refusal toasts: blocked "<path> is always blocked."; outsideCeiling "<path> is outside the
  folders AI_AGENT_ALLOWED_ROOTS allows."; symlink "<path> is a link to <resolved>. Add that
  folder instead."; notAFolder "Choose a folder, not a file."; notFound "That folder couldn’t
  be found or reached."; versionConflict "Folders changed in another window. Check the list and
  try again."; storeUnavailable "Couldn’t save the folder list. Nothing changed."; tooMany "You
  can add up to 64 folders."
- `unavailableText` stays for old backends (no marker).

**Onboarding Folders step (`OnboardingModel`, `OnboardingView`, `SetupRows`):**
- `foldersBody` (design copy) when the listing is loaded; `foldersBodyToday` only when the
  feature is missing (no marker).
- Rows: every listed folder (on, its mode), then suggestions `~/Downloads`, `~/Documents`,
  `~/Desktop` that exist and aren't listed (off, Read Only selected). `SetupFolderRow(folder:,
  isOn:, onToggle:, onMode:)`: turning a suggestion on, or picking a mode on an off row, runs
  Touch ID then `folders.add` with that mode; turning a listed folder off removes it (instant);
  picking Read and Change on a listed Read Only folder runs Touch ID then `folders.set_mode`.
  An "Add Folder…" row opens the same picker as Settings. No folder is on by default (owner
  decision: none pre-granted).
- `foldersEmpty` copy becomes "No folders yet. Add one now, or later in Settings › Folders."
- `readyBody(folders:)` gets the count of `ok` folders from the listing; `nil` only for old
  backends (no marker).
- `OnboardingModel.live` passes a `TouchIDGateModel()`.

**Composer `@` (`ComposerModel`):** `ComposerContext.allowedFolders: [ComposerFolder]`
(`displayPath`, `absolutePath`, `mode`), filled by `MainInputAreaView` from
`FolderAccessFeed.shared.listing` (status `ok` only). `.mention(query)` lists folders whose
display path contains the query (case-insensitive), at most 8, each `ComposerMenuItem(icon:
.folder, title: displayPath, sub: "Read Only" | "Read and Change", kbd: "", tone: nil,
isMonospaced: true, action: .attachFolder(absolutePath))`, then the existing "Add File or
Folder…" Finder item. `ComposerActions.attachPath` calls `appState.addDroppedFiles(urls:
[URL(fileURLWithPath: path, isDirectory: true)])` and removes the `@query` token from the text.
With no listing, the menu is the Finder item alone (today's behaviour, no marker).

**Terminal footer (`TerminalPanelView.footer`):** after the shell item, `Text("Allowed folders "
+ <display paths of ok readWrite folders, ", " joined>)` (`.truncationMode(.middle)`), or "No
folders allow changes" when there are none; hidden when `FolderAccessFeed.shared.listing` is
nil (old backend). Copy from `reference/TerminalPanel.anatomy.md:329`.

**Swift tests** (swift-testing):
- `ui/Tests/AIAgentUITests/IPCTests/FolderIPCDecodingTests.swift`: `decodesListingExample`
  (the §7.1 JSON), `decodesDamagedListing`, `unknownStatusDecodesAsUnavailable`,
  `ownerAuthenticatedSentOnlyAsTrue`, `expectedVersionOmittedWhenNil`.
- `Redesign/T01/PermissionStoreFolderTests.swift`: `foldersUnavailableWithoutFeature`,
  `setModeAndRemoveSendAbsolutePath`, `addExpandsTildeDisplayPath`, `widenSendsExpectedVersion`,
  `removeSendsNoExpectedVersion`, `versionConflictReloads`, `reasonsMapToFolderRefusal`,
  `isBlockedUsesBackendList`, `isBlockedFallsBackToStaticList`.
- `Redesign/T11/FolderAccessLiveTests.swift`: `addRunsTouchIDThenSendsPathOnly`,
  `addFailedTouchIDSendsNothing`, `narrowingAndRemoveNeedNoTouchID`, `damagedStoreShowsNotice`,
  `statusSublinesRender`, `canAddFoldersFollowsFeatures`, `noBookmarkIsCreated` (source scan:
  no `bookmarkData(` in `Views/Settings`, `Views/Onboarding`, `Services/Permissions`).
- `Redesign/T12/OnboardingFoldersLiveTests.swift`: `suggestionsStartOff`,
  `togglingSuggestionAddsAfterTouchID`, `togglingListedFolderOffRemoves`,
  `readyBodyCountsOkFolders`, `oldBackendShowsTodayCopy`.
- `Redesign/T02/ComposerFolderSuggestionTests.swift`: `mentionListsOkFoldersFiltered`,
  `mentionWithoutListingShowsFinderOnly`, `attachFolderAddsInputPath`.
- `Redesign/T06/TerminalFooterFoldersTests.swift`: `footerListsReadWriteFolders`,
  `footerHiddenWithoutListing`, `footerSaysNoneWhenNoWritableFolder`.
- `Redesign/Integration/SurfaceWiringTests.swift`: `foldersChangedEventRefreshesFeed`.

All Swift security tests in `handoff/status/CONFLICTS.md` (C4, C10, C14) stay as they are.

---

## 11. Rollout and compatibility

- **Migration order.** WP3.2 seeds on the first start after it merges: existing installs get
  today's roots as `readWrite` (`source: migrated`), fresh installs get an empty list.
  Behaviour is unchanged until WP3.3/WP3.4 switch the consumers (still the same roots), and the
  owner can only change folders after WP3.6. WP3.7 should ship in the app before or with
  WP3.6's backend so carve-outs are precise; without it the backend's fallback applies.
- **New app + old backend.** No `folders.list`: Settings, onboarding, composer and terminal show
  today's states.
- **Old app + new backend.** Seeded roots, no folder UI, shell fallback for carve-outs (there
  are none unless a newer app created them).
- **Downgrade to a pre-P3 backend.** It ignores `folders.bin` and uses
  `AI_AGENT_ALLOWED_ROOTS` or home: a narrowing the owner made is lost while the old backend
  runs. Release notes must say so. Re-upgrading reads `folders.bin` again (unchanged).
- **Downgrade between schema versions.** A backend that reads a `schema_version` it doesn't know
  reports `damaged` (no roots). An owner-authenticated `folders.add` there writes a v1 list; a
  newer backend migrates v1 forward by `schema_version` (D-09).
- **`memory.db`.** The `app_meta` table is additive (`CREATE TABLE IF NOT EXISTS`); older
  backends ignore it.
- **CLI.** Uses the same store read-only, except the one-time seed when no store exists.

---

## 12. Definition of done

On top of `00-architecture.md` §8:

- [ ] `grep -rn "allowed_roots" agent_host` shows only what WP3.4's acceptance lists; the AST
      guard (WP3.5) is green and its self-test proves it would catch a capture.
- [ ] Every row of §6.5 and §8 has its named test, and each security test fails when its
      mitigation is removed (checked once by hand per WP, noted in the PR).
- [ ] `docs/redesign-protocol.md`, `docs/shell-protocol.md`, `docs/computer-use-live-protocol.md`
      and their doc tests are updated in the same commits as the wire changes.
- [ ] `X-9` lists `folders.*`; nothing under `schemas/`, `system_prompt.py` or the tool list
      mentions them.
- [ ] `main.py` < 1,500 lines.
- [ ] `handoff/status/STUBS.md`: R10 = 0, the two edited markers updated.
- [ ] `CLAUDE.md` Security Invariants text updated (WP3.6).
- [ ] On-device check by the owner, after the overnight-build window (memory note: no live tests
      overnight): add `~/Downloads` Read and Change, set `~` Read Only, confirm a shell `touch
      ~/x` gets a high-risk card with Touch ID and `touch ~/Downloads/x` gets an ordinary card;
      remove `~/Downloads` while a `sleep 30` runs and see the shell restart.

---

## 13. Open questions

- **Q2. Headless seeding.** P3-D10 adds the opt-in `AI_AGENT_FOLDERS_SEED_FROM_ENV=1` so a fresh
  daemon or CLI install can get folders without the app. *Default: ship it, off by default.*
- **Q3. Status copy.** The Folders pane's status lines and refusal toasts (§10) are new copy, not
  from the design package. *Default: ship as written; the design owner may revise.*

(The former Q1, iCloud Drive, is decided by A-3 and specified as P3-D24.)

---

## Proposed amendments to 00

All accepted into `00-architecture.md` (2026-10-23):
1. **D-22 for narrowing** → **A-6**, specified as P3-D25 (narrowing applies in memory; a failed
   write moves the store aside so the next start is `damaged`; the reply carries
   `"audit": "store_unavailable"`).
2. **§2, computer use** → 00 §2 now lists P3's per-act roots, generation pre-check, restart notice
   and optional `read_only_paths` on `act.shell` as added refusals.
3. **D-07 snapshot fields** → **A-5**: `RootsSnapshot(version, read_roots, write_roots, blocked,
   withheld)`, with `blocked` P0's `BlockedSet`.
