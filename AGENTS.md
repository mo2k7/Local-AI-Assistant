# macOS AI Automation Agent

Privacy-first AI file-management assistant. Python backend (`agent_host/`) +
SwiftUI frontend (`ui/`), connected via WebSocket IPC. See `PROJECT_SUMMARY.md`
for deep context.

## Commands

```bash
poetry install                           # deps (Python 3.13+)
poetry run pytest                        # run tests (coverage auto-enabled)
poetry run pytest tests/unit/test_X.py   # single file
poetry run ruff check .                  # lint
poetry run mypy agent_host               # type-check (tests/ and ui/ excluded)

./scripts/run_backend.sh                 # start Python WebSocket backend
./scripts/run_frontend.sh                # build + launch SwiftUI app
./scripts/run_all.sh                     # stress harness (both sides)
./scripts/manage-daemon.sh {start|stop}  # launchd daemon control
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
- Tool inputs validated against `schemas/*.json` — never route around `tools/executor.py`.
- `browse_web` enforces SSRF prevention (DNS-over-HTTPS, private-IP block, redirect audit). JS rendering runs WebKit
  behind a local SSRF proxy; WebRTC/sockets are removed in every realm and a startup canary refuses to render if
  WebKit exposes an unreviewed network global. `sandbox-exec` does NOT cover WebKit's XPC networking process. The
  per-domain rate limit counts top-level navigations and redirects, never a render's sub-resources (Ruling 81c).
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
- `shell`: every command is a fresh `bash -c` under `sandbox-exec` (writes only inside allowed roots; `.git`
  config/hooks, `.envrc`, home dotfiles and `~/Library` denied; network off; signals confined). Risky commands get an
  approval card; outside-root writes, protected `.git` paths and `sudo` need Touch ID; network needs an approval
  card. The model's text comes from one redaction pass over the RAW output. Contract: `docs/shell-protocol.md`.
- IPC rate limits are per connection: run replies (`shell.*` run messages, `computer.screen_state`/`act_result`)
  share a 2,000-per-10 s bucket, the owner's `tool.confirm`/`computer.control`/`computer.stop` have their own,
  every other RPC keeps 30 per 10 s (Rulings 76h/76i).
- Secure defaults: `audit_include_prompt=false`, TLS verify on; opening apps/files is a carded shell `open`.
  Flipping these requires explicit env opt-in.
- Retired tools — never reintroduce them: `open_item`, `apply_ops`, `plan_ops`, `search_files`, `read_document`,
  the planner (`unified-planning`) and `generate_image`. Files work goes through `files`
  (find/read/info/propose/apply plus small direct changes), commands through `shell`.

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

- `.env` required (`GOOGLE_API_KEY`); see `.env.example` for all `AI_AGENT_*` flags.
- macOS Keychain backs master keys — tests must not touch production Keychain entries.

## Frontend (`ui/`)

- Xcode project `ui/AIAgent.xcodeproj`; SwiftPM manifest `ui/Package.swift`.
- State is split into `AppState` / `ChatState` / `ConnectionState` / `UIThemeState` to scope SwiftUI re-renders — keep them isolated.
- IPC is JSON-RPC 2.0 over WebSocket; incremental line-by-line streaming parser on the Swift side.

## Gotchas

- The project root path contains spaces — always quote paths in shell commands.
- Three execution modes (`Direct` / `Plan` / `Teacher`) live in `adapters/modes/`; Plan Mode has a clarification → discovery → plan → approval → apply state machine — don't short-circuit it.
- `files apply` uses trash-based deletion (never hard delete) and keeps an expiring undo — preserve this safety net.
- Poetry, not pip — don't add `requirements.txt`.
- Computer use is the live loop (`agent_host/computer_use/live_session.py` and the Swift `ComputerUse/Live/`). Every step goes through perceive, plan, `actions.validate_action`, `Guard.check`, a fresh-perceive pre-check, audit-before-act, act and post-check; the owner approves the task first (`tool.confirm`). Guard cards are approved only by a real click on the overlay, plus Touch ID for shell, credential, purchase, delete, permission and settings. `run_shell` is classified by the chat shell's classifier, runs in a sandboxed `ShellSession`, and needs the app's `ShellApprovalLatch` to hold the exact approved command and rights; refused commands never run and count toward the refused-in-a-row limit. Screenshots go to Google but cover the target app only, with secure fields redacted. ⌘⌥Esc halts locally. Never route an act around the guard or the pre-check. See `CLAUDE.md` and `docs/computer-use.md`.
