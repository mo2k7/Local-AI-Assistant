# macOS AI Automation Agent

Privacy-first AI file-management assistant. Python backend (`agent_host/`) +
SwiftUI frontend (`ui/`), connected via WebSocket IPC. See `PROJECT_SUMMARY.md`
for deep context.

## Commands

```bash
poetry install                           # deps into in-project .venv (Python 3.13 required)
poetry run playwright install webkit      # browser for browse_web JS rendering
poetry env use python3.13 && poetry install   # recreate .venv if it breaks (see Environment)
poetry run pytest                        # run tests (coverage auto-enabled)
poetry run pytest -n 3                   # same suite on 3 workers (pytest-xdist); never more than 3 (16 GB RAM)
poetry run pytest tests/unit/test_X.py   # single file
poetry run ruff check .                  # lint
poetry run mypy agent_host               # type-check (tests/ and ui/ excluded)

./scripts/start_latest_app.sh            # fresh build + launch (one launcher; `help` lists commands)
./scripts/start_latest_app.sh frontend --assemble-only  # build, assemble, sign, verify; no launch
./scripts/start_latest_app.sh backend    # Python WebSocket backend only
./scripts/start_latest_app.sh stop       # stop this checkout's app and backend
./scripts/run_all.sh                     # stress harness (both sides)
./scripts/manage-daemon.sh {install|start|stop|status}  # launchd daemon (install renders the plist for this checkout)
```

## Architecture — Hexagonal Rings (STRICT)

Dependency direction is one-way and enforced by `tests/.../test_architecture_rules.py`:

```
contracts (Ring 0, zero deps)  →  core (Ring 1)  →  adapters (Ring 2)  →  infrastructure
```

- `agent_host/contracts/` — domain types + port Protocols. Never imports from core/adapters.
- `agent_host/core/` — orchestrator, use-cases, services. Depends only on contracts.
- `agent_host/adapters/` — concrete implementations (Gemini, SQLite, WebSocket, tools, modes). Catches infrastructure exceptions.
- `schemas/` — JSON Schemas; every tool input is validated before execution.

**Never break the ring**: if core needs something concrete, add a port in contracts and wire the adapter at composition root (`agent_host/main.py`).

## Security Invariants (Non-Negotiable)

The LLM is treated as an **untrusted principal**. Do not weaken these without explicit user direction:
- Path sandboxing via `allowed_roots` — never bypass `_path_security.py` checks.
- Always-blocked paths (D-07, `_path_security.py` `BlockedSet`): `~/.ssh`, `~/.gnupg`,
  `~/.aws`, `~/.config`, `~/.kube`, `~/.docker`, `~/.netrc`, `~/.git-credentials`,
  `~/Library`, `~/.local/share/ai-agent`, configured memory/audit stores, the backend install
  folder, its real Python environment and pinned `.env` are refused for every files
  read/find/change and prompt `input_paths`, before root checks, in lexical and resolved
  spellings with NFC/case folding. P0 preserves exactly the existing iCloud Drive and
  CloudStorage provider-folder exceptions (A-21); P3 replaces these with the explicit
  owner-managed list (A-3). Other store/install denies still win inside a cloud folder.
  No approval lifts this files boundary. Shared store parents deny only their state entries.
  The shell has its own sandbox (`SandboxProfile.swift`). Shell reads of blocked paths require
  a fresh card (WP0.1b/C1), including arguments, globs, directory changes and recursive entries;
  saved Always entries never approve them. Incomplete scans and unverifiable commands also
  require a fresh card.
  Shell read access is carded, not denied by the OS sandbox.
- Security flags come only from the launch process environment (A-17). Dotenv is pinned to
  the install folder and may set only explicitly allowlisted non-security keys; never search
  parent folders for `.env`, interpolate its values, or add writable directories to `sys.path`.
- Tool inputs validated against `schemas/*.json` — never route around `tools/executor.py`.
- `browse_web` enforces SSRF prevention (DNS-over-HTTPS, private-IP block, redirect audit). JS rendering runs WebKit
  behind a local SSRF proxy; WebRTC/sockets are removed in every realm and a startup canary refuses to render if
  WebKit exposes an unreviewed network global (after a Playwright upgrade, review and regenerate with
  `scripts/webkit_globals_allowlist.py --write`). `sandbox-exec` does NOT cover WebKit's XPC networking process.
