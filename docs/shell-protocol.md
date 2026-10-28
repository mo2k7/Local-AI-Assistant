# Shell protocol (backend ↔ Mac app)

The wire contract of the `shell` tool: how the Python backend asks the Mac app's
sandboxed shell engine to run a command, how the app streams the result back, and the
Settings RPCs for the "Always allow" list. Transport is the existing JSON-RPC 2.0 over
WebSocket (`agent_host/ipc`).

Code: backend `agent_host/adapters/tools/shell/` (`plugin.py`, `session_client.py`,
`ipc_handlers.py`), wiring `agent_host/composition.py::register_shell`, dispatch
`agent_host/core/orchestrator.py` (`shell` block, `_shell_tool_context`); app
`ui/AIAgentUI/State/ShellState.swift` (drawer) and the shell IPC handler (S4b).

The LLM is an untrusted principal. The backend decides which commands need an owner
approval card; the app's `sandbox-exec` profile caps what any command can do regardless.

## 1. Capabilities

The app reports what it can do in `device.register` `capabilities` (strings):

| Capability | Meaning | Without it |
|---|---|---|
| `shell` | The app has the shell engine and handles `shell.*` events. | The tool answers the model "This app can't run shell commands…" and sends nothing. |
| `shell.sudo_touch_id` | `/etc/pam.d/sudo_local` enables `pam_tid.so` (Touch ID for sudo). | Every sudo command is refused with a text containing exactly `Touch ID for sudo is not set up` (the app's setup sheet trigger). |
| `shell.write_roots.v1` | The sandbox honours `shell.run` `write_roots` (a project's own folders, §2.1). | Every run of a project the owner set up (any workspace but `general` with a chosen mode) is refused before it is sent ("Shell commands in a project are unavailable…"); `general` runs as before. |

> The plan said "`sudo_touch_id` in `hello`". `auth.hello` is handled inside the IPC
> server, so the flag rides on the existing `device.register` capability list instead.

## 2. Backend → app: `shell` system events

Every backend→app message uses the system lifecycle-event envelope (Ruling 45), the same
one `computer.*` uses. `AppState.routeShellEvent` routes `domain == "shell"` to
`ShellState.handle` before the lifecycle `seq` guard.

```json
{
  "jsonrpc": "2.0",
  "id": "<prompt request id>",
  "type": "system",
  "system": {
    "event": "lifecycle",
    "domain": "shell",
    "action": "run" | "stop" | "end",
    "payload": { ... }
  }
}
```

`id` is the prompt request that started the run. `shell.run` is delivered only while that
prompt is in flight. `shell.stop` and `shell.end` are delivered even after the prompt was
cancelled or finished.

### 2.1 `shell.run`

| Field | Type | Meaning |
|---|---|---|
| `run_id` | string | `shell-<uuid4>`, minted by the backend. It correlates every later message. |
| `session_id` | string | The chat session. One shell session per chat (cwd and exported variables carry over). |
| `network_proxy_port` | integer, optional | Experimental scoped egress capability. Requires `allow_network=true`, no `privileged` or `allow_open`, a port 1–65535, and the complete bound proxy environment below. The profile denies network except outbound `localhost:<port>`; no DNS service. Absent preserves existing behavior. |
| `log_read_job_id` | string, optional | Internal log read binding (1–200 UTF-8 bytes). The engine requires a currently held, intact log of this session and pins its descriptor until the read completes. Unknown, expired or replaced logs refuse before execution; no extra privilege is granted. |
| `vm` | true or "edit", optional | Agent environment. `true`: the run is card-free, confidently read-only and uses only Linux-portable programs (`plugin.VM_PORTABLE_PROGRAMS`), with no background, network, `open`, extra writes, git argv or privilege. The app may run it in the agent's Linux VM with the granted folders mounted read-only at their own paths, falling back to the sandboxed host engine when the VM is unavailable. `"edit"` (clone-and-land): an approved run (once, always or allow-listed; the card is unchanged) of `plugin.VM_EDIT_PROGRAMS` with the same exclusions; the app runs it in the VM against the task's APFS workspace clones, read-write at the granted folders' own paths, and reports what changed in `shell.done.vm_changes`; the backend lands it through the file rules with undo (`lander.py`). When the VM or a clone is unavailable (another volume), the app runs it on the host engine and sends no `vm_changes`. Absent means the host engine. Launch flag `AI_AGENT_VM_EDIT=0` keeps every edit on the host. |
| `vm_workspace` | object, with `vm: "edit"` only | `{id, refresh: [{root, paths}], roots?, required?}`. `roots`: the only folders the run may write (the workspace's folder, Phase E); the other granted folders stay read-only; absent means every granted folder. `required`: a card-free Edit Approved Files run, refused (never run on the host engine, which has no undo) when the VM is unavailable. `id`: the workspace (one per task, `[A-Za-z0-9._-]{1,128}`); the app keeps one set of clones per id under `~/Library/Caches/com.aiagent.AIAgentApp/workspaces/<id>/<n>`. `refresh`: files the owner changed in each real folder since the backend's baseline (taken before the first clone), to re-clone into the workspace before the run (fd-relative, never through a link; at most 10,000). A malformed value refuses the run. |
| `vm_proxy` | object, with `vm` only | Phase C: `{port, user, password}`, this run's guarded egress proxy on the host (`vm_egress.py`: token auth, DNS over HTTPS, every address vetted; read-only mirrors free, registries that accept uploads and every other host ask once per task outside Full Access, private/loopback/metadata never). The VM has no network device: agentd gives the run `HTTP(S)_PROXY` for its lane's loopback port (`127.0.0.1:3128+lane`) and tunnels each connection over vsock port 9000 to the app, which relays it to this port while the run lasts. Absent: no network in the VM. |
| `vm_install` | true, with `vm: true` only | Phase D: one plain install into the agent's own environment (`apk add`, a system `pip install`, `npm i -g`; `plugin.is_install_command`). The app syncs the guest, clones the persistent environment disk into a snapshot, marks the install as in progress, runs it as the VM's privileged lane (root without SYS_ADMIN and the other dropped capabilities, the agent's secret and consoles out of reach) and clears the mark. What it installs stays on the disk between tasks; if the VM or the app dies mid-install, the next start rolls the disk back to the snapshot. |
| `mac_tickets` | [object], with `vm` only | Phase F: one-time tickets (`core.mac_bridge.TicketBook`) for each literal `mac ...` call in the command, bound to this run and the exact words; the app passes them to agentd, which exports them as `AGENT_MAC_TICKETS`. A `mac` call the backend can't read literally (inside `$(...)`, a heredoc, ...) refuses the command before it runs. In the guest, `mac` sends its words and the matching ticket to the run's own `/run/mac.sock`; agentd stamps the run (signed with the boot secret) and forwards it over vsock port 9100; the app checks the stamp and asks the backend `bridge.redeem {run_id, argv, ticket}` (ticket, run, words, mode, cards, audit), then executes only what that returns. Owner Stop revokes every ticket. |
| `command` | string | What to run, exactly: the normalised command, or the classifier's hardened git form. For a privileged run it is `shlex.join(privileged_argv)` and is for display only. |
| `timeout_s` | int 1–1800 | Stop the foreground command after this many seconds. For a background run it limits only the start, not the job. |
| `background` | bool | Run as a background job (`command &`) and report `shell.done` as soon as it has started. |
| `extra_write_paths` | [string] | Absolute, symlink-resolved paths the profile re-allows for this run only (least privilege, Ruling 77: a copy, move, link or install into an existing folder names `<dir>/<basename(src)>` per source, never the folder; an extract (`tar -x -C`, `unzip -d`) or `git clone` target is a folder grant only when it doesn't exist yet or is a plain unprotected folder; a grant that would cover home or the system is refused with a hint; `~` is expanded). These are owner-approved outside-folder writes, `<dest>/.git` for a new repository (Rulings 48/57), or `<gitdir>/config` for a command that writes the repository's git config (Rulings 60/60b/60c/67, checked against real git: `git config` writes, including `-f`/`--file` naming the repository's config; `git remote add/rename/remove/rm/set-url/set-branches`; `git branch` renaming, copying or deleting a branch (always rewrites the file) or changing its upstream or description; a new branch (`git branch`, `checkout -b/-B`, `switch -c/-C`, `--track`) only when tracking is configured: `--track`/`-t`/`--track=direct`, `--track=inherit` from a branch that has an upstream, or `branch.autoSetupMerge` (`-c`, repo, global) `always`, `inherit` (start has an upstream), `simple` (remote start of the same name) or the default `true` (remote-tracking start), never with `--no-track`; checkout/switch's remote-branch guess only when some `refs/remotes/<remote>/<name>` exists; `git push -u`; `git pull --set-upstream`; `git fetch --set-upstream` or `--filter`; `git maintenance register/start`; `git submodule init/sync/deinit/set-url/add/update --init`; `git worktree add`; `git sparse-checkout init/set` (config and `<gitdir>/info`) and `add` (`<gitdir>/info`), which get no grant at all since Ruling 77j). When the repository can't be determined (unknown cwd, `--git-dir`), the command gets an ordinary card without these paths and a reason saying so; it is never refused for that. Plain branch creation writes refs only and gets an ordinary card. |
| `allow_network` | bool | Network allowed for this run. True only when the approved assessment has `network=True`. The profile can't limit a server to loopback (SBPL's `(local ip "localhost:*")` also matches a bind to `0.0.0.0` and a connection on a LAN address), so an approved network run may serve on any interface; its card says so (Ruling 84b, §5). |
| `allow_open` | bool | LaunchServices allowed for this run (an approved `open`, Ruling 27). |
| `privileged` | bool | A sudo run. True if and only if `privileged_argv` is non-empty. |
| `privileged_argv` | [string] | `["sudo", "-k", program, …args]`, or empty (Ruling 47). |
| `git_argv` | [string] | Ruling 77f: `["git", "init"\|"clone", safe options…, (absolute local source or https URL,) absolute destination]` for the one kind of run that may create a `.git`, or empty. The app runs it WITHOUT a shell, as argv, still under `sandbox-exec`, with git resolved from the base PATH and forced hardening prepended (`-c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.allow=never -c protocol.https.allow=always`, `-c protocol.file.allow=user` only for a local source inside `allowed_roots`, `--template=`, and `--no-recurse-submodules` for a clone). It re-validates the argv (only `-q`/`--quiet`, `-b`/`--initial-branch`; for a clone `-q`, `-b`/`--branch`, `--depth`, `--single-branch`, `-o`/`--origin`), refuses a clone whose destination exists or an init whose `.git` exists, and refuses `background`. `extra_write_paths` must name exactly the destination's `.git` (and the destination for a clone or a new folder). Ruling 77g: an existing repository's protected `<gitdir>/config` is likewise written ONLY by one simple git command sent as `git_argv` (`config`, `remote`, `branch`, `checkout`, `switch`, `submodule`, `fetch`, `push`, `pull`; Ruling 77j removed `sparse-checkout`), run with `-c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.ext.allow=never -c protocol.fd.allow=never`. Ruling 77h: each subcommand has an exact option table (flags, value-taking options as `--opt value` or `--opt=value`, allowed verbs, a positional limit), shared by the backend (`command_parts.GIT_CONFIG_TABLES`) and the app (`ShellSession.gitConfigTables`) and pinned by `grant_rules.json` `git_config_argv` plus a fuzz on both sides; anything outside it (`--upload-pack`, `--receive-pack`, `--exec`, `-u` for fetch/pull, `-c`, `--template`, `--recurse-submodules`, `submodule foreach/update/add`, `--file`/`--global`, `maintenance`, …) gets no grant. A `git config` write must use a key from the shared allowlist (`tests/fixtures/shell/grant_rules.json`: `user.*`, `init.defaultBranch`, `pull.rebase`/`ff`, `push.default`/`autoSetupRemote`, `fetch.prune`, `core.autocrlf`/`eol`, `merge.conflictStyle`, `rerere.enabled`, `rebase.autoStash`, `diff.renames`, `log.date`, `color.*`, `branch.<n>.{remote,merge,rebase,description}`, `remote.<n>.{url,pushurl,fetch,prune,tagOpt}`), and no argument may contain `::` (`ext::`/`fd::`). Rulings 77j (M1) and 78f: a remote it records (`remote add`/`set-url`, `remote.<n>.url`/`pushurl`, `submodule set-url`) must be a network URL: `https://`, `ssh://` or `user@host:path` (local paths and `file://` are refused: a local repository's hooks run on the owner's push); where git takes a repository (`push -u`, `fetch`/`pull --set-upstream`, `branch.<n>.remote`) a remote name is fine only when the repository's `.git/config` already defines it validly: with at least one `url`, every `url` and `pushurl` of it a network URL (78f addendum 2); since 78f addendum 4 every config judged for a security decision is read by GIT'S OWN parser, never a hand parser: its bytes (read without following a symlink, one link, the owner's, bounded) are copied to a private temp file and listed with `/usr/bin/git config --file <copy> --no-includes --null --list` (argv, no shell; env `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, a private `HOME`); any `include.`, `includeif.` or `url.` key (insteadOf can rewrite a safe URL into a local path, 78f addendum 3), a NUL, an oversized file or a git error counts no remote at all (`grant_rules.json` `git_config_remotes`, the same cases on both sides); after a config run the app also refuses and restores a result where a remote the run touched isn't valid, or a `branch.<b>.remote` / `extensions.partialclone` names anything but `.`, a valid remote or a network URL, and any other word gets the URL check (shared rule `git_remote_argv`). A local `git clone` source must be a working copy whose `.git` is a real folder, and is sent as `<dir>/.git`, so git never reads `<dir>` as a bare repository (78f extension). Ruling 78g: `git submodule init`/`sync` get the config run only when every URL in the repository's `.gitmodules` (read bounded, never through a symlink or a hard link) is a network URL (`grant_rules.json` `gitmodules`); that pre-read is only an early, friendly refusal. The boundary is the result (78g addenda): before EVERY granted config run (`git config`, `remote`, `branch`, `checkout`/`switch --track`, every `submodule` verb, `fetch`/`pull --set-upstream`, `push -u`) the app snapshots the exact bytes of each `.git/config` it may write (no symlink, one link, the owner's); after it the app reads the config with git's own parser on a private copy (as above; no shell, no hooks) and every entry the run added (one not present, identically, before) must be an allowed key with a safe value: the 77g safe keys, the submodule keys git writes (`url`, `active`, `branch`, `update` without `!`, …), partial-clone and repository-format keys; remote and submodule `url`/`pushurl` network-only; `branch.<b>.remote` a configured remote, `.` or a network URL. Anything else (`core.fsmonitor`, `core.hooksPath`, `core.sshCommand`, `*.helper`, filter/diff/merge drivers, `alias.*`, …; and any `url.`, `include.` or `includeif.` key at all, 78f addenda 3-4), an unparseable result or one that isn't a plain file gets the snapshot written back atomically (a new file in the same folder, renamed over the config, its inode re-checked), and the run is refused ("the submodule URLs aren't allowed; the git config was restored." or "the run left a git setting or remote URL that isn't allowed; the git config was restored."). Any other command needing that config gets no grant. |
| `env_overrides` | {string: string} | Environment variables for this run only. Apply every key; they win over the session environment. The classifier's git hardening keys (`GIT_NO_LAZY_FETCH`, `GIT_LITERAL_PATHSPECS`, `GIT_GLOB_PATHSPECS`, `GIT_NOGLOB_PATHSPECS`) accept single-line values of at most 4 KB. Scoped egress additionally accepts exactly `HTTPS_PROXY`, `HTTP_PROXY`, `ALL_PROXY`, `https_proxy`, `http_proxy`, `npm_config_proxy`, `npm_config_https_proxy`, `PIP_PROXY`; all eight must equal the canonical authenticated IPv4 loopback URL bound to `network_proxy_port`. Partial, arbitrary, privileged or unbound proxy overrides refuse before execution. Other keys remain forbidden. |
| `base_path` | string | The session's base PATH (Ruling 46). See below. |
| `allowed_roots` | [string] | The granted folders: where the session's cwd may be, what the agent's VM mounts read-only, and what the `mac` bridge re-checks a path against. Without `write_roots`, also the folders the sandbox lets commands write (the roots the backend classified against). |
| `write_roots` | [string], optional | Slice B of workspaces with several folders (`docs/access-protocol.md`): a run bound to a project the owner set up writes only in that project's editable folders (never one marked Read Only, never another workspace's), so the sandbox's write grants are exactly these: each must be an existing folder, plainly spelled, equal to or inside an `allowed_roots` entry (anything else, or more than 64, refuses the run), and the app keeps its canonical path and gives that to the sandbox verbatim, never resolving it again (the kernel matches a write by its real path, so a folder later swapped for a link widens nothing); `[]` for a project without an editable folder (nothing writable but the session's temp). The backend classified against these. Every run of one chat sends the same value (it is part of the session's configuration, so a change restarts the chat's shell like an `allowed_roots` change). Absent (`general`, a workspace never set up): `allowed_roots`. Reads are not narrowed on the host: until the VM shell replaces it (Phase J), the Mac shell can still read the other granted folders. |
| `visible_roots` | [string], optional | Slice C of workspaces with several folders: a project's run (the same condition as `write_roots`) names all of the project's folders, its Read Only ones included, each plainly spelled and equal to or inside an `allowed_roots` entry (anything else, or more than 64, refuses the run). A VM run then sees only those of the shared folders (agentd's `visible`; the others are empty mount points, the global skills folder stays readable), and runs on the host engine when its cwd isn't in one of them; an install (`vm_install`) sees no owner folder at all, whatever this says. Per run, not part of the session. Lane runs see the shared environment read-only in their own namespace, so nothing one run (one project) writes there reaches another; only installs write it. Absent: every shared folder. The host engine's reads are not narrowed until Phase J. |
| `hard_denied_writes` | [string] | Required immutable install protection (A-17): the backend install root and lexical and real virtualenv paths. Nonempty, at most 32 absolute non-root paths, each at most 4096 UTF-8 bytes, without NUL. Denied after every write grant in sandboxed runs; missing or malformed values refuse the run. Changing this list resets the native session. |
| `home` | string | The owner's home folder (the initial cwd). |
| `cwd` | string | Informational: the directory the backend classified the command against (its view of the session cwd). |

The base PATH is `$(xcode-select -p)/usr/bin` (skipped if absent), then
`/usr/bin:/bin:/usr/sbin:/sbin`, then the owner's PATH entries that exist and that the
shell can't write (not inside `allowed_roots` or a shared temp folder, except sandbox-denied
`~/.*` and `~/Library`). It is resolved once at backend startup.

**The app MUST:**
- create the session's shell on the first `shell.run` for a `session_id`, using
  `allowed_roots`, `hard_denied_writes`, `home` and `base_path`;
- run `command` with `/bin/bash` under the default sandbox profile, plus only what
  `extra_write_paths`, `allow_network` and `allow_open` re-allow for this one run;
- inside any git folder, deny every write except the ALLOWLIST of what ordinary
  git work writes, and allow that only inside a writable folder (an allowed root, the
  session's temp folder, or a folder grant). Ruling 78b: a git folder is ANY path component
  ending in `.git` (any case; bare repositories named `proj.git` too), its entry is never
  created, renamed, replaced or removed (so no gitfile can be planted or changed), and a
  linked worktree's `worktrees/<n>/` and a submodule's `modules/**/` inside it get the same
  allowlist. After the allowlist, `config`, `config.worktree`, `commondir`, `gitdir` and
  anything in or named `hooks` or `info` are denied at ANY depth under a git folder
  (`objects/info`'s own files are re-allowed; never alternates), and (Ruling 81f) any name
  with a non-ASCII byte there is denied, so no name APFS folds onto a protected one can be
  made. (The sandbox folds ſ, Kelvin K, ﬁ/ﬀ/… and ß to ASCII before it matches, so for
  those letters the folded name is judged by the ASCII rules, as APFS names it; the
  backend's and the app's predicates deny every non-ASCII name as written, which is
  stricter, the safe direction.) The allowlist: the folders `objects`, `refs`, `logs`,
  `rebase-merge`, `rebase-apply`, `sequencer`, `rr-cache`, and the files `index`, `HEAD`,
  `ORIG_HEAD`, `FETCH_HEAD`, `MERGE_HEAD`, `MERGE_MSG`, `MERGE_MODE`, `MERGE_RR`,
  `MERGE_AUTOSTASH`, `AUTO_MERGE`, `REBASE_HEAD`, `CHERRY_PICK_HEAD`, `REVERT_HEAD`,
  `BISECT_*`, `COMMIT_EDITMSG`, `SQUASH_MSG`, `TAG_EDITMSG`, `packed-refs` (and
  `packed-refs.new`), `shallow`, `gc.log`, `gc.pid`, `index.stash.<n>`,
  `next-index-<n>`, each also with `.lock`. Everything else (`config`, `config.lock`,
  `config.worktree`, `config.*`, `hooks/`, `info/`, `commondir`, `gitdir`, `worktrees/`,
  `modules/`, `description`, any unknown name) stays denied, as do
  `objects/info/alternates`, `objects/info/http-alternates`, the `objects` and
  `objects/info` entries themselves, and any symlink created under a `.git`. The same
  list is the backend's (`classifier.GIT_WRITABLE_DIRS`/`GIT_WRITABLE_FILES`), pinned by
  `grant_rules.json` `git_internal_paths` on both sides (Ruling 77j, which replaced a
  name denylist that missed `config.worktree`). `git sparse-checkout`, `git worktree add`
  and work inside a linked worktree or a submodule's git folder therefore fail with EPERM;
  the app's hint says why;
- Ruling 84a (final rule for this class; every run: no rights, a grant, the network,
  `open`, a git config or init/clone run; after every allow, so no grant re-opens it, with
  only the control-folder deny after it). Without it a run could break a `.git` with
  allowlisted writes (`rm -rf .git/refs`, garbage in `.git/HEAD`) and plant `HEAD`,
  `objects/`, `refs/` and `config` in a folder; git's discovery would then read that folder
  as a bare repository and run its planted config (an `!` alias, `core.pager`,
  `core.sshCommand`, a credential helper) in the owner's own git.
  (1) A file, folder or symlink whose last path component is `HEAD` (ASCII, any case:
  `HEAD`, `head`, `Head`, …) may be created or written ONLY at git's own HEAD locations in a
  git folder (a component ending in `.git`, and inside it `worktrees/<n>` and `modules/**`):
  `<gitdir>/HEAD`, `logs/HEAD`, `refs/remotes/<r>/HEAD` and `logs/refs/remotes/<r>/HEAD`.
  Anywhere else it is denied: in a working copy, and inside a git folder too
  (`refs/heads/x/HEAD`, `objects/zz/HEAD`, `rebase-merge/HEAD`, `sequencer/head`, …). In the
  profile it is `(require-all (regex "/HEAD$") (require-not (regex <those locations>)))`
  with case classes, because the sandbox's regex engine mismatches a negated class of more
  than one character after a loop.
  (2) No folder that can hold one of those locations may be unlinked (a rename's source and
  `rmdir` are the same sandbox operation): a git folder itself (`*.git`, `worktrees/<n>`,
  every folder under `modules/`, and the `worktrees`/`modules` folders), and in each
  `logs`, `logs/refs`, `logs/refs/remotes`, `logs/refs/remotes/<r>`, `refs`,
  `refs/remotes` and `refs/remotes/<r>`, nested `*.git` folders included. Folders only:
  git's lockfile rename over a ref file (or over `<gitdir>/HEAD`) is an unlink of that file
  and stays allowed; `<gitdir>/HEAD` can only be renamed to a name (1) allows. Writes
  inside those folders stay allowed.
  Costs: a tracked file named HEAD outside `.git` can't be created or changed (a clone of a
  repository that tracks one fails at checkout); a range cherry-pick or revert (`git
  cherry-pick A..B`, which writes `.git/sequencer/head`) fails ("failed to finalize
  '.git/sequencer/head'") and leaves a `.git/sequencer` folder (`git cherry-pick --quit`
  clears it), while a single-commit cherry-pick or revert works; `git remote remove` (which
  also needs the config run) can't remove `refs/remotes/<r>`, and `update-ref -d` leaves an
  empty `refs/remotes/<r>` that git ignores; inside a submodule's git folder (`.git/modules/…`)
  no folder can be removed, so its rebase or gc can leave state behind; `rm -rf .git/logs`
  and the like fail after emptying the folder. git init/clone (their `HEAD`, `logs/HEAD`
  and `refs/remotes/origin/HEAD` are git's own locations), commit, checkout, branch -d,
  pack-refs, gc, rebase, stash and single cherry-picks are unaffected.
  The backend mirrors (1) (`classifier.head_write_denied`: the reason "creates or changes a
  file named HEAD where git doesn't keep one …" and no grant; computer use refuses it), shared
  through `grant_rules.json` `head_name_paths` (`SandboxProfile.headWriteDenied`), and refuses
  an `mv` whose source is strictly inside a git folder (an ancestor component ends in
  `.git`), whatever its own name, and whose destination is outside one ("it would move … out
  of a repository's .git folder …"). Owner recommendation: `git config --global
  safe.bareRepository explicit`, git's own defence against this class;
- grant an `extra_write_paths` entry that is a folder, or doesn't exist yet, as a subtree
  and an existing file exactly, then emit the protected-path denies and the `.git`
  allowlist again (home dotfiles and dot-folders, `~/.ssh`, `~/.config`, `~/Library`,
  the `.git` entry and everything in it but the allowlist, `.envrc`/`.direnv`), so a
  grant never re-opens anything protected beneath it. Ruling 84c (83e, + addendum): the
  `~/Library` deny leaves out what lies INSIDE `~/Library/Mobile Documents/com~apple~CloudDocs`
  (iCloud Drive) and inside each provider's folder `~/Library/CloudStorage/<provider>/`
  (file providers), in every spelling, so a grant there (a folder or an exact file, after
  the same resolved-path and symlink checks) is an ordinary one: the `.git`, auto-run
  (`.envrc`/`.direnv`) and `HEAD` denies still apply there. Those folders' own entries stay
  protected (no grant of them, no rename or removal), as do the app containers beside iCloud
  Drive in `Mobile Documents` (`iCloud~com~…`, `com~apple~TextEdit`, …) and the rest of
  `~/Library` (`LaunchAgents`, `Preferences`, …).
  The backend's classifier treats the same paths as ordinary writes (`grant_rules.json`
  `home_protected`, checked on both sides); refuse any entry inside a `.git`
  (or a `.git` itself) except in a `git_argv` run; an exactly named protected FILE
  (`~/.zshrc`) is re-allowed alone and exactly (a literal, never a subtree), and a
  protected FOLDER grant is refused (Ruling 77j M3). A new repository's `<dest>/.git`
  that does not exist when the `git_argv` init/clone run starts (an existing `.git` gets
  no grant at all) is filled with the allowlist, its own `config`/`config.lock` (regular
  files) and git init's transient probes (`tXXXXXX`, `ä`); its entry may only be created
  (never unlinked, renamed or replaced: Ruling 77d; created only as a directory, never a
  symlink, file or gitfile: Ruling 77e). The shell's environment sets `GIT_TEMPLATE_DIR`
  to an empty folder the command can't write, so a new repository gets no template hooks
  or info files (Rulings 77, 77b);
- refuse a `background` run that has `extra_write_paths` or `git_argv`: a grant must not
  outlive the run it was approved for (Ruling 77f; a network-only run may be background);
- for a `git_argv` config run, allow `<gitdir>/config` and `<gitdir>/config.lock` only as
  REGULAR FILES (never a symlink); no other run's profile re-allows any repository
  auto-run file, `config.lock` included (Rulings 77g, 77j M4);
- refuse an exactly named protected home FOLDER (e.g. `~/.aws`) as a grant: only exact
  files can be named (Ruling 77j M3; the profile keeps the 77g backstop: such a folder's
  entry can never be renamed, unlinked or replaced); an exactly named protected file is
  allowed only as a regular file;
- refuse any grant, an exact file included, at or under `/usr`, `/bin`, `/sbin`, `/opt`,
  `/Applications`, `/Library`, `/System`, `/private/etc` or `/private/var` (the per-user
  temporary folder, which holds the session's own temp folder, excepted) or a folder on
  the base PATH (Ruling 77j M2; shared list `grant_rules.json` `refused_grant_paths`);
- refuse a run whose folder grant is or contains home, `/`, `/Users`, `/Volumes`,
  `/private`, `/Library`, `/System`, `/System/Volumes`, `/System/Volumes/Data`,
  `/Applications`, `/opt/homebrew`, `/usr/local`, `/usr`, `/opt`, `/var`, `/etc`, `/bin`,
  `/sbin`, `/cores` or a denied subtree root (the shared list in
  `tests/fixtures/shell/grant_rules.json`, Ruling 77g) (`~/.ssh`, `~/.config`, `~/Library`), telling
  the model to name the specific files (Ruling 77); paths are compared case-folded with the
  `/System/Volumes/Data` firmlink and the `/private` forms of `/tmp`, `/var` and `/etc`
  removed, on both sides (Ruling 77b);
- for a privileged run: require `privileged_argv[:2] == ["sudo", "-k"]`, ignore
  `command`, and exec `/usr/bin/sudo -k -- privileged_argv[2:]` directly. No shell, no
  sandbox (sudo can't exec under it), a clean environment plus the cwd, the session's
  timeout, output caps and redaction (Ruling 26). A-34 explicitly retains this administrator
  exception: `hard_denied_writes` cannot constrain it. Each run needs a fresh high-risk card,
  owner authentication and macOS Touch ID escalation; saved rules never authorize it. The card
  discloses that it can change the agent's code, environment and stored data. Subsequent
  sandboxed commands retain all mandatory denies;
- apply every `env_overrides` key to that run (and refuse a run whose keys aren't the git
  hardening set or the complete bound proxy set above);
- after recreating a chat's shell (its `allowed_roots`, `home` or `base_path` changed), run
  the command in `cwd` when that is `home` or an existing directory inside the new
  `allowed_roots`, and otherwise refuse it ("run it again"), never run it elsewhere;
- send `shell.output` chunks (the drawer's live view) and then exactly one `shell.done`
  for this `run_id`, carrying `output`: the model's text (§3.2, Ruling 62h).

### 2.1.1 Native tool paths and Swift builds

The fixed child environment binds `CFFIXED_USER_HOME` to the session's `HOME`, sets
`__CFPREFERENCES_AVOID_DAEMON=1`, and binds Foundation's native temporary directory to
that same session's `TMPDIR` with `DIRHELPER_USER_DIR_SUFFIX`. The native suffix is
derived from the canonical Darwin temp root and the app-created session directory;
a temp directory outside that root is refused before execution. These values cannot
be replaced by carried exports. No additional paths or Mach services are allowed.

When the selected Xcode has a default toolchain, its `usr/bin` precedes Xcode's
utilities and the system shims in the base PATH. It passes the same non-writable
PATH check as every other entry. `SDKROOT` is fixed to that Xcode's installed macOS
SDK, so direct `swiftc`/`clang` invocations retain the SDK that xcrun normally supplies.
This avoids xcrun's attempt to write its shared cache; it does not allow that cache.

### 2.1.2 Persistent tool caches

The app creates `~/Library/Caches/com.aiagent.shell` with mode `0700`. Before every run,
it walks `HOME/Library/Caches/com.aiagent.shell` using directory descriptors and
`O_NOFOLLOW`, checking ownership, directory type, entry identity, and permissions.
Existing directories are never chmodded: a symlink, an unowned or group/other-writable
parent, or a cache root with permissions other than `0700` refuses the run explicitly.
The fixed tool subdirectories are also created and validated without following links,
so tools such as pip can probe their writable cache on the very first run.
The sandbox permits cache contents after its Library deny, while retaining the git,
direnv and HEAD rules. The cache root itself cannot be chmodded, renamed or replaced
by a command. Preferences, LaunchAgents, other caches, Keychain and app data receive
no additional access. Existing iCloud/file-provider document exceptions are unchanged.

Each run starts with these fixed variables, pointing under that root:

| Variable | Subdirectory |
| --- | --- |
| `PIP_CACHE_DIR` | `pip` |
| `UV_CACHE_DIR` | `uv` |
| `POETRY_CACHE_DIR` | `poetry` |
| `npm_config_cache` | `npm` |
| `YARN_CACHE_FOLDER` | `yarn` |
| `PNPM_STORE_DIR` | `pnpm` |
| `CARGO_HOME` | `cargo` |
| `GOMODCACHE` | `go-mod` |
| `GOCACHE` | `go-build` |
| `HOMEBREW_CACHE` | `homebrew` |
| `XDG_CACHE_HOME` | `xdg` |
| `SWIFTPM_MODULECACHE_OVERRIDE` | `swift-modules` |
| `CLANG_MODULE_CACHE_PATH` | `clang-modules` |

There is no `SWIFTPM_CACHE` variable. SwiftPM's package, configuration and security
locations still require its explicit CLI flags below. Cache-related exports and
Poetry/Homebrew environment families cannot carry into the next command; the fixed
base wins every name conflict. An approved command can still set its own environment
for that command, subject to the same sandbox.

Caches survive chat/session termination and are shared between chats. Their contents
remain untrusted: cache directories are excluded from the base PATH, and programs
resolved there through a carried PATH require approval even if HOME is not an allowed
write root. Package installs/builds still require their ordinary command approval.
No credentials are installed in these caches by the app.

### 2.1.3 Explicit Swift package configuration

For an offline, dependency-free Swift package, the verified explicit configuration is:

```sh
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/shell-cache/modules" \
CLANG_MODULE_CACHE_PATH="$PWD/shell-cache/modules" \
swift build --build-system native --disable-sandbox --disable-automatic-resolution \
  --scratch-path build --cache-path shell-cache/packages \
  --config-path shell-cache/config --security-path shell-cache/security
```

`--disable-sandbox` disables only SwiftPM's nested manifest sandbox; the terminal's
outer sandbox remains enabled. The engine never adds flags, retries a failed build,
or switches build systems. On the audited Xcode beta (Swift6.4), default Swift Build
replaces compiler subprocess environments and omits `HOME`, `CFFIXED_USER_HOME`,
`TMPDIR` and `DIRHELPER_USER_DIR_SUFFIX`. Its linker then fails with `permissionDenied`;
the identical linker command succeeds in the session's normal environment. A targeted
hint explains this limitation without changing the exit status. The explicit native
engine above builds and runs the Foundation atomic-write fixture, but SwiftPM marks
that engine deprecated. Default Swift Build compatibility is not claimed. Persistent
tool caches are described separately when implemented; project-local paths above are
required for this configuration.

### 2.2 `shell.stop`

`{run_id, session_id}`. Stop that run, or the background job it started: SIGTERM to
the group, then SIGKILL after the grace period. The app acts only when `session_id` names
the chat that run or job belongs to. A stop that arrives before its run has started is
remembered, and that run never starts. The app then still sends the run's
`shell.done` (with `stopped: true`) if it hasn't already. An unknown `run_id` is ignored.
The backend sends this when:
- the prompt is cancelled (owner Stop, prompt timeout, client disconnect) while a run is
  waiting;
- no `shell.done` arrived in time;
- the model asks (`action: "stop"`) to stop one of this chat's own background jobs.

### 2.3 `shell.end`

`{session_id}`. The chat ended: kill the foreground run and every background job of that
session, and drop its state. Sent when:
- the chat is deleted (`session.delete` / `session.delete_many`, through the
  `session.deleted` event);
- the backend drops its least recently used chat beyond 32 live shell sessions.

### 2.4 `shell.governor` (agent environment, I3)

`{limit, previous, reason}`: the backend's tool-concurrency governor changed its limit
during a parallel batch (`reason` is `memory pressure`, `thermal`, `low power` or
`headroom`). The limit is in slot weight and a VM command weighs one slot, so the app lets
at most `floor(limit)` VM lanes run at once (at least one) and sets the VM's memory
balloon to the same share of its memory (never below 1 GiB). Running commands finish; only
the next ones wait. The app applies the last limit to every VM it starts.

### 2.5 `shell.landed` (agent environment, B5)

After a VM edit run lands (§2.1 `vm_workspace`), for the owner's controls:
`{run_id, session_id, request_id, workspace_id, summary, landed: [{root, relative, action,
undo_token}], refused: [{root, relative, reason}], conflicts: [{root, relative, clone}], more}`
(at most 200 of each; `more` says some were left out). `run_id` is the shell run;
`request_id` is the prompt's (a Session 1 run's is `<run id>` or `<run id>.<n>`, so the app
finds a run's landings without a chat session). The app shows "N changes landed · View
Changes · Undo" (each `undo_token` through `shell.landing_undo`, newest first) and a card
per conflict: Keep Yours (Esc) / Take Agent's, through `shell.conflict_resolve`
`{workspace_id, root, relative, clone, keep: yours|agent}`. Both RPCs are UI-only.

## 3. App → backend RPCs

These are ordinary JSON-RPC requests. The backend always answers
`{"type": "result", "result": {"content": "ok"}}`, even when it drops the message. A message
is dropped when:
- its run is unknown or already finished;
- it comes from a connection other than the one the run was sent to;
- its `seq` is not greater than the last one;
- it arrives after `shell.done`.

The run messages (`shell.output`, `shell.done`, `shell.stop`, `shell.jobs`) answer runs
the backend started, so they don't count against the per-connection IPC rate limit (30
requests per 10 s by default). Rulings 76h/76i: they (and computer use's `screen_state` /
`act_result` replies) have their own high-capacity bucket instead, 2,000 per 10 s per
connection; a flood beyond it is dropped without stalling valid runs, and a message for an
unknown run or with a stale `seq` is still dropped cheaply. The owner's `tool.confirm`,
`computer.control` and `computer.stop` are protected separately, so a reply flood never
starves them. The Settings RPCs (§3.5) and every other RPC stay at 30 per 10 s.

### 3.1 `shell.output`

`{run_id, text, seq?}`
- `text` is an already-redacted chunk, in order. It is the drawer's best-effort live
  view only.
- `seq`, when given, is a strictly increasing integer per run. It may start at 0 or 1; a chunk whose `seq` is not greater than the last one is dropped.
- The backend checks each chunk (run, connection, `seq`) and counts its characters. It
  never keeps chunk text and **never builds the model's text from chunks** (Ruling 62h):
  a miss in the streaming redaction stays on screen and can't reach the model. The
  model's text is `shell.done.output` (§3.2).

<!-- example: shell.output -->
```json
{
  "run_id": "shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10",
  "text": "README.md\nnotes.txt\n",
  "seq": 1
}
```

### 3.2 `shell.done`

`{run_id, exit_code, duration_ms, cwd, timed_out, stopped, refused, truncated_bytes, output, output_truncated_bytes, output_has_gaps?, output_omitted_bytes?, path?, hint?, background_pid?, log_path?, log_device?, log_inode?}`

| Field | Type | Meaning |
|---|---|---|
| `exit_code` | int or null | null when there is none (killed, refused, background). |
| `duration_ms` | int ≥ 0 | |
| `cwd` | string | The session cwd after the command. Absolute; anything else is ignored. The backend classifies the next command against it. |
| `timed_out` / `stopped` | bool | `true` only when the JSON value is `true`. |
| `carried` | [string], optional | Ruling 82e: the NAMES (never values) of the exported variables the session carries into its next default run (at most 128, identifier names only). An elevated run (network, outside writes, `open`) starts from a clean environment (Ruling 28): its card says when the command uses one of these names or an activated virtualenv (`VIRTUAL_ENV`), and its result's `hint` says that exports and the virtualenv don't apply, with the inline fix (`source .venv/bin/activate && …`, `FOO=1 cmd`). |
| `signal` | int, optional | Ruling 76g: the signal that ended a timed-out or stopped run (15 SIGTERM, or 9 SIGKILL after the grace). The model's result carries it by name (`"signal": "SIGTERM"`) and the card summary shows it. |
| `refused` | string or null | The app refused or ended the run, e.g. `"Interactive prompt detected"`. |
| `truncated_bytes` | int ≥ 0 | Raw bytes outside the bounded model head/tail capture. The drawer streams continuously and keeps its own rolling 1 MiB window. |
| `output` | string | **Required (Ruling 62h).** The model's text: the app's one redaction pass over the run's **raw** captured output, made at the end of the run (below). Never built from the drawer stream. `""` when the command printed nothing. |
| `output_truncated_bytes` | int ≥ 0 | Raw bytes past the model's 32 MiB capture cap, plus any incomplete cut line discarded before redaction. |
| `output_has_gaps` | bool, optional | True when selection omitted any source text, including partial lines. Absent means legacy contiguous capture; a present value other than literal false fails closed for section filtering. |
| `output_omitted_bytes` | int ≥ 0, optional | Already-redacted UTF-8 bytes omitted by wire selection, excluding added markers. Distinct from the raw-byte counters. |
| `path` | string | **Required from S4b.** Every entry the session's next command's PATH is built from: the carried entries, in order, including ones that don't exist yet (the launch skips those, but one may appear later), then the base PATH. Never empty: the app leaves it out only when it knows no PATH at all (a refused run with no shell session and no usable `base_path`). If it is missing after a command that could change the environment, the backend treats the PATH as unknown, and every read-only command then needs a card (Ruling 58). |
| `hint` | string | E.g. the TCC hint for `Operation not permitted` under Desktop, Documents or Downloads. Ruling 78h: when the run ends with rebase or cherry-pick state in its repository whose todo or opts carry exec lines (`exec`/`x`, or `exec` in opts), it carries the fixed warning "A rebase or cherry-pick is in progress with commands that will run when you continue."; the exec lines themselves go only to the drawer stream (redacted), never into `output` or `hint`. A todo that can't be read safely (a symlink or hard link) warns too. |
| `git_quarantined` | int, optional | Ruling 77e: new `.git` folders the run created that failed the post-run check (not a real directory inside its repository, a hook other than git's `*.sample` files, or a config key that runs a program) and that the app moved aside to `.git.quarantined-<timestamp>`; the notice is in `hint`. Audited as a count. |
| `background_pid` | int | Background runs: the job's pid. Absent when no job was found (below). |
| `log_path` | string | Background runs: where the job's output goes. Ruling 82f: sent for EVERY background run, also when the job is already gone. The app creates the log itself (`O_CREAT|O_EXCL|O_NOFOLLOW`, mode 0600) and hands it to the job as fd 4; it reads the log only through the descriptor it kept, and only while the path still names that file (same dev/inode, one link, the owner's uid, a regular file). Otherwise the model gets `[the job's log was replaced; not shown]` and nothing is read (82f addendum). M4: on each jobs poll (about once a second) a log past 8 MiB moves its last 8 MiB to `<log_path>.1` (a new file the app creates) and is truncated through the app's descriptor, so a job's logs stay near 16 MiB. |
| `log_device`, `log_inode` | int, optional | Original pinned log identity for sandboxed `logs` reads. Absent identity refuses the read; no path-only compatibility fallback. |
| `background_exited` | bool, optional | Ruling 82f: the background job had already exited when the app looked for it. `exit_code` is then the job's own (from the owned child's waitpid status; null for a signal) and `output` ends with the redacted tail of its log. The backend reports `ok: false`, "The background command exited immediately with code N", and records no job (S4b: a background run without `background_pid` is never listed as running). |
| `vm_changes` | [object], optional | Clone-and-land: present (possibly empty) only when a `vm: "edit"` run executed in the VM; absent means the host engine ran it and there is nothing to land. Each entry `{root, relative, kind: "upsert"\|"delete", is_dir, is_symlink, executable, size}`, `root` the real folder's path. Only the host observes the clones (FSEvents, with a clone-vs-real rescan when events were dropped); the guest never reports changes. At most 50,000. |
| `vm_clones` | [object], optional | With `vm_changes`: `[{root, clone}]`, each real folder's workspace clone. The lander refuses a clone outside the app's workspaces folder. |
| `vm_changes_overflow` | bool, optional | More than 50,000 entries changed; only the first 50,000 were reported. |

Only the first `shell.done` for a waiting run counts. Malformed fields are coerced
safely: a wrong type becomes null, `0` or `false`, except the fail-closed gap flag above.

**How the app makes `output`** (Rulings 62h, 82c; Task 6). It retains up to
32 MiB of raw output: the first 64 KiB and a rolling tail. Within that budget the
capture is contiguous. Beyond it, incomplete cut lines are discarded and each
fragment is independently redacted; `output_has_gaps` prevents unsafe section
filtering. The drawer continues streaming into its own bounded UI window. At the
end of the run:
1. decodes it once as UTF-8 (invalid bytes become U+FFFD);
2. strips terminal control sequences and runs the full redactor once over the whole
   contiguous text, or independently on each complete-line fragment after overflow
   (`secrets.json`, no streaming state), in the order of §3.2.1: a lone `\r`
   overwrite is collapsed only after masking (Ruling 62i);
3. adds raw-capture truncation markers after redaction;
4. if necessary, selects error-bearing lines and head/tail into at most 4,000,000
   UTF-8 bytes, marking omissions. Selection never runs on raw secret-bearing fragments.
   The payload stays below the 16 MiB incoming JSON frame bound even when Unicode is escaped.

**What the backend does with it.** It accepts `output` only when it is a JSON string.
Its two 2,000,000-character buffers keep a compliant wire payload whole. Oversized legacy
payloads retain their two ends and a count; section filtering then uses only the true prefix.
It applies the section filter, strips control sequences, redacts again, and selects model text (§6). If
`shell.done` has no `output`, or `output` is not a string, the model gets exactly
`The app didn't return this command's output. Exit status: <n|none>.` and no output.
The backend never falls back to the stream.

<!-- example: shell.done -->
```json
{
  "run_id": "shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10",
  "exit_code": 0,
  "duration_ms": 41,
  "cwd": "/Users/me/proj",
  "timed_out": false,
  "stopped": false,
  "refused": null,
  "truncated_bytes": 0,
  "output": "README.md\nnotes.txt\nOPENAI_API_KEY=[REDACTED:openai_api_key]\n",
  "output_truncated_bytes": 0,
  "path": "/usr/bin:/bin:/usr/sbin:/sbin"
}
```

After an output cap (the marker text is the app's own):

<!-- example: shell.done.truncated -->
```json
{
  "run_id": "shell-5e9d2c41-8a7b-4f3e-b0c6-1d2e3f4a5b6c",
  "exit_code": 0,
  "duration_ms": 812,
  "cwd": "/Users/me/proj",
  "timed_out": false,
  "stopped": false,
  "refused": null,
  "truncated_bytes": 734003,
  "output": "line 1\nline 2\n…[734003 bytes not captured]…\n",
  "output_truncated_bytes": 734003,
  "path": "/usr/bin:/bin:/usr/sbin:/sbin"
}
```

A live background run (`output` is empty; `logs` reads its output):

<!-- example: shell.done.background -->
```json
{
  "run_id": "shell-9a1b2c3d-4e5f-4a6b-8c7d-0e1f2a3b4c5d",
  "exit_code": null,
  "duration_ms": 18,
  "cwd": "/Users/me/proj",
  "timed_out": false,
  "stopped": false,
  "refused": null,
  "truncated_bytes": 0,
  "output": "",
  "output_truncated_bytes": 0,
  "path": "/usr/bin:/bin:/usr/sbin:/sbin",
  "background_pid": 48211,
  "log_path": "/Users/me/Library/Caches/com.aiagent.AIAgentApp/shell/jobs/shell-9a1b2c3d.log",
  "log_device": 17,
  "log_inode": 23
}
```

Selection after redaction (excerpted text; byte counts describe the full run):

<!-- example: shell.done.selected -->
```json
{
  "run_id": "shell-selected",
  "exit_code": 1,
  "duration_ms": 900,
  "cwd": "/Users/me/proj",
  "timed_out": false,
  "stopped": false,
  "refused": null,
  "truncated_bytes": 5000000,
  "output": "start\n… [lines 41–900 omitted] …\nsrc/main.c:7: error: missing declaration\n",
  "output_truncated_bytes": 0,
  "output_has_gaps": true,
  "output_omitted_bytes": 2500000,
  "path": "/usr/bin:/bin:/usr/sbin:/sbin"
}
```

#### 3.2.1 Control sequences and redaction (Rulings 62h, 62i, 62j)

Both sides follow this exact order (backend: `redact.redact`, which also handles
`refused`, `hint` and `error` text). Token characters are `A-Z a-z 0-9 _ - + / = . ~ : @` (`:` and `@` since Ruling 62l).

**Sequences.**

| Kind | Form |
|---|---|
| SGR / EL ("plain colour") | CSI (`ESC [` or 8-bit `0x9B`) with final byte `m` or `K`: `[0-?]*[ -/]*[mK]` |
| Other CSI | `ESC [` / `0x9B`, parameters `[0-?]*`, intermediates `[ -/]*`, final `[@-~]`; also partial (no final byte) |
| String | OSC `ESC ]`, DCS `ESC P`, SOS `ESC X`, PM `ESC ^`, APC `ESC _` (8-bit `0x9D 0x90 0x98 0x9E 0x9F`) up to BEL or ST (`ESC \`, `0x9C`); cut without a terminator at CR, LF, CAN, SUB, ESC, an 8-bit introducer or the end of the text |
| nF | `ESC`, `[ -/]+`, final `[0-~]` (`ESC ( B`, `ESC ) 0`, `ESC * X`, `ESC + X`, `ESC # 8`…); also partial |
| Other two-character | `ESC [0-~]` (`ESC 7`/`ESC 8`, `ESC =`/`ESC >`, `ESC c`, `ESC M`…) |
| Controls | Every C0 control but `\n`, `\t` and `\r`; DEL; C1 controls; a lone ESC |

**Order.**
1. **Lines whose secret a sequence touched** (Rulings 62i, 62j, 62l). The patterns
   also run on lenient views of the lines that hold a removed sequence or control:
   - (0) every sequence dropped, but its final byte kept when it is a letter (for a
     non-CSI escape also a digit): **every** such line;
   - (4) the same with SGR/EL dropped whole, and (1) every escape other than CSI kept
     but its `ESC` (CSI dropped whole): lines holding a sequence other than a
     well-formed SGR/EL `[0-?]*[ -/]*[mK]`, or a control (elsewhere both equal the
     stripped text or view 0);
   - (2) a CSI's parameters after its last `;` or `:` (all of them without one) with its
     intermediates and final byte (`ESC [` or `ESC [1;` took `0123m`: an SGR made of
     the token's tail), and an nF escape's all but `ESC` and its first intermediate:
     those lines, and every line where a token character (`A-Z a-z 0-9 _ - + / = . ~
     : @`) is followed by an escape, SGR/EL included, with only controls that are
     stripped before matching (`\r` included) between them (Ruling 62m).

   Each view also with `\r` removed and with `\r` read as `\n`. A found secret masks
   its whole line as `[REDACTED:<pattern>]` (after step 2) when a removed sequence sits
   inside its masked part or a view kept characters of one there; when a view kept a
   separator (any non-alphanumeric) inside the whole match; when view 4 kept any
   character inside the whole match (`ESC [` before `API_KEY=` took the `A`); or when
   view 0 kept a letter with token characters on both sides of its run (`API_ ESC[K
   EY=`). These tests are positional: a match with no removed sequence inside or right
   next to its span is left to step 3 (Ruling 62m; no shortcut compares text).
2. **Strip** (repeat while a sequence is left and something changed, at most 8 passes;
   a removal can join an ESC left before it with the text after it):
   - SGR/EL: removed without a trace (a word coloured in the middle rejoins);
   - a string sequence that is unterminated or longer than 2,048 characters, or a
     CSI whose parameters are malformed (a private-marker byte `< = > ?` after the
     first parameter byte: `ESC [?25` took a `=`): its **whole line** becomes
     `[control sequence removed]`;
   - every other sequence: removed, and its place remembered.

   Then the remaining controls are removed (they never separate a sequence from its
   word), and a line becomes `[control sequence removed]` where a remembered
   **CSI** directly follows a token character (its parameters may have taken the
   token's digits and its final byte the next letter), or where any other remembered
   sequence has a token character directly before **and** after it. Then `\r\n`
   becomes `\n`. A lone `\r` stays. The number of lines never changes.
3. **Every pattern**, in file order. Only when the text holds a lone `\r`, each one
   also runs on two views: `\r` removed (a token cut by `\r` is whole again), then
   `\r` read as a line break (an overwritten `-----BEGIN … PRIVATE KEY-----`, `Bearer `
   or `AWS_SECRET_ACCESS_KEY=` still anchors the value after it). A match is masked
   in the text itself.
4. **Then** each `\r`-overwritten line keeps its last non-empty segment, as a terminal
   shows it. Masking first means an overwrite can never hide a secret's anchor.

**Measured.** Randomized, 20,000 tokens each with up to three complete escapes, `\r`
overwrites or over-long string sequences: no 8-character substring of a secret is
visible. Every single malformed escape (`ESC [`, `ESC (`, a lone `ESC`, `ESC #`,
`ESC )`, `ESC [1;`, `ESC [?25`, `ESC [0`) at every offset of every fixture secret, and
13 escapes (SGR/EL, charset, `ESC 7`, OSC, BEL, malformed ones) at every offset of lines
with `://`, `user:pass@`, `KEY=`, `key = `, `password: ` and an AWS secret: none.
Residual: two different malformed escapes in one token, or a short unterminated OSC
that a later BEL closes inside a token, leave one partly visible in 0-3 of 20,000
random cases. Colour-heavy 1 MB redacts in about 255 ms (72 ms before Ruling 62h).

**Residuals (Ruling 62k).** Output constructed so that escape sequences overlap a
secret (malformed escapes inside a token, a string sequence closed by a later BEL,
several escapes combined) can still defeat these stream and line heuristics. Redaction
targets natural output: colour, progress bars, titles, hyperlinks and a terminal's own
control codes around real secrets. Against an adversarial command the barrier is the
sandbox and the owner's approval card, not the redactor. This design is frozen; such
cases are documented here, not fixed.

### 3.3 `shell.stop` (from the app)

`{run_id}`. The owner pressed Stop in the drawer. Informational only: the run's result is
reported as stopped. The app stops the engine itself.

### 3.4 `shell.jobs`

`{session_id, jobs: [{run_id, running, exit_code, signal}]}`. The app sends live
jobs and up to 50 recent completions whenever the snapshot changes. Each background
command remains an owned child; exit_code/signal come from waitpid, never log text.
Exactly one is non-null after an ordinary exit or signal; both remain null if the
connection was lost before a status was observed. An ended job cannot be resurrected
by a stale snapshot. `action: "jobs"` reports each completion once, then omits it on
later calls. Its log remains readable while its bounded metadata is retained.

<!-- example: shell.jobs -->
```json
{
  "session_id": "chat-1",
  "jobs": [
    {
      "run_id": "a",
      "running": true,
      "exit_code": null,
      "signal": null
    },
    {
      "run_id": "b",
      "running": false,
      "exit_code": 3,
      "signal": null
    }
  ]
}
```

### 3.5 Settings: `shell.allow_list`, `shell.allow_remove` (Rulings 3/13)

- `shell.allow_list {}` → `{"commands": [string]}`: the exact commands the owner chose
  "Always allow" for, oldest first.
- `shell.allow_remove {command}` → `{"removed": true, "commands": [...]}`. Revokes one
  exact command. Removing a command that isn't in the list is not an error.
- Error: `invalid_request` if `command` is not a non-empty string of at most 8,000
  characters, or if the list can't be saved.
- Nothing over IPC can add to the list. Only an owner's "Always allow" answer on a card
  can.
- P0 WP0.1b (review C1): sensitive reads always require a fresh card. The classifier checks the
  same composed `BlockedSet` used by files/input paths, including custom stores, lexical/resolved
  paths, directory changes, glob matches and recursive entries. Sensitive-name matches are also
  one-time: an early name match must not hide a later blocked path. These runs neither use nor
  save Always entries; even a stale client replying `always` grants only that run. Incomplete
  recursive/glob scans, dynamic source lists and unverifiable commands (including expansions
  and arbitrary code) likewise cannot use Always. Ordinary reads
  retain automatic approval. This cards reads; it does not change the OS sandbox's read access.

### 3.6 The `mac` bridge: `bridge.redeem` (agent environment, Phase F)

`bridge.redeem {run_id, argv, ticket, cwd?}` → the JSON text of `{"ok": false, "reason"}` or
`{"ok": true, "route", "open", "cwd"}` (plus `share_roots` for `hidden_mac`). The app sends it for each `mac` call that arrives from the
VM (vsock 9100) after checking agentd's stamp (HMAC over `run_id|argv digest|ticket id`
with the boot secret). The backend redeems the one-time ticket (this run, these exact
words, unexpired, unused), refuses calls for a run that has ended, decides the route by the
owner's mode for the run's workspace (`core.mac_bridge.route`; Edit's rules when no mode
was chosen), asks on the run's own card (Touch ID when the harm guard or policy says so),
and audits `shell.bridge` (the words' digest, never the words) before answering.

- `route`: `host` (the Mac, as the owner), `host_root` (administrator) or `hidden_mac`.
- `open` (for `mac open` below Full): `{kind, target}` with `kind` `web_page` (an http(s)
  URL to the browser), `view_copy` (the app re-opens the file with no link anywhere in its
  path, re-checks it's a regular, non-executable, viewable file in a granted folder and shows
  a read-only copy from `~/Library/Caches/com.aiagent.AIAgentApp/view-copies/`) or `reveal`
  (a plain folder, never a bundle, selected in Finder).
- The app carries out `open`, `clipboard` (write from stdin, or `read`), `notify` and
  `port N`. `port N` (never the backend's own IPC port) lets the run's own 127.0.0.1:N
  reach the Mac's 127.0.0.1:N until the run ends. Every VM run has its own network
  namespace (only loopback), so no other run reaches that port (or the run's proxy port);
  agentd signs each tunnel (`agentd-service|run_id|port`, vsock 9200) and the app connects
  only (run, port) pairs it granted to a run that is still running.
  Other Mac commands (`host`) and `mac sudo …` (`host_root`, the words after `sudo` run as
  root; `sudo` itself never runs) go to the Full Access helper (Phase G). They start in the
  folder the call ran from only when the backend finds it inside a granted folder (the
  answer's `cwd`, shown on any card), else in the owner's home. Without the helper turned on and
  approved they exit 127 saying how to turn it on; `screen` points to computer use.
- `hidden_mac` (below Full Access, Phase H): the app runs the words in the hidden Mac, a
  macOS VM of its own. Its guest agent `agentd-mac` speaks agentd's protocol (mutual HMAC
  with the hidden Mac's own secret, vsock 10100 + lane, two lanes) and runs `/bin/sh -c`
  with every word quoted (stdin up to 128 KB piped in) as the hidden standard user
  `aiagent`, never root, in its own process group, for at most 120 s; nothing the command
  started outlives it. It sees only the folders in the answer's `share_roots` that are also
  the run's (the backend leaves out any granted folder that is, or holds, an always-blocked
  location, since guest paths are beyond the shell's checks; no list, no folders), under
  `/Volumes/My Shared Files/<folder>-<hash>`: read-only, or, for a call from a VM edit run,
  that run's workspace clones, writable, whose changes land with the run's other edits
  (lander, undo). The machine shows exactly one call's folders at a time: calls overlap only
  when their folders are the same and read-only or the same run's; any other call waits.
  Before it shows other folders (or one run's clones to another run), every process an
  earlier call left behind is ended: `agentd-mac` answers `{"type": "sweep"}` with `swept`
  once it has killed every process of the guest user (as root, between runs only), and if
  it can't, the machine boots fresh. A writable clone is unmounted, after a sweep, before
  its last call answers. The call starts in the mapped folder, else the guest user's home.
  When the VM command ends, its hidden Mac commands are killed and its waiting calls are
  refused; no call runs for a VM command that has ended. The machine boots on the
  first call and stops after 5 idle minutes. Until macOS is installed and its one-time setup
  is done (Settings › Agent Environment › Hidden Mac), the call exits 127 saying so. Setup
  shares a kit (the agent, its LaunchDaemon, the secret, `install.sh`) and the host's Xcode
  with the guest; the app marks it ready only once the agent proves it holds the secret,
  then removes the kit. Every call sees the host's Xcode (what `xcode-select -p` names: the
  whole `.app`, or the Command Line Tools folder) read-only as
  `/Volumes/My Shared Files/xcode`, with `DEVELOPER_DIR` set to its developer folder, so the
  hidden Mac needs no Xcode of its own; setup accepts its licence and runs its first launch
  once.
- The helper (`runtime/AIAgentHelper`, a LaunchDaemon registered with `SMAppService.daemon`)
  serves only the app signed by the same team and the app talks only to it (code-signing
  requirements both ways). A command runs only while this app process holds Full Access: a
  token over `{epoch, app pid, time, nonce}` signed by a Secure Enclave key that needs the
  owner's Touch ID or login password, pinned by the helper on first use. Leaving Full
  (`access.changed`), the app quitting or a helper restart voids it; the next command asks
  again. Owner commands drop to the owner's account (groups, gid, uid; root can't be
  regained) and run with a fixed environment; every command runs in its own process group,
  ended on Stop, at the VM command's end, or at the timeout.
- The app waits up to 150 s for the answer (a card auto-denies at 2:00). If the backend
  can't be reached or answers malformed, the call exits 127 and nothing acts.

## 4. Timeouts, cancellation, disconnects (backend behaviour)

| Situation | What the backend does | What the model gets |
|---|---|---|
| No `shell.done` within `timeout_s + 15 s` (background: `30 s + 15 s`) | Sends `shell.stop` and waits 5 s more | A late `shell.done` is used, with `timed_out: true`. Otherwise `error` and `timed_out: true`. |
| The prompt is cancelled | Sends `shell.stop` | Nothing: the prompt is gone. |
| App disconnects mid-run | Drops the connection's sessions; writes the `done` audit record with `outcome: "disconnected"` (Ruling 76f) | `error: "The app disconnected; the command's outcome is unknown."` |
| Chat deleted mid-run | Sends `shell.end` | `error: "The chat ended…"`. |
| `shell.run` not delivered | Nothing is waited for | `error: "The command was not sent…"`. |

Owner-approved runs, and the time spent waiting for the owner's answer, don't count
toward the prompt timeout. Card-less runs (at most 120 s) do.

**Background runs always need a card.** A background job has no time limit, so a
background run is:
- never card-free, even for a read-only command;
- never satisfied by the "Always allow" list (an "Always" given to a short foreground run
  doesn't cover an unlimited background one);
- never offered "Always allow";
- refused in Plan Mode.

When the app loses the backend connection it MUST end all its shell sessions. The backend
forgets them on disconnect, and both sides restart from a fresh session (cwd = `home`,
PATH = `base_path`).

## 5. Approval card

A risky command is shown as the T0 owner-approval card (`tool_call`, `status: "pending"`,
answered with `tool.confirm`). Its `arguments` are:

| Field | Meaning |
|---|---|
| `approval_id` | `approval-<uuid>`. |
| `title` | `"Run administrator command"` for sudo; otherwise `"Run command"`. |
| `detail` | Exactly what runs: the normalised command, the hardened git form, or for sudo `sudo -k <argv…>` (`shlex.join`). |
| `reasons` | For sudo, starts with `Runs as administrator outside the shell sandbox. Can change the agent's code, environment and stored data.` (A-34). Then the classifier's reasons (Ruling 84b: a network reason reads "uses the network; servers it starts can be reached from other devices on your network (<program>)"), plus as applicable: `creates a git repository`, `changes git configuration (.git/config)`, `allows writes to: <paths>` (at most 12 listed, then `and N more`; every path is still sent), `runs a program from your folders (<names>)`, `can't confirm which program runs (the shell's PATH is unknown)`, `opens apps or files (LaunchServices is allowed for this run)`, `runs up to N min`, `keeps running in the background until stopped or the chat ends`. |
| `risk` | `high` (sudo, writes outside the allowed folders, to `.git` or to `.git/config`), `low` (a read-only command carded only for its timeout), otherwise `medium`. |
| `offers_always` | False for sudo, outside writes, `.git` and `.git/config` writes, `open`, background runs, programs from writable folders, an unknown PATH, or the classifier's `offers_always=False`. |
| `requires_owner_auth` | Touch ID or the login password, whenever the run is `high` risk: sudo, writes outside the allowed folders, and any protected git path in `extra_write_paths` (`<dest>/.git`, `<gitdir>/config`, `<gitdir>/info`). |

Ruling 21: a model-authored tool call can never carry `approval_id`.
`ToolCallNotification.create/pending/executing/success/failed` drop that key. Only
`ToolCallNotification.approval_request`, used by the approval port, sets it.

The tool's own `tool_call` card shows a backend summary as its result, for example
`Exit 0 · 1.2 s`, `Timed out · 120.0 s` or `Refused: …`. It never shows the command's
output: the model controls that output and could otherwise trigger the app's sudo
setup sheet.

## 6. What the model gets

The model's call is:

```json
{"action": "run" | "run_many" | "output" | "jobs" | "stop" | "logs", "command"?: string(1..8000),
 "timeout_s"?: int 1..1800 (default 120), "background"?: bool, "job_id"?: string(1..200),
 "commands"?: [string(1..8000)](1..8), "run_id"?: string(1..200), "offset_line"?: int >= 0,
 "max_lines"?: int 1..2000, "grep"?: string(0..2000), "ready_pattern"?: string(1..200),
 "ready_timeout_s"?: int 1..120 (default 30), "tail_lines"?: int 1..500 (default 100),
 "since_offset"?: int >= 0}
```

`run` returns:

```json
{"ok": bool, "run_id": string, "exit_code": int|null, "duration_ms": int, "cwd": string, "output": string,
 "timed_out": bool, "stopped": bool,
 "refused"?: string, "error"?: string, "truncated_bytes"?: int,
 "output_truncated_bytes"?: int, "output_omitted_bytes"?: int, "hint"?: string,
 "sensitive_sections_omitted"?: int, "background"?: true, "job_id"?: string, "log_path"?: string,
 "structured"?: {"kind": string, "passed": int|null, "failed": int|null,
   "errors": [{"file": string, "line": int, "column": int|null, "message": string}],
   "summary": string}}
```

How `output` is built (Ruling 62h):
1. The source is `shell.done.output` only, never the streamed chunks. Without it (no
   `shell.done`, or one without a valid `output`), `output` is exactly
   `The app didn't return this command's output. Exit status: <n|none>.`
2. If the assessment has `output_filter == "git_sensitive"` (Ruling 59),
   `filter_git_output` runs (it reads past colour codes itself), and its omitted count
   is reported. If the filter is unavailable, the output is withheld. If the wire
   gap flag is set or malformed, output is withheld: a missing section header could
   otherwise expose a sensitive file's body. The result requests a narrower diff/log.
3. Then `redact()`: control sequences stripped and every secret masked (§3.2.1).
   This complete filtered/redacted text is also retained in the per-chat cache (§6.1).
   Missing or withheld output is never cached. For legacy overflow, only the safe
   displayed portions below are retained, not the cut buffer edges.
4. Then `select_for_model(30_000)`: keep the first 40 and last 120 LF-delimited lines,
   then errors/file:line diagnostics with two context lines, then warnings if budget
   remains, all in source order. Gaps read `… [lines A–B omitted] …`; line numbers
   refer to this already-redacted selection input. Oversized mandatory lines keep
   their two ends around character-count markers. Tiny budgets which cannot fit the
   mandatory lines and markers retain only a bounded prefix. The model text never
   exceeds 30,000 characters. Oversized legacy payloads retain the previous safe
   prefix-only section filter or independently redacted head/tail behavior.
5. For foreground runs with valid, non-withheld output, `parse_tool_output(command,
   output, exit_code)` optionally adds `structured`. Its only input text is the exact
   final `output` from step 4. It never reads the drawer, raw capture, files, or audit.
   It recognises pytest (quiet and xdist), unittest, Jest/Vitest, Go tests, Cargo
   tests/builds, Swift builds and both test runners, TypeScript, ESLint, mypy, Ruff,
   GCC/Clang and make. Executable names take precedence; distinct output signatures
   also recognise wrappers. Large signature probes use the head/footer; diagnostic
   extraction scans the available text. At most 50 unique diagnostics are returned,
   each with a message of at most 2,000 characters. A missing location is `line: 0`,
   `column: null` (and `file: ""` if unavailable). Counts stay `null` when absent or
   incomplete; compiler/linter counts are always `null`. Pytest `failed` includes
   reported setup/collection errors; Swift counts tests, not assertion/issue totals.
   Selection can remove summaries or details, so this is a best-effort explanation,
   never authority for permissions or a replacement for the actual exit status.

Example `structured` value from a failing pytest run:

<!-- example: shell.structured -->
```json
{"kind":"pytest","passed":1,"failed":1,"errors":[{"file":"test_example.py","line":5,"column":null,"message":"test_wrong: assert (1 + 1) == 3"}],"summary":"pytest: 1 passed, 1 failed; 1 diagnostics shown; exit 1"}
```

App-supplied text (`refused`, `hint`, `error`) is redacted and capped at 2,000 characters
before it reaches the model or the card summary.

Refusals, Plan Mode blocks, owner denials, missing capabilities and audit failures return
`{"ok": false, "run_id": <unique id>, "output": <message>}` and send nothing to the app.
The run ID matches its audit decision even when nothing executes.

Before any card the
backend refuses (Ruling 82a) a command with a character outside the shared command-text
rule (`grant_rules.json` "command_text": CRLF is normalised to LF; C0 but tab/LF, a bare CR,
DEL, C1, bidi controls and U+2028/2029 are refused; emoji joiners and variation selectors
are fine), and (Ruling 82b) a foreground command that ends a pipeline with `&` or runs
`nohup`/`setsid`/`disown` that no `wait` surely waits for ("Background processes are
killed when the command ends; use background: true."; computer use refuses it too). The
check reads the command with the app's bash 3.2 token rules (82b addendum, 85d): text in
single, double or `$'…'` quotes, a `#` comment and a here-document body (`<<WORD`/`<<-WORD`,
the delimiter quoted or not) are never job control, so `cat > f <<'EOF'` with "Tom & Jerry"
in its body, `# &amp;` or `python3 -c 'print(5 & 3)'` get an ordinary card. `$((…))`,
`((…))`, `$[…]` and `${…}` are one word (a `<<` in them is a shift, never a here-document);
`$(…)`, backticks and `<(…)` are read as commands of their own, also inside double quotes
and in an expanding here-document body, so a job hidden there is found. The check may
over-refuse but never misses a job (Ruling 85d): text it can't follow (an unterminated
quote, say) gets a raw scan in which any `&` outside `&&`, `&>`, `>&`, `<&` and `|&`, and
any `nohup`/`setsid`/`disown`, is job control. `wait` excuses a job only as a bare `wait`
command at the top level, later in the same list (the same line, which bash parses whole
before running), after `;` or `&` and not in a pipeline, with nothing in that list that can
end it early (`exit`, `exec`, `kill`, a `${x:?}` or arithmetic that can fail, …) and no
shell changer anywhere (`set`, `shopt`, a function, …); the job must be in the shell's own
job table (not in `( )`, a pipeline or a backgrounded compound, not disowned). So
`a & b; wait` and `for f in *; do x "$f" & done; wait` run, while `a & false && wait` and a
`wait` on the next line are refused. An unanswered card
(Ruling 82d) gives "The owner didn't answer in time; the command didn't run. Ask again only
if it's still needed." A card that couldn't be shown (not delivered, or the connection
failed: 82d addendum) gives "The approval couldn't be shown (the app isn't connected); the
command didn't run." A command the owner denied is auto-denied, with no new card, for
the rest of that prompt (Ruling 76c); a timeout or an undelivered card never is.

### 6.1 Saved output

`{"action":"output","run_id":"shell-…","offset_line":0,"max_lines":200,"grep":"literal"}`
reads this chat's recent output without executing any command or requesting approval.
The in-memory cache holds at most 20 runs and 4,000,000 UTF-8 bytes per run, evicting
the oldest stored run; reads do not extend retention. A larger redacted input retains
only a valid UTF-8 prefix. Chat end, disconnect and connection takeover discard access
to the old cache. Unknown, evicted, missing-output and withheld-output runs return a
clear `ok:false` response. A run ID from another chat cannot retrieve its output.

Offsets are zero-based LF-delimited line indexes. `max_lines` defaults to 200 and
is limited to 2,000. `grep`, when present, is a case-sensitive literal substring
of at most 2,000 characters; it is never compiled as a regex. Filtering precedes
paging, so `total_lines` and `next_offset_line` refer to matching lines. Without
`grep` they refer to all retained lines. A final unterminated line counts as a line;
a trailing LF does not add an extra empty line. The page can exceed the initial
30,000-character run result, but remains bounded by the retained 4 MB. It cannot
recover raw bytes or line ranges already omitted by the app's wire selection.

<!-- example: shell.output.result -->
```json
{"ok":true,"run_id":"shell-example","output":"two\nthree\n","total_lines":4,"offset_line":1,"next_offset_line":3}
```

### 6.2 Read-only batches

`{"action":"run_many","commands":["pwd","ls"]}` accepts 1–8 commands. Before any
execution, every command and the prefixes that can change cwd must be confidently
read-only and need no approval under the normal planner. Otherwise the whole batch
is refused and names the first unsafe command. An exact always-allow entry never
makes a risky command eligible for a batch.

The batch holds the session lock through preflight and sequential execution. Each
command is reclassified against the actual reported cwd/PATH before its own normal
`shell.run`; prefixes are never executed. Changed conditions cause a refusal, never
an approval fallback. The result is `{"ok":bool,"results":[<run result>,…],"output":string}`
in input order, with a unique run ID and the normal decision/done audit pair per
executed command. Ordinary nonzero exits do not stop later read-only commands.
Owner Stop, timeout, missing execution state, chat end, disconnect or session
replacement prevent the remaining commands; their results explicitly say "Not run".
The session client rejects an old session object before sending any new command.

### 6.3 Background readiness and logs

A background run may include `ready_pattern` (non-empty regex, at most 200
characters) and `ready_timeout_s` (1–120, default 30). These options are rejected
before launch unless `background` is true. Readiness checks the redacted log via
ordinary sandboxed `shell.run` reads, with the original command's sensitive-section
filter. Regex matching runs off the event loop with an enforced 25 ms engine CPU
budget. A pattern that exhausts that budget returns a clear error; it never switches
to an unbounded matcher. Patterns are hashed in audit records.

The result has `ready: true` when matched, or `ready: false` with a truthful summary
on exit, timeout, unreadable/oversized log or pattern timeout. If the job ended,
`exit_code`/`signal` and its redacted tail accompany the result. Readiness timeout
leaves the job tracked and running; prompt cancellation requests Stop for that job.
The normal background approval remains mandatory. `python[3] -[u] -m http.server`
is explicitly classified as network use, so the owner must approve its bind.

`{"action":"logs","job_id":"…","tail_lines":100,"since_offset":0}` reads the
job's log through a card-less, network-denied fixed `/usr/bin/perl` byte reader in
 the existing sandbox. The app reports the original `log_device`/`log_inode` in
`shell.done`; these are transport metadata, never model-selected. The reader opens
with `O_NOFOLLOW|O_NONBLOCK` and checks the descriptor's device, inode, owner,
regular-file type and single link before reading. Missing identity fails closed.
The backend includes `log_read_job_id` on this normal `shell.run`. The app
refuses an unknown/expired/replaced log and retains its original descriptor until
that read finishes, preventing inode recycling even during retention eviction.
This field grants no extra filesystem or network access and cannot accompany a
background, privileged, network, open, extra-write or git-argv run.
No backend file read, arbitrary model path or new privilege is introduced. Filtering
and redaction happen on the complete capture before paging. `tail_lines` is 1–500
(default 100). Without `since_offset`, return the tail; with it, return up to that
many lines from the zero-based offset in the **redacted snapshot**, plus `offset`,
`next_offset`, `total_lines` and `log_reset`. Offsets are not raw-file byte offsets. A live job's unfinished final line is
returned but not advanced past, so a subsequent append is replayed without loss.
If a snapshot shrank below the requested offset, `log_reset` is true. Capture gaps,
raw truncation or unavailable filtering fail closed instead of returning misleading
continuous offsets or partially filtered text. Call `logs` again with offset 0 after
a reset. Logs must fit the 4 MB contiguous wire capture. Rotation can happen between reads;
`log_reset` detects an observed shrink, not every rotation or rewrite. Offsets are
best-effort snapshot cursors, not a lossless stream across rotation.

Each chat is limited to 50 live background jobs; new launches are refused at the
limit without discarding existing Stop authority. Chat end/disconnect terminates
owned jobs and removes their temporary logs. No application launch is needed to
test these paths.

## 7. Audit

Event `shell`, never the command text and never output:

- `phase: "decision"`, written before anything is sent. Fields:
  - `request_id`, `session_id`, `run_id`;
  - `command_sha256`, `command_chars`;
  - `decision`: `auto_read_only`, `allow_store`, `once`, `always`, `deny`,
    `refused`, `plan_mode_blocked`, `no_engine`, `classifier_error`, `batch_refused`,
    `batch_revalidation_refused`, `batch_stopped`,
    `timeout` (Ruling 82d: the card went unanswered; never sticky), `undelivered` (82d
    addendum: the card couldn't be shown; never sticky), `sticky_deny`
    (Ruling 76c: the owner denied this exact command earlier in the same prompt, so it was
    auto-denied with no new card);
  - `read_only`, `confident`, `network`, `sudo`;
  - `outside_writes` and `extra_write_paths` (counts);
  - `background`, `timeout_s`.
- The decision record fails closed: if it can't be written, the command is not run and
  the model is told why. The `done` record is best effort.
- `phase: "done"`. Fields: `outcome` (`completed`, `timeout`, `stopped`, `refused`,
  `error`, `disconnected` (Ruling 76f) or `cancelled` (M1: the prompt was cancelled while
  the run was waiting; written best effort before the cancel goes on)), `run_id`,
  `command_sha256`, `exit_code`, `duration_ms`,
  `timed_out`, `stopped`, `refused` (bool), `error` (bool), `output_returned` (bool:
  whether `shell.done.output` was valid), `output_chars`, `output_truncated_bytes`.
  Never the output text, raw or redacted.

Outside the tool, the audit logger's `log_tool_call`, `log_validation_fail` and
`log_error` (the CLI one-shot path) replace a `shell` command argument with
`command_sha256` and `command_chars`. Batch `commands` contain these metadata
objects, never command text. All free-text arguments, including `grep`, readiness
patterns and model-supplied run/job IDs, become hashes/lengths. Only recognized
actions and valid boolean/integer metadata remain in clear. Malformed known fields
are hashed; unknown field names and values are hashed together as `extra_arguments`.
The shell tool's own server-generated audit correlation IDs remain unchanged.
Shell validation/exception messages are hashed because they can echo
rejected values or output. The backend's schema-warning log records only the error
class for shell calls; repair feedback still reaches the requesting model. Audit
history, encryption and chaining are unchanged.


### Experimental host-scoped shell networking

`AI_AGENT_SHELL_HOST_SCOPED_NETWORK=1` (also `true` or `yes`) enables this backend
experiment. It is **off by default**. Existing per-command classification, read-only
proofs, approval/deny/always rules, and audit-before-act remain in place. For a
network-approved run, the card lists exact destination hosts. When enabled, an
unknown/dynamic destination, unsupported network command or unavailable proxy is
refused with an explanation; there is **no whole-network fallback or retry**.
This intentionally supersedes Task 11's original unknown-host fallback per the
owner's later instruction. Leave the flag off to retain today's networking policy.

Inference covers pip/pip3/uv (pypi.org, files.pythonhosted.org), npm/pnpm/yarn
(registry.npmjs.org), cargo (crates.io, static.crates.io, index.crates.io), go
(proxy.golang.org, sum.golang.org), brew (formulae.brew.sh, ghcr.io), a plain
`git clone https://host/...`, and literal HTTP(S) curl/wget URLs. Exact hosts only:
no wildcard/subdomain grant. Registry mirrors, additional download/redirect hosts,
SSH, dynamic URLs, servers and unknown wrappers are not automatically granted.
Programs that ignore proxy variables fail under the sandbox with a proxy hint.
Only commands already classified as network-using receive the capability. Opaque
executable paths stay network-disabled. For a virtualenv, an explicit literal
`PATH=/approved/project/venv/bin:/usr/bin:/bin pip download ...` selects pip while
retaining the normal environment-change/program approval; no read-only proof is added.
No environment/cache/batch change extends the read-only fast path.

The per-run proxy binds a random IPv4 loopback port and uses a fresh 192-bit
credential. Seatbelt accepts `localhost:<port>` rather than numeric loopback;
the backend reserves the same IPv6 loopback port without listening so an unrelated
IPv6 service cannot occupy that allowed endpoint. Both reservations must succeed.
Native parsing **and execution** validate the canonical URL
`http://shell:aia-proxy-<48 lowercase hex>@127.0.0.1:<port>` and all eight bindings.
No app opening or unsandboxed privileged run may carry this capability. The
sandbox denies inbound networking and every other outbound port; DNS Mach access
is not granted. Environment values never carry to the next run.

The proxy imports browse_web's resolver, public-IP checks and numeric-IP connector.
Every GET/HEAD/CONNECT checks the approved host before DNS and vets every DNS answer
against private/reserved/metadata ranges before numeric dialing. A redirect must
pass another host check. Invalid credentials/requests return 403, never a 407
password challenge. Plain HTTP forwards no proxy credential and accepts only GET
and HEAD. CONNECT tunnels opaque TLS: this is a **destination-host restriction**,
not a destination-port restriction, TLS SNI/HTTP Host inspection, payload filtering or a guarantee against
multi-tenant services on an approved IP. Tools remain responsible for TLS certificate
verification. No new trustd or system credential services are exposed.

Limits are 32 approved hosts, 512 authenticated requests, 128 MiB per connection,
512 MiB total and 120 seconds per connection. Backpressure bounds accepted clients
to 131; listen backlog is 100. Exceeding limits fails closed. These are shell-specific
budgets; browser-proxy defaults are unchanged. A background job retains its proxy
until exit/Stop/chat end/disconnect/replacement; native job snapshots normally
report exit within one second. Foreground return/error/cancellation closes and
drains it. Session revocation closes the listener synchronously before async drain.

Credentials are confined to this capability's lifetime and injected environment.
They are absent from command/audit metadata. Shared Python/Swift output rules mask
canonical URLs, authorization headers and bare `aia-proxy-…` tokens, including
stream boundaries. Arbitrary transformations of an environment secret are not a
DLP boundary; a process can read its own capability. Approval is still required.
