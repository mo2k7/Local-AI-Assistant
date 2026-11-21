# macOS AI Automation Agent

*A privacy-first, autonomous file management assistant powered by Google Gemini.*

This project implements a highly capable AI assistant that natively integrates with your macOS filesystem. Built entirely from scratch using a Hexagonal (Ports & Adapters) architecture, the agent can navigate, organize, search, and modify files based solely on natural language commands—all while treating the LLM as an untrusted operator within a strict defense-in-depth security sandbox.

## Key Features

- **Autonomous File Management**: Move, copy, rename, delete, and organize folders using natural context.
- **Strict Security Guardrails**: Path sandboxing, SSRF DNS-level prevention, and approval gates prevent catastrophic operations.
- **Encrypted Semantic Memory**: AES-256-GCM encrypted local state with macOS Keychain integration.
- **3 Execution Modes**: Run in *Direct* mode for speed, *Plan* mode for complex multi-step workflows via NLP clarification, or *Teacher* mode for active learning.
- **Cross-Platform IPC**: Native Swift macOS frontend with iOS connectivity via Tailscale.

## Quickstart

### Install the Mac app

On an Apple Silicon Mac with Xcode, Python 3.13, Poetry, and the project's Apple signing identity, run `./scripts/install-macos-app.sh` once. Open **AI Agent** from Applications or Spotlight. The installer builds the Xcode Release target and provisions its Python dependencies in the current user's Application Support folder. The app reads the Gemini key from Keychain. Run the installer again to update the app.

### Requirements
- Python 3.13 (the in-project `.venv` is built on 3.13)
- [Poetry](https://python-poetry.org/) (not pip; there is no `requirements.txt`)
- macOS (Tahoe or later recommended)
- Google Gemini API Key

### Installation

1. **Clone the repository:**
   ```bash
   git clone https://github.com/mo2k7/Local-AI-Assistant.git
   cd Local-AI-Assistant
   ```

2. **Install dependencies:**
   ```bash
   poetry env use python3.13
   poetry install
   poetry run playwright install webkit
   ```
   Poetry creates the virtualenv in-project at `.venv/`. If it ever breaks (a Homebrew
   Python upgrade, or script shims still pointing at an old path after the folder was
   moved), recreate it:
   ```bash
   rm -rf .venv && poetry env use python3.13 && poetry install
   ```

JavaScript extraction uses a fresh headless WebKit context through an authenticated SSRF proxy.
Its retrieval client checks each URL before sending bounded, uncompressed responses to WebKit.
HTTP redirects during rendering are refused because WebKit skips redirect interception;
the tool returns static text with an explicit fallback note. The initial static fetch still
supports vetted redirects. Renderer TLS verification is always enabled.
WebKit itself holds no proxy credential, so any request the renderer does not route fails
closed, and WebSockets are refused. The `sandbox-exec` profile confines only the launcher's
own process tree: WebKit's networking runs in an XPC service started by launchd and is not
covered by it. Direct-socket APIs (WebRTC/STUN/TURN, WebTransport, WebSocket, workers) are
therefore removed from every page frame and popup by an init script, and a capability
canary checks every frame realm before each render: any network-capable or unreviewed global
refuses the render. If WebKit, the sandbox or the canary is unavailable or fails, browsing
returns static text with an explicit rendering note. After a Playwright/WebKit upgrade,
review new page globals with `poetry run python scripts/webkit_globals_allowlist.py`.
No interactive app launch is required for the isolated renderer tests.

3. **Configure Environment:**
   ```bash
   cp .env.example .env
   # Add your GOOGLE_API_KEY inside the .env file
   ```

*(For advanced security configurations, hash-pin rotations, and explicit path sandboxing limits, refer to the `.env.example` file).*

## Development & Testing

Built with an emphasis on production-grade standards, the custom orchestration codebase is backed by rigid linting, type-checking, and comprehensive test coverage.

**Running the Test Suite:**
```bash
poetry run pytest
poetry run pytest --cov
```

**Quality Checks:**
```bash
poetry run ruff check .
poetry run mypy agent_host
```

## Architecture

- `agent_host/` - The core AI orchestration, tool execution, and memory managers.
- `schemas/` - Strict JSON schemas for sandboxed tool validation.
- `tests/` - High-leverage unit and golden snapshot tests.
- `ui/` - Native Swift frontend interface.

---

### License & Copyright

**Copyright © 2026 Muhammad Abdullah. All rights reserved.**  
Closed-source proprietary software. See the `LICENSE` file and `docs/licensing_policy.md` for complete operational policies and legal terms.