- Audit log is append-only, AES-256-GCM encrypted, HMAC-chained — do not rewrite history.
- `files apply` (any change on disk) runs only after the owner approves that exact reviewed plan (T0 `ApprovalPort`);
  a read grant never authorizes apply. `files` never writes the shell's protected paths without Touch ID (Ruling
  81a): direct (card-less) changes refuse `.git` internals outside the 77j allowlist, hooks, `.envrc`/`.direnv`,
  home dotfiles/dot-folders and `~/Library`; an apply touching one is high risk with owner_auth and covers exactly
  the protected paths its card showed. A repo copied, moved or trashed whole is an ordinary folder; only its live
  hooks (a hook name, not `*.sample`) need Touch ID, and the card counts them (Rulings 83c, 83g). Replacing an
  existing `.git` or anything in one (overwrite) needs Touch ID and says "Replaces the git settings of <repo>"
  (Ruling 83f). A plan touching more than 10 protected locations is refused before any card (Ruling 83i), so in
  practice replacing a real repo's `.git` (about 22 entries) is refused, not carded (83j). A Touch ID approved op
  keeps file modes (83g). iCloud Drive (`com~apple~CloudDocs`) and CloudStorage provider folders are
  ordinary files, not `~/Library`, and `files find` searches only those (Rulings 83e, 83h, 84c addendum); other
  apps' iCloud containers (the rest of `~/Library/Mobile Documents`) and the bare `CloudStorage` level stay
  `~/Library`. The change engine re-checks every op at run time, and every entry
  a tree copy or move writes (Ruling 83d), fd-relative and without following links; a move is staged under a
  hidden name and judged before it lands (put back, else quarantined to the Trash, on a stop), and a
  cross-volume move is a checked copy, then the original to the Trash. `files` never creates symlinks or plants
  a live git hook. `files read` of a sensitive path (the shell's sensitive-read table, archive
  members included) asks on a card first (Ruling 81b).
- `shell`: ordinary commands use a fresh `bash -c` under `sandbox-exec` (writes only inside allowed roots; `.git`
  config/hooks, `.envrc`, home dotfiles and `~/Library` denied; network off; signals confined). Risky commands get an
  approval card; outside-root writes, protected `.git` paths and `sudo` need Touch ID (`sudo` runs as
  `privileged_argv`). Administrator commands are the explicit A-34 exception: each exact command
  needs a fresh high-risk card and owner authentication, never Always Allow; `sudo -k` requires fresh
  macOS escalation. The card discloses that the run is outside the sandbox and can change the agent's
  code, environment and stored data. Install/real-environment denies remain mandatory for every
  sandboxed run, and computer use still refuses sudo. Network needs an approval card (Touch ID only for computer use's elevated `run_shell`, Ruling
  75; Ruling 76a). The model's text comes from one redaction pass over the RAW output (`shell.done.output`), never
  from the drawer stream. Contract: `docs/shell-protocol.md`.
- IPC rate limits are per connection (Rulings 76h/76i): run replies (`shell.*` run messages,
  `computer.screen_state`/`act_result`, `run.subscribe`) share a 2,000-per-10 s bucket, the owner's `tool.confirm`/
  `computer.control`/`computer.stop`/`run.stop`/`run.steer`/`run.answer` have their own, every other RPC keeps 30 per 10 s.
- Secure defaults: `audit_include_prompt=false`, TLS verify on; opening apps/files is a carded shell `open`.
  Flipping these requires explicit env opt-in.
- Mission control, layouts, best-of-N (Session 3; `docs/mission-protocol.md`): every `layout.*`,
  `mission.*`, `spend.*`, `bestof.*`, `run.compare`, `run.report` method is UI-only. The daily spend cap
  counts every model call (`contracts/types/usage.py` observers, priced by `core/mission/pricing.py`, unknown
  models at the highest rates); at the cap new prompts/runs are refused (`spend_limit_reached`), the run
  manager's `spend_gate` parks working runs, and `gemini_client` refuses any call before it starts. Raising
  or clearing the limit needs owner auth; lowering never does. Panels are the fixed native `PanelKind`
  allowlist fed data only. Best-of-N variants run in Plan mode (write-free); choosing stops the rest first
  and the winner acts under normal cards. With `edits` (landing 2) each variant is a held run (`RunSpec.held_edits`,
  host-only, bound per prompt): it changes files only in its own pinned APFS clone (`held-<run id>`; recorded, never
  landed; refused rather than run on the host; no `mac`, installs, `files` changes, computer use or `delegate`), never
  in a Read Only workspace. Choosing needs Touch ID and the reviewed diff's digest (every changed file's whole
  content); every variant is stopped, the winner lands only through the lander (nothing if its copy changed since
  review, was replaced or overflowed), then every copy is discarded and checked gone.
  `run.layout`/`mission.changed` carry ids, enums and numbers only.
  Lead + workers: the model tools `delegate`/`collect` start child runs (depth 1, ≤6 live and ≤24 per lead, not in
  Plan mode, spend cap applies, a child's caps never exceed what a run lead has left) with the lead's mode, model and
  workspace and no broader access; `collect` reads only the caller's own children (mission-protocol §10).
  `agent_status`/`stop_agent` read or stop only the caller's own children too; a stop's run reason is fixed host text
  (who stopped it), the lead's reason is audited by digest only (`mission.helper_stop`), and the owner's
  `mission.helpers_continue` ends a waiting `collect` early. Every `tool_call` message carries `call_id`.
  Team messages (`send_message`/`read_messages`/`wait_for_message`) reach only the caller's own team (its
  lead and the lead's children); at a step boundary the recipient gets one fixed `[Agent mail]` host line,
  never the text and never the owner's prefix; the text arrives only as tool output marked agent-written.
  Capped (2,000 chars; 8/min and 40 per sender; 20 per pair; 100 unread), audited by digest and length,
  hinted to the app by ids only; the owner reads every message with `mission.agent_messages`.
  A chat's agents have budgets by default ($0.50 each, $2.00 per chat request; `spend.set_helper_caps`,
  raising or clearing needs owner auth; $0 turns helper agents off: `delegate` is refused before anything
  starts, and the value is never clamped); an agent at its budget is stopped, never continued unasked,
  and collected as `cut_short`. Reports and compare survive restarts through `mission/runs.json`
  (ids, enums and numbers only, ≤ 2,000 runs) plus the run's own prompts in the encrypted store.
