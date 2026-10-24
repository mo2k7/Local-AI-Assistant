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
| `command` | string | What to run, exactly: the normalised command, or the classifier's hardened git form. For a privileged run it is `shlex.join(privileged_argv)` and is for display only. |
| `timeout_s` | int 1–1800 | Stop the foreground command after this many seconds. For a background run it limits only the start, not the job. |
| `background` | bool | Run as a background job (`command &`) and report `shell.done` as soon as it has started. |
| `extra_write_paths` | [string] | Absolute, symlink-resolved paths the profile re-allows for this run only (least privilege, Ruling 77: a copy, move, link or install into an existing folder names `<dir>/<basename(src)>` per source, never the folder; an extract (`tar -x -C`, `unzip -d`) or `git clone` target is a folder grant only when it doesn't exist yet or is a plain unprotected folder; a grant that would cover home or the system is refused with a hint; `~` is expanded). These are owner-approved outside-folder writes, `<dest>/.git` for a new repository (Rulings 48/57), or `<gitdir>/config` for a command that writes the repository's git config (Rulings 60/60b/60c/67, checked against real git: `git config` writes, including `-f`/`--file` naming the repository's config; `git remote add/rename/remove/rm/set-url/set-branches`; `git branch` renaming, copying or deleting a branch (always rewrites the file) or changing its upstream or description; a new branch (`git branch`, `checkout -b/-B`, `switch -c/-C`, `--track`) only when tracking is configured: `--track`/`-t`/`--track=direct`, `--track=inherit` from a branch that has an upstream, or `branch.autoSetupMerge` (`-c`, repo, global) `always`, `inherit` (start has an upstream), `simple` (remote start of the same name) or the default `true` (remote-tracking start), never with `--no-track`; checkout/switch's remote-branch guess only when some `refs/remotes/<remote>/<name>` exists; `git push -u`; `git pull --set-upstream`; `git fetch --set-upstream` or `--filter`; `git maintenance register/start`; `git submodule init/sync/deinit/set-url/add/update --init`; `git worktree add`; `git sparse-checkout init/set` (config and `<gitdir>/info`) and `add` (`<gitdir>/info`), which get no grant at all since Ruling 77j). When the repository can't be determined (unknown cwd, `--git-dir`), the command gets an ordinary card without these paths and a reason saying so; it is never refused for that. Plain branch creation writes refs only and gets an ordinary card. |
| `allow_network` | bool | Network allowed for this run. True only when the approved assessment has `network=True`. |
| `allow_open` | bool | LaunchServices allowed for this run (an approved `open`, Ruling 27). |
| `privileged` | bool | A sudo run. True if and only if `privileged_argv` is non-empty. |
| `privileged_argv` | [string] | `["sudo", "-k", program, …args]`, or empty (Ruling 47). |
| `git_argv` | [string] | Ruling 77f: `["git", "init"\|"clone", safe options…, (absolute local source or https URL,) absolute destination]` for the one kind of run that may create a `.git`, or empty. The app runs it WITHOUT a shell, as argv, still under `sandbox-exec`, with git resolved from the base PATH and forced hardening prepended (`-c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.allow=never -c protocol.https.allow=always`, `-c protocol.file.allow=user` only for a local source inside `allowed_roots`, `--template=`, and `--no-recurse-submodules` for a clone). It re-validates the argv (only `-q`/`--quiet`, `-b`/`--initial-branch`; for a clone `-q`, `-b`/`--branch`, `--depth`, `--single-branch`, `-o`/`--origin`), refuses a clone whose destination exists or an init whose `.git` exists, and refuses `background`. `extra_write_paths` must name exactly the destination's `.git` (and the destination for a clone or a new folder). Ruling 77g: an existing repository's protected `<gitdir>/config` is likewise written ONLY by one simple git command sent as `git_argv` (`config`, `remote`, `branch`, `checkout`, `switch`, `submodule`, `fetch`, `push`, `pull`; Ruling 77j removed `sparse-checkout`), run with `-c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.ext.allow=never -c protocol.fd.allow=never`. Ruling 77h: each subcommand has an exact option table (flags, value-taking options as `--opt value` or `--opt=value`, allowed verbs, a positional limit), shared by the backend (`command_parts.GIT_CONFIG_TABLES`) and the app (`ShellSession.gitConfigTables`) and pinned by `grant_rules.json` `git_config_argv` plus a fuzz on both sides; anything outside it (`--upload-pack`, `--receive-pack`, `--exec`, `-u` for fetch/pull, `-c`, `--template`, `--recurse-submodules`, `submodule foreach/update/add`, `--file`/`--global`, `maintenance`, …) gets no grant. A `git config` write must use a key from the shared allowlist (`tests/fixtures/shell/grant_rules.json`: `user.*`, `init.defaultBranch`, `pull.rebase`/`ff`, `push.default`/`autoSetupRemote`, `fetch.prune`, `core.autocrlf`/`eol`, `merge.conflictStyle`, `rerere.enabled`, `rebase.autoStash`, `diff.renames`, `log.date`, `color.*`, `branch.<n>.{remote,merge,rebase,description}`, `remote.<n>.{url,pushurl,fetch,prune,tagOpt}`), and no argument may contain `::` (`ext::`/`fd::`). Ruling 77j (M1): a remote it records (`remote add`/`set-url`, `remote.<n>.url`/`pushurl`, `submodule set-url`) must be `https://`, `ssh://`, `user@host:path`, or an absolute or `file://` path inside `allowed_roots`; where git takes a repository (`fetch`/`push`/`pull`, `branch.<n>.remote`) a plain remote name is fine too (shared rule `grant_rules.json` `git_remote_argv`). Any other command needing that config gets no grant. |
| `env_overrides` | {string: string} | Environment variables for this run only. Apply every key; they win over the session environment. Sent only with a hardened read-only git command, and only the classifier's git hardening keys (`GIT_NO_LAZY_FETCH`, `GIT_LITERAL_PATHSPECS`, `GIT_GLOB_PATHSPECS`, `GIT_NOGLOB_PATHSPECS`) with single-line values of at most 4 KB. The app refuses a run with any other key or value (fail closed). |
| `base_path` | string | The session's base PATH (Ruling 46). See below. |
| `allowed_roots` | [string] | The folders the sandbox lets commands write. These are the same roots the backend classified against. |
| `home` | string | The owner's home folder (the initial cwd). |
| `cwd` | string | Informational: the directory the backend classified the command against (its view of the session cwd). |

The base PATH is `$(xcode-select -p)/usr/bin` (skipped if absent), then
`/usr/bin:/bin:/usr/sbin:/sbin`, then the owner's PATH entries that exist and that the
shell can't write (not inside `allowed_roots` or a shared temp folder, except sandbox-denied
`~/.*` and `~/Library`). It is resolved once at backend startup.

