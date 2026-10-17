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
- `browse_web` enforces SSRF prevention (DNS-over-HTTPS, private-IP block, redirect audit).
- Audit log is append-only, AES-256-GCM encrypted, HMAC-chained — do not rewrite history.
- Secure defaults: `open_item=false`, `audit_include_prompt=false`, TLS verify on. Flipping these requires explicit env opt-in.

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

- The project root lives under an iCloud path with spaces — always quote paths in shell commands.
- Three execution modes (`Direct` / `Plan` / `Teacher`) live in `adapters/modes/`; Plan Mode has a clarification → discovery → plan → approval → apply state machine — don't short-circuit it.
- `apply_ops` uses trash-based deletion (never hard delete) — preserve this safety net.
- `unified-planning` is hash-pinned (`AI_AGENT_UNIFIED_PLANNING_HASH_PIN`); version bumps require updating the pin.
- Poetry, not pip — don't add `requirements.txt`.
- Computer-use (`agent_host/computer_use/`) sends screenshots to Google. The user must approve the task (`tool.confirm`) before any session starts, and inside a session every `run_shell` (exact command shown), every action from a turn with a Gemini `safety_decision`, and high-stakes typing need a per-action approval (`ActionApprovalClient`, fail-closed). `safety_acknowledgement` is sent only after a real approval. `navigate` only opens http(s) URLs. The gate covers the `run_shell` function only (typing into Terminal via the GUI is not gated unless it matches the hints). There's no shell allowlist; the other brakes are the `SafetyGovernor` limits and the ⌘⌥Esc kill switch, which also denies pending approvals. Don't add actions that bypass the approval port. See `docs/computer-use.md`.