- Agent environment (Session 5; `docs/superpowers/specs/2026-10-26-agent-environment-design.md`, wire in
  `docs/shell-protocol.md` §2.1 `vm*`): VM lanes are authenticated agentd connections (mutual HMAC over vsock,
  secret over hvc0, never the kernel command line); each run pivots into the environment overlay with an
  allowlisted `/dev`, so agentd, its secret and the consoles are unreachable; privileged (install) runs drop
  SYS_ADMIN/PTRACE/MODULE/MKNOD/… and see read-only kernel knobs. VM edits run on APFS workspace clones and land
  only through `shell/lander.py` (the files rules, fd-relative O_NOFOLLOW, no symlinks, protected paths and
  planted HEADs refused, conflicts kept, originals to the Trash with undo; an undo is judged by the same rules when it runs, fd-relative, and never puts an original over anything); only the host observes clones. The VM
  has no network device and each run has its own network namespace (loopback only, so runs can't reach each
  other's ports): a run reaches the internet only through its own `vm_egress` proxy (read-only mirrors
  free; upload-capable registries and other hosts ask once per task below Full; private/metadata/IP literals
  never). Access modes are per workspace, set only by `access.*` from the UI (`docs/access-protocol.md`;
  loosening, adding a folder or clearing a folder's Read Only needs owner auth, Full resets on start); a workspace
  binds folders (each checked against the blocked set, in one workspace only; a folder's own Read Only only
  tightens); a prompt or run is bound to the workspace it names (`workspace_id`: the chat sends
  `general`, a run its `RunSpec`'s), a mode applies only after the owner chooses it, an unbound run never
  borrows a looser one (a workspace never set up runs under General's chosen mode, capped at Edit, with
  General's folders; with none chosen, today's cards), no run in any mode changes a Read Only workspace's folder (the lander re-checks each
  landed path); a run of a project the owner set up uses only its own folders: the files tool reads only those
  and changes only the editable ones, the host shell's sandbox writes only there (`shell.run` `write_roots`),
  and a write into another workspace's folder is refused before any card in every mode, and its VM runs see
  only its folders (`visible_roots`; lane runs see the shared environment read-only, an install sees no owner
  folder) (host-shell reads stay broad until Phase J); `general` keeps every granted folder. In every chosen mode the harm guards (purchase, send,
  credential) and code they can't read (inline interpreters, AppleScript, substitution, pipes into a shell) ask
  for Touch ID. Below Full, `mac <cmd>` runs in the hidden Mac (`agentd-mac`, agentd's protocol with its own
  secret) as the hidden standard user `aiagent`, never root; a call sees only its run's folders the backend
  names (never one holding an always-blocked location), read-only or its edit run's clones (landed through
  the lander), never another run's; it is ready only after the owner's one-time setup and the agent proving
  the secret. Installs (`vm_install`) are
  one checked argv of named packages, carded below Full, snapshotted
  first and rolled back if interrupted. `mac` host commands (Full Access only) run through the privileged
  helper (`runtime/AIAgentHelper`): same-team code signing both ways, a Touch ID-signed Full token per app
  process that leaving Full voids; never relax its requirement or its token check. `sandbox-exec` remains the
  host engine until Phase J.

