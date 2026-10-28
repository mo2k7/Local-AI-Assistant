# Parallel Sessions: Coordination Rules (2026-10-26)

Five Claude sessions are running at the same time. **Codex is off.** All of its work is already on `main`, including its handoff notes `docs/desktop-reliability/HANDOFF.md`, so there is nothing of Codex's left to merge.

| Stream | Branch | What it owns |
|---|---|---|
| Session 1: multi-agent core, steering, rich chat | `feat/<topic>` (own worktree) | `agent_host/contracts/types/runs.py`, `agent_host/core/runs/`, `run.*` IPC, `docs/runs-protocol.md`, steering, `RichMarkdownView` |
| Session 2: skills, background agents | `feat/<topic>` | `agent_host/adapters/skills/`, `schemas/skill.json`, `skill.*`, `inbox.*`, `routine.*`, triggers |
| Session 3: adaptive workspace, mission control, orchestration | `feat/<topic>` | layout intents, `panel.show` + `schemas/panels/`, `mission.*`, `delegate`/`collect` |
| Session 4: desktop UI redesign | `feat/<topic>` | `ui/AIAgentUI` views, navigation and state for the new UI |
| Session 5: the VM | `feat/agent-env-a` | `runtime/AgentVM/`, `ui/AIAgentUI/Services/Shell/`, `agent_host/adapters/tools/shell/`, access modes, the helper, removing `sandbox-exec` |

These rules override the merge steps in your session prompt wherever they differ. In particular, **skip the prompt's "merge the latest `codex/desktop-reliability`" step**: that branch is frozen and fully merged.

## 0. Owner directive: no shortcuts (2026-10-27)

- **End to end:** every feature must be usable in the app. An engine nobody can reach is not done; neither is a feature hidden behind a menu-bar-only item. If the screen belongs to another lane, coordinate so it ships.
- **No stubs** where the real feature belongs. For example, a chat box that locks with "…aren't available yet" must be wired, backend and UI.
- **Highest quality, verified offline only:** suites with fake LLMs, `swift build` / `swift test`, and `start_latest_app.sh frontend --assemble-only`. Cover the owner's real flow with offline tests. **Never launch the app or run live tests** (the Gemini key is off); the owner tests live once everything has landed. Report honestly.
- **Fast and parallel:** parallel tool calls, and background builds and suites while you keep coding. No subagents.
- **Finish completely, with credible tests.** A feature is done when every goal is met and all tests pass. Tests must be credible:
  - they check real behavior with exact expected values;
  - they cover failure and edge paths;
  - every bug fix comes with a regression test;
  - no tautologies, and never mock the thing under test.

## 1. Stay in your lane

- Edit only what your row owns. If you need a change in another stream's area, put a thin stub on your side behind the exact name from the brief, and list it in your status as a request. Don't edit their files.
- **Shared hot files** belong to everyone: `agent_host/main.py`, `agent_host/system_prompt.py`, the IPC method registry, `ui/Package.swift`, `ui/AIAgentUI/State/AppState.swift` and `CLAUDE.md`. Keep your edits small and additive: append your own block, and never reorder or reformat someone else's lines. That keeps merges trivial.

## 2. Dependencies

- **Session 1 lands the run contracts first:** `agent_host/contracts/types/runs.py` (names exactly as brief 1A) and `docs/runs-protocol.md`. Make this a small early merge, within the first hour, before the rest of Session 1.
- **Sessions 2, 3 and 4** code against those exact names. Until they land, use a stub with the same names. Once they're on `main`, merge `main` and delete the stub. Never define your own run types.
- **Session 4 builds on the desktop app already on `main` and does not redo it.** That app is Codex's finished work: the native workspace window, inline Settings and the reliability fixes. Read `docs/desktop-reliability/HANDOFF.md` first.
- **Session 1 and Session 5:** a run gets its own `ShellSession` instance, and Session 1 does not change the shell engine itself (Session 5 owns it).

## 3. Merging to `main`: one at a time

`main` lives in the main checkout (`~/Developer/Personal AI Agent`), which every session shares. Never resolve conflicts there. Land only by fast-forward, holding the merge lock:

1. **In your own worktree:** `git merge main`. Fix any conflicts there, then run your tests.
2. **Take the lock.** It is atomic across worktrees:
   ```bash
   LOCK="$(git rev-parse --git-common-dir)/merge.lock"
   mkdir "$LOCK" && echo "<session name> $(date)" > "$LOCK/owner"
   ```
   If `mkdir` fails, someone else is merging. Wait for the lock to disappear (Monitor with an until-loop) and retry. Don't delete another session's lock.
3. **In the main checkout:** `git -C "/Users/muhammadabdullah/Developer/Personal AI Agent" merge --ff-only <your-branch>`. If that fails because `main` moved, release the lock and go back to step 1.
4. **Still holding the lock, verify `main` in the main checkout:**
   - the full Python suite (it has the native helpers that worktrees lack). It includes the
     soak gate, `tests/unit/test_soak_gate.py` (about 3.5 min on its workers): never deselect it
     for a change to backend state (stores, journals, runs, the Inbox, history);
   - `swift build --package-path ui`;
   - `swift test --package-path ui`.

   Run the Python suite and the Swift suite **one after the other, never at the same time**:
   `pytest -n 3` beside the full Swift suite pushed the load past 80 on 2026-10-27 and failed
   wall-clock budgets that pass alone. Heavy jobs go through `swift-slot.sh` (pytest too).

   If anything goes red, fix forward right away: fix in your worktree, then fast-forward again. Never release the lock with `main` red.
5. **Release the lock:** `rm -rf "$LOCK"`.

**The owner is away for long stretches.** Never wait for the owner's input, and never hold the lock while waiting on anyone. Send questions to the integrator session (`personal-ai-agent-da`). If a decision can't wait, make the sensible call, write it in your status doc, and carry on.

**Lock time limit: 45 minutes.**
- In the lock's `owner` file, include your check's log path, for example `Session N (branch) log=<path> <date>`, so its progress can be checked.
- If the lock is held past 45 minutes, the integrator (with the owner's standing authorization) messages the holder. If there's no progress (no new output for 10 minutes, or the check process is gone) and no release within 10 more minutes, it stops that check's processes and removes the lock, then tells everyone.
- `main` is never changed by this. The holder simply verifies again later.

**Never hold the lock on a hung check.** Run every verification under the lock with a hard time limit: `timeout 1800 poetry run pytest …` (a full suite takes about 11 minutes), and `timeout 1200` for the Swift steps. If a check times out, release the lock, investigate on your branch, and come back. On 2026-10-27 a check of main hung for 6 hours in a busy-wait (`WorkspaceService.settle()`) while every session waited behind it, until the owner had the lock cleared.

The main checkout has uncommitted files that aren't yours (for example `docs/backend-plan/*`). Never commit, stash or revert them. A fast-forward that would touch them fails safely; ask the owner if that happens.

## 4. Don't step on each other at run time

- **Never launch the app**, and never run `start_latest_app.sh` without arguments or `start_latest_app.sh stop`. `stop` kills every process in the checkout, including other sessions' runs.
- **Long suites go in background shells.** Every worktree has its own `ui/.build`, so builds don't block each other.
- **Status lines:** when you finish, update your row in the Status table of your brief.