**The app MUST:**
- create the session's shell on the first `shell.run` for a `session_id`, using
  `allowed_roots`, `home` and `base_path`;
- run `command` with `/bin/bash` under the default sandbox profile, plus only what
  `extra_write_paths`, `allow_network` and `allow_open` re-allow for this one run;
- inside any `.git` (any case), deny every write except the ALLOWLIST of what ordinary
  git work writes, and allow that only inside a writable folder (an allowed root, the
  session's temp folder, or a folder grant): the folders `objects`, `refs`, `logs`,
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
- grant an `extra_write_paths` entry that is a folder, or doesn't exist yet, as a subtree
  and an existing file exactly, then emit the protected-path denies and the `.git`
  allowlist again (home dotfiles and dot-folders, `~/.ssh`, `~/.config`, `~/Library`,
  the `.git` entry and everything in it but the allowlist, `.envrc`/`.direnv`), so a
  grant never re-opens anything protected beneath it; refuse any entry inside a `.git`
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
  timeout, output caps and redaction (Ruling 26);
- apply every `env_overrides` key to that run (and refuse a run whose keys aren't the git
  hardening set above);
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

## 3. App → backend RPCs

These are ordinary JSON-RPC requests. The backend always answers
`{"type": "result", "result": {"content": "ok"}}`, even when it drops the message. A message
is dropped when:
- its run is unknown or already finished;
- it comes from a connection other than the one the run was sent to;
- its `seq` is not greater than the last one;
- it arrives after `shell.done`.

The run messages (`shell.output`, `shell.done`, `shell.stop`, `shell.jobs`) answer runs
the backend started, so the per-connection IPC rate limit (30 requests per 10 s by
default) neither counts nor refuses them. The Settings RPCs (§3.5) stay limited.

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

`{run_id, exit_code, duration_ms, cwd, timed_out, stopped, refused, truncated_bytes, output, output_truncated_bytes, output_has_gaps?, output_omitted_bytes?, path?, hint?, background_pid?, log_path?}`

| Field | Type | Meaning |
|---|---|---|
| `exit_code` | int or null | null when there is none (killed, refused, background). |
| `duration_ms` | int ≥ 0 | |
| `cwd` | string | The session cwd after the command. Absolute; anything else is ignored. The backend classifies the next command against it. |
| `timed_out` / `stopped` | bool | `true` only when the JSON value is `true`. |
| `refused` | string or null | The app refused or ended the run, e.g. `"Interactive prompt detected"`. |
| `truncated_bytes` | int ≥ 0 | Raw bytes past the drawer's 1 MiB cap; independent of model capture. |
| `output` | string | **Required (Ruling 62h).** The model's text: the app's one redaction pass over the run's **raw** captured output, made at the end of the run (below). Never built from the drawer stream. `""` when the command printed nothing. |
| `output_truncated_bytes` | int ≥ 0 | Raw bytes past the model's 32 MiB capture cap, plus any incomplete cut line discarded before redaction. |
| `output_has_gaps` | bool, optional | True when selection omitted any source text, including partial lines. Absent means legacy contiguous capture; a present value other than literal false fails closed for section filtering. |
| `output_omitted_bytes` | int ≥ 0, optional | Already-redacted UTF-8 bytes omitted by wire selection, excluding added markers. Distinct from the raw-byte counters. |
| `path` | string | **Required from S4b.** Every entry the session's next command's PATH is built from: the carried entries, in order, including ones that don't exist yet (the launch skips those, but one may appear later), then the base PATH. Never empty: the app leaves it out only when it knows no PATH at all (a refused run with no shell session and no usable `base_path`). If it is missing after a command that could change the environment, the backend treats the PATH as unknown, and every read-only command then needs a card (Ruling 58). |
| `hint` | string | E.g. the TCC hint for `Operation not permitted` under Desktop, Documents or Downloads. |
| `git_quarantined` | int, optional | Ruling 77e: new `.git` folders the run created that failed the post-run check (not a real directory inside its repository, a hook other than git's `*.sample` files, or a config key that runs a program) and that the app moved aside to `.git.quarantined-<timestamp>`; the notice is in `hint`. Audited as a count. |
| `background_pid` | int | Background runs: the job's pid. |
| `log_path` | string | Background runs: where the job's output goes. |

Only the first `shell.done` for a waiting run counts. Malformed fields are coerced
safely: a wrong type becomes null, `0` or `false`, except the fail-closed gap flag above.

**How the app makes `output`** (Ruling 62h). It keeps the run's raw output, bounded by
32 MiB (the drawer remains bounded to 1 MiB), and at the end of the run:
1. decodes it once as UTF-8 (invalid bytes become U+FFFD);
2. strips terminal control sequences and runs the full redactor once over the whole
   text (`secrets.json`, no streaming state), in the order of §3.2.1: a lone `\r`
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

A background run (`output` is what was printed before the job started, often empty):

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
  "log_path": "/Users/me/Library/Caches/com.aiagent.AIAgentApp/shell/jobs/shell-9a1b2c3d.log"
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

`{session_id, jobs: [{run_id, running, exit_code?}]}`. The app's complete list of that
session's background jobs, sent whenever it changes. Jobs the backend started that are
no longer listed are recorded as ended. This is what `action: "jobs"` reports to the
model.

### 3.5 Settings: `shell.allow_list`, `shell.allow_remove` (Rulings 3/13)

- `shell.allow_list {}` → `{"commands": [string]}`: the exact commands the owner chose
  "Always allow" for, oldest first.
- `shell.allow_remove {command}` → `{"removed": true, "commands": [...]}`. Revokes one
  exact command. Removing a command that isn't in the list is not an error.
- Error: `invalid_request` if `command` is not a non-empty string of at most 8,000
  characters, or if the list can't be saved.
- Nothing over IPC can add to the list. Only an owner's "Always allow" answer on a card
  can.

## 4. Timeouts, cancellation, disconnects (backend behaviour)

| Situation | What the backend does | What the model gets |
|---|---|---|
| No `shell.done` within `timeout_s + 15 s` (background: `30 s + 15 s`) | Sends `shell.stop` and waits 5 s more | A late `shell.done` is used, with `timed_out: true`. Otherwise `error` and `timed_out: true`. |
| The prompt is cancelled | Sends `shell.stop` | Nothing: the prompt is gone. |
| App disconnects mid-run | Drops the connection's sessions | `error: "The app disconnected…"`. |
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
| `title` | `"Run command"`. |
| `detail` | Exactly what runs: the normalised command, the hardened git form, or for sudo `sudo -k <argv…>` (`shlex.join`). |
| `reasons` | The classifier's reasons, plus as applicable: `creates a git repository`, `changes git configuration (.git/config)`, `allows writes to: <paths>` (at most 12 listed, then `and N more`; every path is still sent), `runs a program from your folders (<names>)`, `can't confirm which program runs (the shell's PATH is unknown)`, `opens apps or files (LaunchServices is allowed for this run)`, `runs up to N min`, `keeps running in the background until stopped or the chat ends`. |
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
{"action": "run" | "run_many" | "output" | "jobs" | "stop", "command"?: string(1..8000), "timeout_s"?: int 1..1800 (default 120), "background"?: bool, "job_id"?: string, "commands"?: [string(1..8000)](1..8), "run_id"?: string, "offset_line"?: int >= 0, "max_lines"?: int 1..2000, "grep"?: string(0..2000)}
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

## 7. Audit

Event `shell`, never the command text and never output:

- `phase: "decision"`, written before anything is sent. Fields:
  - `request_id`, `session_id`, `run_id`;
  - `command_sha256`, `command_chars`;
  - `decision`: `auto_read_only`, `allow_store`, `once`, `always`, `deny`,
    `refused`, `plan_mode_blocked`, `no_engine`, `classifier_error`, `batch_refused`,
    `batch_revalidation_refused` or `batch_stopped`;
  - `read_only`, `confident`, `network`, `sudo`;
  - `outside_writes` and `extra_write_paths` (counts);
  - `background`, `timeout_s`.
- The decision record fails closed: if it can't be written, the command is not run and
  the model is told why. The `done` record is best effort.
- `phase: "done"`. Fields: `run_id`, `command_sha256`, `exit_code`, `duration_ms`,
  `timed_out`, `stopped`, `refused` (bool), `error` (bool), `output_returned` (bool:
  whether `shell.done.output` was valid), `output_chars`, `output_truncated_bytes`.
  Never the output text, raw or redacted.

Outside the tool, the audit logger's `log_tool_call`, `log_validation_fail` and
`log_error` (the CLI one-shot path) replace a `shell` command argument with
`command_sha256` and `command_chars`. Batch `commands` contain these metadata
objects, never command text; malformed command values and `grep` also become
hashes/lengths. Shell validation/exception messages are hashed because they can echo
rejected values or output. The backend's schema-warning log records only the error
class for shell calls; repair feedback still reaches the requesting model. Audit
history, encryption and chaining are unchanged.