- Agent runs (Session 1; `docs/runs-protocol.md`): a run is a prompt the backend starts itself through
  `handle_prompt` (`core/runs/`), so every tool call keeps the chat's validation, cards, sandbox and audit; a run
  never gets broader access. Its `RunClient` presents the owner's own address (so `tool.confirm` and capabilities
  work) and forwards only shell/computer/screen/device/approval traffic raw. Steering lands only at step
  boundaries; tool output claiming `[Owner steering]` is not the owner (system prompt). Steer/pin/rewind are
  audited by SHA-256 only. Rewind undoes `files` direct changes by their `undo_token` and approved plans op by op
  through `files/plan_undo.py` (Phase 2's FileUndoPort subset: each op fingerprinted when it ran and re-checked at
  undo time, moved back by the engine's one move primitive with an identity check, never replacing, never
  hard-deleting, protected places still needing their own card; never model-visible) and a run's VM landings by
  Session 5's `LandingUndo.tokens_for` + `reverse` (`shell/landing_rewind.py`; every step re-checked fd-relative,
  all or nothing), all in one newest-first order; it reports what it can't undo (shell commands, changed items,
  a Read Only or revoked folder, a restart since). The Run board allows a plain Allow only for `request_permission`
  (as the chat does); approval-port cards keep owner auth, computer-use tasks their own panel. Code-block Run
  starts a run after the owner confirms the exact command (fenced as data). The blackboard lives in the
  blocked memory root. Each start of a run's prompt has its own request id (`<run id>.<n>` after a rewind of an
  ended run or `run.resume`; map with `run_id_of`), because the conversation store refuses a reused event id;
  never weaken that guard. `run.resume` (stopped/failed only) keeps the whole history, undoes nothing.
  A run's `input_paths` are only shaped by the run contract and passed as the prompt's own, so the prompt's
  blocked-path and allowed-root checks decide each one. Pause after this step (`run.pause`/`prompt.pause`) parks
  at the next step boundary through the same gate; Stop still ends it and paused time isn't working time.
  `prompt.steer` corrects the owner's own running chat prompt the same way (owning connection only; a note never
  answers a card). Typing a correction while this chat's card waits denies that card (never approves).
  Links in chat answers (model text): only http(s) with a host stay clickable (`ModelTextLinks`, both
  renderers plus an openURL guard); never make a model-written `file:`/app-scheme link one click away.
- Skills, background tasks, Inbox (Session 2; `docs/skills-inbox-protocol.md`): skill text is
  untrusted guidance — it never grants a permission or approves a card. Only name + description
  of the chat's visible skills reach the prompt; bodies and files come from the read-only `skill`
  tool, every component opened `O_NOFOLLOW`, no links or hard links, and the bytes must match the
  approved scan. **Every skill (global and project) is approved per content hash**; app imports
  are approved at install, any edit needs a new review, and a file that can't be shown blocks
  approval. Imports are checked in memory (zip caps, no `extractall`) or fetched through the SSRF
  proxy from GitHub hosts only at one commit; nothing is written before the owner confirms.
  `skill.*`, `inbox.*`, `run.background` answer only the local owner connection (UI-only); `inbox`
  broadcasts are hints without content. A background run's cards wait 24 h (owner decision,
  CONFLICTS C36), not charged to the prompt budget; auto-retry happens once, background only,
  never after a Stop, denial/expiry or used-up budget, with the error fenced as data (C37), and
  at most once per ending (catch-up after a broken run stream never doubles it). A background
  task stopped by a restart resumes once on its own through `run.resume` (at most once per task
  ever, saying "Resumed after the agent restarted."), never after the owner's Quit (`inbox.quit`,
  saved before the app quits) or Stop, a denied/expired card, the daily cap or a used-up budget;
  otherwise its result offers Resume, then Run Again. The Inbox acts only after `start()`. A background
  task's cost cap is `budget.max_cost_usd`, set by the Inbox (`run.budget`). `inbox.json` keeps
  only results; an open card's or question's text is never written to disk.
  State: `skills-state.json` and `inbox.json` in the always-blocked state folder.

- Parallel chats and the usage meter (Session 6; `docs/usage-protocol.md`): the owner's chats are
  admitted on the run manager's governor (one system), one prompt per chat (`chat_busy`); a chat
  keeps answering off screen, its events wait in `IPCClient`'s per-request track and replay on
  return, and its approval cards show only in that chat. Pause after this step is per prompt
  (`ChatPause`): only that prompt's end clears it (`IPCClient.onPromptEnded`), never a chat switch,
  and its notes go into its own chat's run; a run whose chat goes off screen stays open in the
  timeline (`TimelineRunRecorder.park`/`resume`, `endParked` when it ends off screen). The usage ledger is a usage observer
  (memory only under a lock, async flush) priced by `core/mission/pricing.py` (cached input at each
  row's dated cached rate; unknown models at the highest full rate); it stores counts only, never
  prompt text, titles or request ids. `usage.*`, `model.warm` and `prompt.prepare` are UI-only.
- Chat history and delivery (Session 2, 2026-10-27; owner decision: never lose what he typed):
  every ending of a chat prompt keeps the owner's message. A failure (timeout, spend cap, rate
  limit, API error, malformed reply, any exception) saves a fixed host note as the reply
  ("Couldn't answer: …", never model or exception text, outcome=failed); a Stop saves the partial
  answer that reached his screen or "Stopped before answering." (outcome=stopped). The save runs
  in the prompt's cleanup, after his reply and before the request's lease closes (≤ 2 s wait).
  Memory extraction and the recovery backfill never remember those replies; later context shows
  a marker instead. A delivery failure never skips the save. A chat whose history can't load says
  so in the chat with Retry (`SessionHistoryFailedView`), never a blank. The outbox tracks no acks
  and keeps no journal (`ipc.ack` is a compatibility no-op). Backend-state landings run the soak
  gate (`tests/unit/test_soak_gate.py`: ~490 prompts and runs over 3 backend lives, every
  persisted store bounded, nothing stale).

