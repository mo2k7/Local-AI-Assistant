# CI strategy for the Siri Phase 1 / Phase 2 codebase

This document is the design for the CI pipeline (spec §11.8).  Actual
workflow YAML is not checked in yet — this markdown is the reference
for whoever sets up GitHub Actions or Xcode Cloud.

## Pipeline stages

### Pre-commit (local, via `pre-commit` hooks or Make target)

- `ruff check .`
- `mypy agent_host`
- `swift format` on AIAgentCore (optional; pattern-match with `.swift-format` if present)
- `scripts/verify_debug_symbols.sh` — static check that DEBUG-only simulator symbols haven't leaked into production

### Per-pull-request (GitHub Actions or Xcode Cloud)

Two jobs in parallel:

1. **AIAgentCore Swift Package** (runs-on: macos-14)
   - `cd ui/AIAgentCore && swift build`
   - `cd ui/AIAgentCore && swift test --parallel`
   - On PR: `swift test --enable-code-coverage`; upload result for review

2. **Backend Python** (runs-on: macos-14)
   - `poetry install --no-interaction --no-root`
   - `poetry run pytest tests/unit -v --timeout=60`
   - `poetry run ruff check .`
   - `poetry run mypy agent_host`

### Invariant job (runs-on: ubuntu-latest)

Cheap static checks that protect the Phase 1 architectural invariants:

- **Bypass defense** — `python tests/unit/test_no_tool_bypass.py` asserts `ToolExecutorBrokerAdapter` wraps `PermissionBroker` and has the `@TaskLocal` guard
- **Schema tier annotations** — every tool schema in `schemas/*.json` (except the 2 meta schemas) has a `security.tier` field
- **Sensitive-path parity** — Swift `TierResolver.swift` and Python `guardrails.py` share the same sensitive-folder pattern list (via `tests/unit/test_sensitive_path_parity.py`)

### Nightly (cron)

- `scripts/run_perf_benchmarks.sh` — writes a timestamped markdown report to `artifacts/perf/`; regression-compare against the previous night's report and flag any target drifts beyond the spec §11.7 thresholds

### Pre-release (manual, on-device)

- `scripts/run_voice_qa_checklist.sh` — interactively runs the 12-test manual voice QA checklist on a physical iOS 26 device; writes a timestamped markdown audit report to `artifacts/voice-qa/`

## PR labels that gate jobs

- `e2e` — runs XCUITest E2E flows (requires the Xcode test plan to be wired; see `docs/superpowers/wave5-xcode-wiring/README.md` §7b)
- `skip-ci` — disables the Swift + Python jobs (use only for markdown-only PRs)
- `perf` — runs the perf-benchmarks script on the PR (same runner as nightly)

## Coverage regression threshold

- Swift: AIAgentCore package ≥85% line coverage
- Python: agent_host module ≥85% line coverage
- PRs that reduce coverage by more than 2% require explicit justification in the PR description

## Example GitHub Actions skeleton

Because workflow YAML is security-sensitive (see GitHub's guide on
workflow injection), the actual `.github/workflows/ci.yml` is authored
by the repo owner using this spec as reference.  The shape is:

```yaml
name: CI
on:
  push:
    branches: [main]
  pull_request:
    branches: [main]

jobs:
  aiagentcore-swift:
    runs-on: macos-14
    steps:
      - uses: actions/checkout@v4
      - run: cd ui/AIAgentCore && swift test --parallel

  backend-python:
    runs-on: macos-14
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-python@v5
        with:
          python-version: '3.13'
      - run: pip install poetry && poetry install --no-root
      - run: poetry run pytest tests/unit -v

  siri-invariants:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-python@v5
        with:
          python-version: '3.13'
      - run: python tests/unit/test_no_tool_bypass.py
      - run: pytest tests/unit/test_sensitive_path_parity.py
      - run: pytest tests/unit/test_schema_security_tier.py
```

When pasting into a real workflow file: avoid interpolating
`github.event.*` into `run:` commands — use environment variables with
quoted expansion instead.
