# Backend plan: completing the redesign

This folder is the complete implementation plan for the backend work (plus the Swift changes that
remove each UI stub) needed to make the redesigned AI Agent app fully functional. It is written
for an implementation agent (Codex) working in this repository with no other context.

## Read in this order
1. `CLAUDE.md`: the repository's rules. Its **Security Invariants**, architecture rings and
   computer-use rules override everything here. (`AGENTS.md` mirrors it.)
2. `00-architecture.md`: the decisions (D-01…D-24), the cross-cutting components (X-1…X-10),
   the storage map, the threat model and the phase map. **Binding.**
3. The phase spec you are implementing (table below). Do the phases in order; inside a phase, do
   the work packages (WPs) in the order and with the dependencies the spec gives.
4. The two navigation documents, whenever a name or an order crosses a phase:
   - `90-interfaces.md`: the canonical registry of every cross-phase type, port, function, IPC
     method, event, error reason, feature key, sealed file and Swift accessor, with its exact
     signature, owning phase and WP, and consumers. Names follow A-13 (P0 owns X-1…X-10, P2 owns
     tasks, receipts and the journal, P1 `approval.resolved` and `Usage`, P3 the roots snapshot,
     P4 `PolicyGate`).
   - `99-traceability.md`: every stub → R-item → WP, every decision and amendment → WPs, every
     threat → its test, the UI-only constant, and the cross-phase WP order and critical path.
5. Supporting material:
   - `handoff/status/CONFLICTS.md`: UI-side security rulings C1–C33. Never weaken them.
   - `handoff/status/STUBS.md`: every UI stub; each phase removes its own.
   - `contracts/models.md` and `ui/AIAgentUI/Models/Redesign/*`: the Swift models the UI
     codes against.
   - `handoff/requests/BACKEND.md`: the earlier design notes. Background only; superseded
     where `00` or a phase spec differs.
   - `docs/shell-protocol.md` and `docs/computer-use-live-protocol.md`: the existing wire
     protocols. Precedent for style and doc tests.

| Phase | Spec | Delivers | Depends on |
|---|---|---|---|
| P0 | `01-phase0-hotfix-foundations.md` | **Security hotfix** (always-blocked paths) and the shared foundations | – |
| P1 | `02-phase1-deadlines-usage.md` | Approval deadlines (120 s, on the wire) and token usage | P0 |
| P2 | `03-phase2-tasks-receipts-undo.md` | Tasks, encrypted receipts, Task History, 24 h undo | P0, P1 (WP1.2, WP1.4) |
| P3 | `04-phase3-folders.md` | Folder access list (Read Only / Read and Change), env ceiling | P0, P2 |
| P4 | `05-phase4-permissions-rules.md` | Allow / Ask First / Never per action with an execution gate; rules v2 with Undo | P2, P3 |
| P5 | `06-phase5-steps-steer-plan.md` | Live steps, corrections while running, plan review with one-click approval | P2 |
| P6 | `07-phase6-rerun-notes-privacy.md` | Terminal re-run and history, note library and metadata, privacy settings | P2, P4 |
| P7 | `08-phase7-documents.md` | Verified document citations, edited copies | P2, P3 |
| P8 | `09-phase8-signed-owner-auth.md` | Secure Enclave–signed owner approval, required by default | P4 (WP8.4 also P3, P5) |
| P9 | `10-phase9-access-levels-agent-home.md` | **Access levels** (Read Only / Auto / Full / Custom; cards only for very-risky actions) and the **agent home** `~/.aiagent` (AGENT.md, markdown memory, work/downloads, notes and receipt files, folder AGENT.md). WP9.0 is an independent hotfix (embeddings 404). | WP9.0: –; rest per its §3 (P0, P2, P4, P6) |
| – | `90-interfaces.md` | Cross-phase interface registry (names, signatures, owners) | – |
| – | `99-traceability.md` | Stubs, decisions, threats → WPs; WP order and critical path | – |