## Code Style

- Python 3.13, `ruff` line-length 100, target `py313`.
- Domain value objects are `@dataclass(frozen=True)` — immutability crosses boundaries.
- Adapters wrap infra exceptions in `AdapterError`; core never catches raw `sqlite3`/`websockets`/`google.api_core` exceptions.
- `mypy` excludes `tests/` and `ui/`; backend should still type-check cleanly.

## Testing

- `pytest` auto-runs coverage against `agent_host` (see `pyproject.toml`).
- Security-critical suites live in `tests/unit/` (SSRF, path traversal, audit integrity, IPC framing) and `tests/regression/`.
- Golden/snapshot tests in `tests/golden/` — regenerate only when output format changes intentionally.

## Environment

- Python **3.13** venv, in-project at `.venv/` (`poetry.toml` sets `in-project = true`).
  On the iCloud checkout `.venv` is a symlink to `.venv.nosync/`. iCloud never syncs
  `*.nosync` names, so it can't offload the env's files, which would make imports hang.
  `start_latest_app.sh` sets this up, and moves a real `.venv` there once.
  If the env breaks (e.g. Homebrew Python upgrade, or console-script shims pointing at an
  old project path after the folder moved), recreate it:
  `rm -rf .venv .venv.nosync && python3.13 -m venv .venv.nosync && ln -s .venv.nosync .venv && poetry install`
  (or delete both and let `start_latest_app.sh` rebuild it).
- The app build (`start_latest_app.sh`) writes to
  `~/Library/Caches/com.aiagent.AIAgentApp/checkouts/<checkout-id>/swift-build`, not `ui/.build`.
  The default app bundle and toolchain cache are also checkout-specific. `AI_AGENT_LOCAL_CACHE_ROOT`
  changes the cache base; `AI_AGENT_SWIFT_BUILD_DIR` and `AI_AGENT_APP_BUNDLE` explicitly override
  the build and assembled-bundle paths. The build is incremental; `--clean` wipes it, and a failed
  incremental build is retried once from clean.
- The launch script assembles `AIAgent.app` itself (`scripts/start_latest_app.sh`): SwiftPM resource bundles go in
  `Contents/Resources` (the generated `Bundle.module` has no build-dir fallback on current toolchains, so anywhere
  else traps the app on first use), and `Info.plist` is generated from `ui/AIAgentUI/App/Info.plist`. The script
  verifies both before launching; `frontend --assemble-only` (with `AI_AGENT_APP_BUNDLE` / `AI_AGENT_SWIFT_BUILD_DIR`)
  checks packaging without opening the app.
- `.env` required (`GOOGLE_API_KEY`); see `.env.example` for all `AI_AGENT_*` flags.
  The backend validates the key at startup by listing models live, so it needs network
  and a valid key to start.
- Tests never load `.env`: `tests/conftest.py` sets `PYTHON_DOTENV_DISABLED=1`, scrubs
  inherited `AI_AGENT_*` vars, points writable stores at temp dirs, and fails the session
  if a tracked security file (`.ai-agent-security/`, `browse_web/data/*.json`) changed.
- macOS Keychain backs master keys — tests must not touch production Keychain entries.

## Frontend (`ui/`)

- Xcode project `ui/AIAgent.xcodeproj`; SwiftPM manifest `ui/Package.swift`.
- State is split into `AppState` / `ChatState` / `ConnectionState` / `UIThemeState` to scope SwiftUI re-renders — keep them isolated.
- IPC is JSON-RPC 2.0 over WebSocket; incremental line-by-line streaming parser on the Swift side.
- Rich chat (`Views/Components/RichMarkdown/`): native Markdown + math + Mermaid (flowchart, state, sequence, pie,
  class, ER, Gantt; Copy as Image / Copy Source), no web views or JS. Diagram source is model text: size-capped,
  labels shortened, and a `click`/`link`/`callback` line (or anything not drawn faithfully) shows the block as code. Math renders through
  the `MathTypesetting` seam (model TeX through `ModelTeX` first: the commands SwiftMath lacks), else as Unicode
  (`TeXUnicode`). Every assistant answer renders through `RichMarkdownView` in its host's `RichMarkdownTypography`
  (formatted while it streams; never raw TeX, `$$` or `**`); `RichChatGoldenTests` is the gate. `run`-domain events route in `SystemEventRouter`
  (synchronous, beside `computer`), never through `AppState.handleSystemEvent`.
