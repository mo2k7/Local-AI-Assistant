# Prompt for the Codex backend session

Paste everything below the line into a **new** Codex session. It is separate from the
infra-audit session.

---

You are implementing the backend work, and the Swift changes that remove each UI stub, needed to
make the redesigned AI Agent macOS app work fully end to end. The plan is complete, reviewed and
binding. Your job is to implement it thoroughly and properly: real designs, real tests,
security-first. Never do the minimum that technically meets a requirement.

## Workspace (do this first)
- **Repository:** `/Users/muhammadabdullah/Developer/Personal AI Agent`. The path contains spaces,
  so quote it everywhere.
- **Your own worktree and branch.** Create a worktree at `~/Developer/ai-agent-backend` on a new
  branch `codex/backend-plan` from the current `main`:
  `git -C "/Users/muhammadabdullah/Developer/Personal AI Agent" worktree add -b codex/backend-plan ~/Developer/ai-agent-backend main`.
  Work only there, then one branch per work package (WP) off it: `codex/backend-p<N>-wp<N.k>-<slug>`.
  Merge each finished, verified WP back into `codex/backend-plan`.
- **Never** push, never merge into `main`, never touch another worktree. In particular, the
  infra-audit Codex session owns `~/Developer/ai-agent-codex-audit` on `codex/infra-audit`; leave
  it alone. The owner merges your branch.
- **Never** launch the app or test against a running app. Never touch the login Keychain, the
  owner's real dotfiles, `~/Library` or real `memory.db` (tests use temp dirs and a fake HOME).
  Never contact external websites (local fixtures only).
- **Setup:**
  - `env -u VIRTUAL_ENV -u CONDA_PREFIX poetry install`. If `.venv` is missing, create it with
    `python3.13 -m venv .venv` first.
  - Swift uses its own scratch path: `swift build --package-path ui --scratch-path .build/codex`,
    and the same for `swift test`.
  - Never run `xcodebuild test`; it's broken here.
  - `xcodebuild build -project ui/AIAgent.xcodeproj -scheme AIAgentApp -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`
    must keep succeeding. Add every new Swift file to `ui/AIAgent.xcodeproj` in the same commit.
    SwiftPM picks it up automatically; Xcode doesn't.

## Read before writing any code, in this order
1. `CLAUDE.md`. Its Security Invariants, hexagonal rings and computer-use rules override
   everything. (`AGENTS.md` mirrors it.)
2. `docs/backend-plan/README.md`, the entry point and phase table.
3. `docs/backend-plan/00-architecture.md`: decisions D-01…D-24 and accepted amendments
   **A-1…A-23**. Binding.
4. `docs/backend-plan/98-review-findings.md`: binding fixes from the independent review (3 Critical,
   15 High, 19 Medium, 24 Low). Apply each one in the phase and WP it names, **before**
   implementing that WP.
5. `docs/backend-plan/90-interfaces.md` (canonical names and signatures) and
   `docs/backend-plan/99-traceability.md` (stub → WP, decision → WP, threat → test, critical
   path).
6. The phase spec you're about to implement: `01-…` (P0) through `09-…` (P8).
7. Supporting material:
   - `handoff/status/CONFLICTS.md`: UI security rulings C1–C33; never weaken them.
   - `handoff/status/STUBS.md`: the 62 UI stubs; each WP removes its own.
   - `docs/shell-protocol.md` and `docs/computer-use-live-protocol.md`.

## Very important: the specs predate the code on `main`
The specs were written against commit `c4dc0b3`. `main` has since gained:
- the overnight security build (Rulings 81a–85e: protected paths, sensitive-read cards,
  iCloud Drive and cloud folders, shell job lexer, IPC rate limits);
- the redesigned SwiftUI app.

Before each phase:
- re-verify every `path:line` the phase cites against the current code;
- **adapt to what already exists**. If `main` already does part of a WP, build on it; never
  duplicate it and never weaken it;
- record each adaptation in that WP's notes.

Amendment A-21 settles the cloud-folder overlap: P0's always-blocked hotfix must not block what
Rulings 83e/84c already allow. If the current code contradicts a decision in a way A-1…A-23
don't settle, stop and write it up under "Proposed amendments" in `00-architecture.md`, with
options and a recommendation, then continue with other WPs.

## Order of work
- **P0 → P1 → P2 → P3 → P4 → P5 → P6 → P7 → P8**, with WPs inside each phase in the order and
  dependencies the spec and `99-traceability.md` give.
