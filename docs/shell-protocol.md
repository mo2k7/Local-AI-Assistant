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
| `extra_write_paths` | [string] | Absolute, symlink-resolved paths the profile re-allows for this run only. These are owner-approved outside-folder writes, `<dest>/.git` for a new repository (Rulings 48/57), or `<gitdir>/config` for a command that writes the repository's git config (Rulings 60/60b/60c/67, checked against real git: `git config` writes, including `-f`/`--file` naming the repository's config; `git remote add/rename/remove/rm/set-url/set-branches`; `git branch` renaming, copying or deleting a branch (always rewrites the file) or changing its upstream or description; a new branch (`git branch`, `checkout -b/-B`, `switch -c/-C`, `--track`) only when tracking is configured: `--track`/`-t`/`--track=direct`, `--track=inherit` from a branch that has an upstream, or `branch.autoSetupMerge` (`-c`, repo, global) `always`, `inherit` (start has an upstream), `simple` (remote start of the same name) or the default `true` (remote-tracking start), never with `--no-track`; checkout/switch's remote-branch guess only when some `refs/remotes/<remote>/<name>` exists; `git push -u`; `git pull --set-upstream`; `git fetch --set-upstream` or `--filter`; `git maintenance register/start`; `git submodule init/sync/deinit/set-url/add/update --init`; `git worktree add`; `git sparse-checkout init/set` (config and `<gitdir>/info`) and `add` (`<gitdir>/info`)). When the repository can't be determined (unknown cwd, `--git-dir`), the command gets an ordinary card without these paths and a reason saying so; it is never refused for that. Plain branch creation writes refs only and gets an ordinary card. |
| `allow_network` | bool | Network allowed for this run. True only when the approved assessment has `network=True`. |
| `allow_open` | bool | LaunchServices allowed for this run (an approved `open`, Ruling 27). |
| `privileged` | bool | A sudo run. True if and only if `privileged_argv` is non-empty. |
| `privileged_argv` | [string] | `["sudo", "-k", program, …args]`, or empty (Ruling 47). |
| `env_overrides` | {string: string} | Environment variables for this run. Apply every key; they win over the session environment. Sent only with a hardened read-only git command (for example `GIT_NO_LAZY_FETCH=1`, `GIT_LITERAL_PATHSPECS=0`). |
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
- for a privileged run: require `privileged_argv[:2] == ["sudo", "-k"]`, ignore
  `command`, and exec `/usr/bin/sudo -k -- privileged_argv[2:]` directly. No shell, no
  sandbox (sudo can't exec under it), a clean environment plus the cwd, the session's
  timeout, output caps and redaction (Ruling 26);
- apply every `env_overrides` key to that run;
- send `shell.output` chunks (the drawer's live view) and then exactly one `shell.done`
  for this `run_id`, carrying `output`: the model's text (§3.2, Ruling 62h).

### 2.2 `shell.stop`

`{run_id, session_id}`. Stop that run, or the background job it started: SIGTERM to
the group, then SIGKILL after the grace period. The app then still sends the run's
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

`{run_id, exit_code, duration_ms, cwd, timed_out, stopped, refused, truncated_bytes, output, output_truncated_bytes, path?, hint?, background_pid?, log_path?}`

| Field | Type | Meaning |
|---|---|---|
| `exit_code` | int or null | null when there is none (killed, refused, background). |
| `duration_ms` | int ≥ 0 | |
| `cwd` | string | The session cwd after the command. Absolute; anything else is ignored. The backend classifies the next command against it. |
| `timed_out` / `stopped` | bool | `true` only when the JSON value is `true`. |
| `refused` | string or null | The app refused or ended the run, e.g. `"Interactive prompt detected"`. |
| `truncated_bytes` | int ≥ 0 | Bytes the engine dropped past its own output cap. |
| `output` | string | **Required (Ruling 62h).** The model's text: the app's one redaction pass over the run's **raw** captured output, made at the end of the run (below). Never built from the drawer stream. `""` when the command printed nothing. |
| `output_truncated_bytes` | int ≥ 0 | Raw bytes the app left out of `output` (past the output cap). |
| `path` | string | **Required from S4b.** The PATH the session will use for its next command. If it is missing after a command that could change the environment, the backend treats the PATH as unknown, and every read-only command then needs a card (Ruling 58). |
| `hint` | string | E.g. the TCC hint for `Operation not permitted` under Desktop, Documents or Downloads. |
| `background_pid` | int | Background runs: the job's pid. |
| `log_path` | string | Background runs: where the job's output goes. |

Only the first `shell.done` for a waiting run counts. Malformed fields are coerced
safely: a wrong type becomes null, `0` or `false`.

**How the app makes `output`** (Ruling 62h). It keeps the run's raw output, bounded by
the engine's output cap, and at the end of the run:
1. decodes it once as UTF-8 (invalid bytes become U+FFFD);
2. strips terminal control sequences and runs the full redactor once over the whole
   text (`secrets.json`, no streaming state), in the order of §3.2.1: a lone `\r`
   overwrite is collapsed only after masking (Ruling 62i);
3. adds its truncation markers after redaction.

**What the backend does with it.** It accepts `output` only when it is a JSON string.
It keeps the first and the last 200,000 characters of it, plus a total count (the middle
is dropped). It then strips control sequences and redacts again and caps it (§6). If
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

#### 3.2.1 Control sequences and redaction (Rulings 62h, 62i)

Both sides strip these before redaction (backend: `redact.redact`, which also handles
`refused`, `hint` and `error` text). An escape right before or inside a token would
otherwise split it, or glue a letter to it, and no pattern would match.

| Removed | Form |
|---|---|
| CSI | `ESC [` parameters, intermediates, final byte; also partial (no final byte) |
| OSC, DCS, SOS, PM, APC | `ESC ]`, `ESC P`, `ESC X`, `ESC ^`, `ESC _` up to BEL or ST (`ESC \`). Its **whole line** becomes `[control sequence removed]` when it is unterminated (cut by CR, LF, CAN, SUB, ESC or an 8-bit introducer, or the end of the text), longer than 2,048 characters, or inside a word (a visible character right before it and right after it) |
| Charset designations and other nF escapes | `ESC ( X`, `ESC ) X`, `ESC * X`, `ESC + X`, `ESC # 8`…: `ESC`, bytes 0x20–0x2F, one byte 0x30–0x7E; also partial |
| Other two-character escapes | `ESC 7`/`ESC 8`, `ESC =`/`ESC >`, `ESC c`, `ESC M`…: `ESC` and one byte 0x30–0x7E |
| 8-bit forms | CSI `0x9B…`; strings introduced by `0x90`, `0x98`, `0x9D`, `0x9E`, `0x9F` (same rules as above) |
| Controls | Every C0 control except `\n`, `\t` and `\r`, DEL and C1 controls (a lone ESC included) |

Removing a sequence can join an ESC left in front of it with the text after it into a
new sequence, so the escape pass repeats while one is left (at most 8 passes). Then
`\r\n` becomes `\n`. Stripping never changes the number of lines.

The order (backend `redact`, Ruling 62i):
1. **Lines whose secret a sequence touched.** The patterns also run on lenient views
   of every line that holds a removed sequence: the sequence dropped but its final
   byte kept when it is a letter (`ESC [` took the token's first letter), and, for a
   sequence right after a visible character, all but its `ESC`, all but its first two
   characters, or what follows a CSI's parameters (`sk ESC ( -ant`: the escape took
   `-a`). When a secret found there has a removed sequence inside its masked part, or
   the view kept a letter or a separator of it from a sequence, that whole line
   becomes `[REDACTED:<pattern>]`.
2. Strip as above. A lone `\r` stays for now.
3. **Every pattern**, in file order. Across a lone `\r` each one also runs on two
   views: `\r` removed (a token cut by `\r` is whole again) and `\r` read as a line
   break (an overwritten `-----BEGIN … PRIVATE KEY-----`, `Bearer ` or
   `AWS_SECRET_ACCESS_KEY=` still anchors the value after it). A match is masked in
   the text itself.
4. **Then** each `\r`-overwritten line keeps its last non-empty segment, as a terminal
   shows it. Masking first means an overwrite can never hide a secret's anchor.

Residual: a malformed escape inside a token whose parameters took the token's digits
(`ESC [1;` before `234…`), or two different malformed escapes in one token, can still
leave an exact-length token (an AWS key id, a Google API key) unmatched; a randomized
test of 20,000 such tokens leaves under 1% partly visible. Complete escapes, `\r`
overwrites and over-long or unterminated strings leave none.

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
{"action": "run" | "jobs" | "stop", "command"?: string(1..8000), "timeout_s"?: int 1..1800 (default 120), "background"?: bool, "job_id"?: string}
```

`run` returns:

```json
{"ok": bool, "exit_code": int|null, "duration_ms": int, "cwd": string, "output": string,
 "timed_out": bool, "stopped": bool,
 "refused"?: string, "error"?: string, "truncated_bytes"?: int,
 "output_truncated_bytes"?: int, "hint"?: string,
 "sensitive_sections_omitted"?: int, "background"?: true, "job_id"?: string, "log_path"?: string}
```

How `output` is built (Ruling 62h):
1. The source is `shell.done.output` only, never the streamed chunks. Without it (no
   `shell.done`, or one without a valid `output`), `output` is exactly
   `The app didn't return this command's output. Exit status: <n|none>.`
2. If the assessment has `output_filter == "git_sensitive"` (Ruling 59),
   `filter_git_output` runs (it reads past colour codes itself), and its omitted count
   is reported. If the filter is unavailable, the output is withheld.
3. Then `redact()`: control sequences stripped and every secret masked (§3.2.1).
4. Then `cap_output(30_000)`: head plus tail around an omitted-characters marker. If the
   200,000-character bound cut the middle, the two kept ends are redacted on their own.

App-supplied text (`refused`, `hint`, `error`) is redacted and capped at 2,000 characters
before it reaches the model or the card summary.

Refusals, Plan Mode blocks, owner denials, missing capabilities and audit failures return
`{"ok": false, "output": <message>}` and send nothing to the app.

## 7. Audit

Event `shell`, never the command text and never output:

- `phase: "decision"`, written before anything is sent. Fields:
  - `request_id`, `session_id`, `run_id`;
  - `command_sha256`, `command_chars`;
  - `decision`: `auto_read_only`, `allow_store`, `once`, `always`, `deny`,
    `refused`, `plan_mode_blocked`, `no_engine` or `classifier_error`;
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
`command_sha256` and `command_chars`.