- **Workspaces → Runs window** (Session 4, `ui/AIAgentUI/Workspace/`): sidebar Inbox · Mission Control ·
  Workspaces (Run Board, History) · Skills · Settings; canvas = Run board + run inspector; the composer becomes
  the selected agent's steer box (⏎ / ⌥⏎ / ⌘. through Session 1's `SteeringComposerModel`); Stop asks first.
  The window shows it once the backend answers `run.list`, the single-task view otherwise; ⌥Space is quick
  capture + steer sharing the window's `SteeringController`. Per-run data comes only from Session 1's
  `RunEntry` (cards read `snapshot`/`latestSteer`, only the open run's timeline reads `events`); `BoardIndex`
  republishes columns only on a column move. Never make a board or card read every run's snapshot.
  Session 3's engines enter through `MissionLayoutProvider`/`MissionEvents` (routed in `SystemEventRouter`),
  spend, Best-of-N, compare and report; its `delegate`/`collect` steps show each child agent live in the chat
  timeline (`TimelineDelegation`: only `run-`+32-hex ids from tool arguments, ≤ 24). Session 2's Inbox is
  `inbox.list`/`inbox.act` once it answers (`InboxFeed`; run-derived rows fill only its reload gap; row ids are
  the backend's), skills are `SkillsLibraryModel` with per-workspace overrides, New Skill goes through the
  import preview. Every approval card in the window uses `ApprovalCardRegistry.shared` (never
  `ApprovalCardHost(request:)`); the Inbox never offers Always Allow. The access pill is Session 5's
  `AccessModesModel` (enforced per run by the backend); General always follows the backend because the chat
  runs in General, and `WorkspaceStore` only mirrors. Model text (answers, diffs) is untrusted and
  fail-closed: no link opens anything, invisibles escaped, capped in characters, paragraphs and lines
  (`RunAnswerText` in front of Session 1's `RichMarkdownView`).
- **Projects** (Session 4, `docs/projects-protocol.md`): a project is a workspace (same id) with its own chats,
  runs, owner-written instructions and private memory; normal chats (Recents) use general memory. A chat's
  `project_id` is signed with its session row (HMAC covers it when set); recall filters by scope in SQL before
  ranking and re-checks each candidate's signed source (`MemoryManager.scope_may_read`; a project reads general
  only for preferences / profile facts; nothing reads another project). A run's project is its `workspace_id`;
  a delegated agent's is its lead chat's. Binding a chat or prompt to a project (`session.create project_id`,
  `session.set_project`, a prompt's `workspace_id`) and `project.*` are owner-only. The PROJECT INSTRUCTIONS
  block is guidance only (never access, cards or blocked paths; no enforcement module reads it).
  `search_past_chats` (T0) searches only the caller's exact scope; the audit gets the query's length and digest.
  The app: sidebar Projects / Recents (`SidebarModel`), `.project` / `.chat` / `.allChats`, the composer sends a
  project chat's project as `workspace_id` (`ChatProjects`), deletes wait behind Undo.
- **120 Hz gate** (`BoardPerformanceTests`): 8 runs at 20 tokens/s each into the real `RunStore` with the open
  run streaming; main-thread CPU per frame at the display's max rate (≥120 Hz): best-of-3 p95 < half a frame
  and worst < a frame. It runs alone: `AI_AGENT_PERF_GATE=1 swift test --package-path ui --filter
  BoardPerformanceTests` (skipped inside the full parallel suite). Keep it green; read the PERF lines it prints.

## Gotchas

- The project root path contains spaces — always quote paths in shell commands.
- Three execution modes (`Direct` / `Plan` / `Teacher`) live in `adapters/modes/`; Plan Mode has a clarification → discovery → plan → approval → apply state machine — don't short-circuit it.
- `files apply` uses trash-based deletion (never hard delete) and keeps an expiring undo — preserve this safety net.
- Poetry, not pip — don't add `requirements.txt`.
- Skills live in `~/.aiagent/skills/<name>/SKILL.md` (global) and `<granted folder>/.aiagent/skills/` (project); a hand-copied or edited skill shows Needs Review until approved in the Skills window (⌘⇧L). `main.py` has a 1,500-line guard (`test_architecture_rules`): wire new features through `composition.py` helpers.
- Computer use is the **live loop** (`agent_host/computer_use/live_session.py` and the Swift `ComputerUse/Live/`). Every step goes through perceive, plan on the owner's selected model only, `actions.validate_action`, `Guard.check`, a fresh-perceive pre-check (same app/host, targets and verdict), audit-before-act, act, and post-check. Tasks start from chat and the owner approves the task first (`tool.confirm`). `computer.start` is a backend-internal/test entry that the app's gate refuses.
  - **Guard cards** (8 categories) are approved only by a provably real click on the overlay. Touch ID or the login password is also required for shell, credential, purchase, delete, permission and settings (`owner_auth`). Denials are sticky; they are keyed on the target, the physical click point and the landing element. Never route an act around the guard or the pre-check.
  - **Shell:** `run_shell` runs in the computer-use session's own sandboxed `ShellSession` (the chat shell's engine, `ComputerUseShell`), TCC-disclaimed, process group killed on timeout, Stop and session end; 60 s cap or the act's expiry. The backend classifies each command with the chat shell's classifier; any right beyond the default sandbox (network, exact outside-root write paths, `open`) is shown in full on the SHELL card (one path per line, at most 8; Allow arms only after the details are read to the end, Ruling 75b) and approved with Touch ID for that one elevated run (Ruling 28: fixed base env, never carried exports); sudo and refused commands never run; only a plain `git init <dir>`/`git clone <url> <dir>` may create a `.git`, and only one simple git command with a safe setting may write an existing repository's `.git/config` — both run as argv without a shell (Rulings 77f/77g); no other run gets a grant to any repository auto-run file. The app's `ShellApprovalLatch` must hold the exact command bytes plus exactly those rights. The model sees only `ShellRunResult.modelOutput`, redacted again by the backend and capped at 4000 chars; the audit gets the exit status/signal, duration and output size only (protocol C19).
  - **Screenshots** go to Google but cover the target app only. Secure fields are redacted on every perceive, and the image is dropped (`""`) if redaction can't complete.
  - **Owner input** (any untagged input) takes over; ⌘⌥Esc halts the app locally and denies pending cards.
  - Typed and credential text is never stored in the audit log. The wire contract is `docs/computer-use-live-protocol.md` (keep the fixtures and its doc tests in sync). See `docs/computer-use.md`.

## Redesign

> Appended from the redesign handoff package (2026-10-23). The sections above (Security
> Invariants, computer-use rules, Gotchas) **win wherever this section conflicts with them**;
> every such conflict is logged in `handoff/status/CONFLICTS.md`. The package README is
> `REDESIGN-README.md`. Build/test the UI with `swift build --package-path ui` and
> `swift test --package-path ui` (never `xcodebuild test`, which is broken here).

### AI Agent redesign (multi-agent build)

You are one agent in a team rebuilding the macOS SwiftUI app in **mo2k7/Local-AI-Assistant** (`ui/AIAgentUI`) to match an approved design. Read this file, then your task file in `tasks/`, before touching code.

#### Ground rules
1. **The HTML in `design/` is a reference, not code.** Recreate it natively in SwiftUI/AppKit. Never embed web views or port JS.
2. **Exactness.** Sizes, spacing, radii, font sizes/weights, colors and copy come from `reference/<Component>.anatomy.md` and `.copy.md`. 1 CSS px = 1 pt. Tolerance ±0.5 pt. Copy is verbatim.
3. **Only the chosen variant.** Component files contain all explored variants. In scope is the variant named in your task (e.g. `variant="b"`). Anatomy branches under `sc-if` flags for other variants (`isA`, `isC`, …) are out of scope.
4. **Decisions beat exploration notes.** If text on an exploration page disagrees with the Decision quoted in your task (from the original CLAUDE.md), the Decision wins. Example: Always Allow rules live in Settings › **Without Asking**, not Tool Permissions.
5. **Shared rules are law**: `foundations/shared-rules.md`.
6. **Stay in your lane.** Edit only paths your task "Owns". Need a change elsewhere? Write `handoff/requests/<TaskID>.md` and continue with a local stub.
7. **Contracts are frozen** after wave 0 (`contracts/models.md`). Don't redefine types locally.
8. **Theme only.** No literal colors or fonts in views; use `Theme` / `Motion` / shared controls from T00.
9. **SF Symbols only**, mapped in `foundations/icons.md`. No emoji, no custom SVG.
10. **Light is primary; dark must work.** Every Preview ships in both, plus Reduce Motion.
11. **Report.** On finish, write `handoff/status/<TaskID>.md` (shipped, deviations + reason, open questions).

#### How to read a reference file
- `*.anatomy.md`: indented element tree. `style:` lines are verbatim CSS. `display:flex` → `HStack`/`VStack` (by `flex-direction`), `gap` → stack spacing, `padding:a b c d` → `.padding(EdgeInsets(top:a, leading:d, bottom:c, trailing:b))`, `border-radius` → `RoundedRectangle(cornerRadius:)`, `font:600 12px/1` → `.font(.system(size:12, weight:.semibold))`, `var(--token)` → `Theme`. `{{ x }}` values are computed in logic.
- `*.copy.md`: every string literal from the logic in source order.
- `*.logic.md`: props contract, initial state, static data, full behaviour source (timings, transitions, derived copy). Treat as a behaviour spec.

#### Approved decisions (original project record)
- Surface 01 Main panel: **2a Live log** (TimelinePanel.dc.html, variant "live"), **light theme** primary. Dark still supported.
- Surface 02 Input: **1b refined** = Composer.dc.html, wired into TimelinePanel v2.dc.html (state-aware: running → Stop + corrections as blue "You" nodes; waiting → "tell it what to change"). Mode always visible (pill), Deep Think persistent, hold mic or fn to talk (live words in field), + quick actions, / commands, @ files, ↑ edit.
- Surface 03 Palette: **1b Preview beside the panel** (Palette.dc.html variant "b"): full-width list in panel, preview as a separate card on the panel's side (flips with snapped edge). Grouped results, sentence → Ask the Agent on top (correction while running), drill-in sub-lists with back chip.
- Surface 04 Plan review: **1b Folders, list and inspector** (PlanReview.dc.html variant "b"): full window, NavigationSplitView-style; sidebar destinations (drop targets, tri checkbox), two-line change list, inspector (preview, name, folder, before/after, why). List/Tree toggle; Trash included → high risk + Touch ID; Cancel/Approve equal; revise in words with undo.
- Surface 05 Approval cards: **1b Header band and table** (ApprovalCard.dc.html variant "b"): tinted risk band (icon, CAPS label, tool, countdown), verbatim block with line count, ruled table (Target, What happens, Undo/Can't undo tinted, Permission, Why, Asked by), 3 equal buttons. High → Touch ID inline. 2:00 auto-deny. Always Allow = exactly this action, editable in Settings.
- Surface 06 Terminal: **1b Command list and output** (TerminalPanel.dc.html variant "b"): Terminal tab beside Timeline in full window; left list (This Task in order, Earlier collapsed), right pane = selected command block, follows live (Follow Live button when off). Filters Succeeded/Failed/Denied/Stopped, search with highlight, Copy / Re-run (asks again via ApprovalCard bare) / Open in Terminal. Gate shows ApprovalCard 1b inline.
- Surface 07 Computer use: **1b Bar with correction field** (ComputerUse.dc.html variant "b"): bottom-center two-row bar (segmented progress strip, action + step, Pause/Take Over/Stop equal, always-visible correction field + hold fn). Agent cursor = blue ring + label (orange waiting, grey paused). Checklist card top-right with "You:" notes. Any owner input → instant pause + "You're in control" banner + Hand Back. Approval = ApprovalCard 1b floating beside target.
- Surface 08 Notes: **1b List and reader side by side** (NotesPanel.dc.html variant "b", data in notes-data.js): 600pt drawer sliding out of the floating panel's side; 228pt list (Pinned + groups by course/project, tag chips, search, drag reorder/regroup) + reader (type chip, Pin, Ask, tags, From: task link, 8 block types incl. flashcards Flip + Quiz).
- Surface 09 Document viewer: **1a Page links** (DocViewer.dc.html variant "a"): full window, page thumbnails left, PDF center, chat right; answers carry page links that scroll + highlight the passage. Chat reads only this file, says which pages it read, says when the answer isn't there. Select text → Ask About This. Proposed edits dashed + marked Proposed; Allow saves a copy next to the original, Deny discards.
- Surface 10 Task receipt: **1b One sentence, details in tabs** (Receipt.dc.html variant "b"): same receipt in 3 places (end of timeline in panel with Show Details, notification card, window with Task History sidebar). Journal-built sentence (not model-written), problems first with way forward (Retry / Resume / Run Again), tabs Changes / Commands / Approvals / Created / Usage. Undo per file, per folder, Undo All (confirm); no expiry while file is where task left it, else "Can't undo". 5 outcomes: Succeeded, Partly Succeeded, Failed, Stopped by You, Undone. Share and Export menu. Notification hides after 8s if all OK, stays if problems.
- Surface 11 Settings: **1a By setting type** (Settings.dc.html variant "a"): System Settings-style sidebar (General, Model | Permissions: Tool Permissions, Without Asking, Folders | Privacy). Tool Permissions = every tool on one page, Allow / Ask First / Never per action; high risk can't be Allow, loosening needs Touch ID sheet, tightening instant; Reset per tool when changed. Allowed Without Asking = Always Allow rules (exact action + place, came from, usage), inline edit (Where, remove if unused 30/90 days), Remove with Undo toast, unused split out; approval card "Edit in Settings" lands here and pulses the rule. Folders = Read Only / Read and Change, Add Folder, Always Blocked (~/Library, ~/.ssh, Keychains). Privacy: memory, keep receipts, audit log, delete history (confirm), what's sent to Gemini.
- Surface 12 First run: **1a Setup window, step by step** (Onboarding.dc.html variant "a", rows in SetupRows.dc.html): window before panel; rail Welcome, Connect Gemini, Folders, Mac Permissions, How It Asks, Shortcut, Ready. Key required (Paste / Check Key, saved to keychain), later steps unlock after; folders none pre-granted (Read Only / Read and Change); Accessibility, Screen Recording, Notifications optional (Skip for Now); risk explainer low/med/high; ⌥ Space try-it. Back/Continue equal. Lands in Settings 1a.
- Surface 13: **Design system handoff** (13 Handoff.dc.html): foundations (color light/dark, risk, type, shape/depth, motion), 10 shared rules, component inventory (file, SwiftUI view, props), one live entry per chosen surface with spec rows (what, size, states, motion, SwiftUI, a11y), substitutions.
- Format: one surface at a time, clickable prototypes, 2–3 options each, light/dark.
- Computer use: calm neutral + blue accent; risk = tinted edge + icon.
- Approval risk: color + label + icon (blue low, orange medium, red high). Allow/Deny equal weight. Esc = Deny, Return does nothing.
- Mac only. Evolve current UI. Real copy, motion specs, SwiftUI notes per component.