- **P9** (`10-phase9-access-levels-agent-home.md`, owner decisions A-24…A-33) slots in by its
  §3 preconditions: **WP9.0 (embeddings hotfix) right after P0 WP0.1/0.1b**; WP9.1–9.5 after P0;
  WP9.11 after P2; WP9.6–9.9 straight after P4 (they replace P4's per-action-only behaviour, so do
  them before P5); WP9.10 with/after P6 WP6.4 (it replaces P6's note storage: implement P6's
  notes behaviour on files, skip the note-library key); WP9.12/9.13 last.
- **Ship first:** P0 WP0.1 plus WP0.1b, the always-blocked hotfix and the shell sensitive-read
  rule (review C1). They close live holes, so merge them into `codex/backend-plan` before anything
  else.
- **P0 also includes** WP0.7 (localhost bind, per-launch token, A-15) and WP0.8 (audit encryption
  plus an HMAC chain by default, A-16), as the amendments define them.

## How every WP is done (definition of done: `00-architecture.md` §8 plus A-19)
1. **Tests first.** Write the WP's named tests, security tests above all, and run them to see them
   fail for the right reason. Then implement.
2. **Implement exactly as specified,** keeping the ring rules. Contracts are stdlib-only; core
   imports contracts only; adapters never import another adapter sub-package; shared code goes in
   `agent_host/memory/`.
3. **Wire changes** go into `docs/redesign-protocol.md` with `<!-- example: -->` blocks in the
   same commit, and its doc test passes.
4. **Swift side:**
   - gate on `auth.hello` `features` (D-11), keeping the honest unavailable state for older
     backends;
   - remove exactly the WP's `STUB(Txx)` markers and update `handoff/status/STUBS.md`;
   - keep `everyRemainingStubIsBackendBlocked` green;
   - never weaken a Swift security test.
5. **Verify, and paste the real output into the WP notes.** Don't claim success without it.
   - `poetry run pytest` (full suite).
   - `poetry run ruff check .`
   - `poetry run mypy agent_host`
   - `swift build` / `swift test` (the only allowed failures are the 8 `AXElementMapTests`, and
     only with the display asleep).
   - `swift build -c release --package-path ui`.
   - `xcodebuild build`.
   - **Known timing flakes:** `ComputerUseAgentRuling110Tests`, `test_cu_guard` huge-label and
     `TerminalOpenInTerminalTests` can fail under full-suite load. Re-run them alone before
     calling a failure real, and report both runs.
6. **Commit** with a clear message, never amending. Write a short WP note in
   `docs/backend-plan/progress/<WP>.md` covering what was done, adaptations to `main`, test
   evidence, residual risks and anything deferred (with the reason).
7. **Self-review the WP diff** against its spec, `98-review-findings.md` and `CLAUDE.md`. Fix
   anything off before moving on.

## Non-negotiables (summary; the documents are authoritative)
- **The model is an untrusted principal.** It can never reach a UI-only method (D-21), loosen
  anything, approve anything, or read the always-blocked set.
- **Path sandboxing** goes through `_path_security.py`. Every tool input is validated against
  `schemas/*.json` via `tools/executor.py`.
- **Approvals.** The host owns timeouts and default-deny. Owner auth goes through the
  `OwnerAuthVerifier` port only. From P8, signatures are required for every loosening, every
  high-risk approval, `files.undo`, `history.delete_all` and chat deletion (A-22).
- **Narrowing always applies (A-6). Loosening writes its audit record first (D-22).**
- **The audit log** is append-only, never rewritten. Records contain only ids, enums, counts,
  lengths and `sha256:`+32-hex digests, never content.
- **Plaintext journals** (the IPC outbox, the operation journal) never hold content (A-18).
- **Trash-only deletion.** Undo never unlinks owner data.
- **Computer use** keeps real-click-only guard approval, Touch ID categories,
  `ShellApprovalLatch`, sticky denials, ⌘⌥Esc, the AX-hidden overlay and host-owned timeouts.
- **Never block the per-client IPC loop.** Page large replies under 256 KiB (A-19).

## When you finish (or have to stop)
- Write `docs/backend-plan/progress/HANDOFF.md`:
  - phases and WPs completed, with commit shas;
  - final full verification output;
  - the stubs remaining (should be none at the end of P8);
  - every adaptation to `main`, every proposed amendment and every owner question.
- Then stop. Don't merge or push.