P0 WP0.1 and WP0.1b (review C1) ship together before the other work packages. The starting
`main` permits files reads of `~/.ssh` and `~/Library`, and shell reads of app state without a
card. Integrate the verified pair into `codex/backend-plan`; the owner merges it into `main`.

## Also binding
- **A-34 (owner decision, 2026-10-25):** retain chat administrator commands only after a fresh
  exact-command card and Touch ID escalation. These unsandboxed runs are the explicit exception
  to A-17's write protection; their cards disclose access to the agent's code, environment and
  stored data. Computer use still refuses sudo. See `00-architecture.md`.
- `98-review-findings.md` — independent review findings (3 Critical, 15 High, 19 Medium, 24 Low).
  Apply each in the phase/WP it names **before** implementing that WP.
- `00-architecture.md` amendments **A-15…A-23** — owner decisions taken after the review (localhost
  bind + per-launch token, audit encrypted + HMAC by default, strict safe mode, more signed actions)
  and the rebase rules for the code that landed on `main` after the specs were written.
- `CODEX-PROMPT.md` — the prompt for the implementation session.

## How to work
- **One WP = one PR-sized change on its own branch** (`backend/p<N>-wp<N.k>-<slug>`), based on
  the current integration branch. Never push and never merge to `main` without the owner.
- **Tests first for anything security-related.** Each WP lists named tests; write them, watch them
  fail, then implement.
- **Wire changes** go in `docs/redesign-protocol.md` (with `<!-- example: -->` blocks) in the
  same commit (D-23).
- **Feature-gate** everything: the app enables a surface only when the backend advertises the
  method in `auth.hello` `features` (D-11). The new app must still work against an older backend,
  and the reverse.
- **Remove a UI stub** only in the WP that makes its feature live, and update
  `handoff/status/STUBS.md` in the same commit. `everyRemainingStubIsBackendBlocked` must stay
  green.
- **Don't change a decision** in `00-architecture.md`. If a decision is wrong, stop, add it under
  "Proposed amendments" there and ask the owner.
- **New model tools** need a routing entry in `agent_host/system_prompt.py` or the model won't use
  them (D-20).

## Commands
```bash
poetry install                                  # sync deps first (browse_web added trafilatura/Playwright)
poetry run pytest                               # full backend suite
poetry run pytest tests/unit/test_X.py -q       # one file
poetry run ruff check .
poetry run mypy agent_host
swift build --package-path ui                   # app (macOS)
swift test --package-path ui                    # app tests (never `xcodebuild test`: broken here)
swift build -c release --package-path ui        # proves no DEBUG fixture reaches release
```

## Baseline (2026-10-23, `redesign/main`)
- **Backend:** 4,935 passed, 8 skipped.
  - In a checkout that still has a stale `agent_host/adapters/tools/read_document/` folder holding
    only `__pycache__`, `test_every_adapter_tool_has_init_and_plugin` fails. Delete that folder;
    it isn't tracked.
- **App:** 1,593 tests.
  - Only the 8 `AXElementMapTests` fail, and only when the display is asleep. They fail
    identically on `main`.
- **Not runnable in the original environment:**
  - the iOS cross-compile (the simulator SDK failed to build Foundation);
  - `xcodebuild test`.

## Definition of done for the whole plan
- Every phase's DoD is met, and `00-architecture.md` §8 is met for every WP.
- `grep -rn "STUB(" ui/AIAgentUI` returns nothing.
- Every threat in `00-architecture.md` §6 has a passing test that fails when its mitigation is
  removed.
- Signed owner auth is the default (P8), and `asserted` mode needs an explicit env opt-in.
- `docs/redesign-protocol.md` documents every method, event and error reason, and its doc test
  passes.
- `CLAUDE.md` / `AGENTS.md` Security Invariants list the new invariants: always-blocked paths,
  folder modes, policy gate, owner-signature requirement, receipts and undo rules.
