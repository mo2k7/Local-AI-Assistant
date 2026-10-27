# Session 6: Desktop Speed, Parallel Chats and the Usage Meter

You are **Session 6**, one of several Claude Code sessions building the AI Agent macOS app in parallel. You run **headless**: nobody watches your window. Work alone, fast and to the highest quality, end to end, until everything below is on `main` and verified.

- **Project:** `/Users/muhammadabdullah/Developer/Personal AI Agent` (SwiftUI app in `ui/`, Python backend in `agent_host/`).
- **Coordinator:** the integrator session, **`personal-ai-agent-da`**. Send it your questions, decisions you need, milestones and landing requests with **SendMessage**. Never use AskUserQuestion; you're headless, so the owner can't answer it. When the owner has to decide something, message the coordinator and keep working on whatever doesn't depend on the answer.

## Read first
- `CLAUDE.md`, all of it: security invariants, rings, Theme-only UI, SF Symbols, light primary with dark and Reduce Motion, and build and test commands.
- `docs/superpowers/plans/2026-10-26-parallel-sessions.md`. These coordination rules are binding:
  - section 0: no shortcuts, end to end, **offline verification only**;
  - lanes and the merge lock, with `timeout` on every check under the lock.
- What the other sessions own:
  - Session 1: runs and steering (`agent_host/core/runs/`, `docs/runs-protocol.md`, the Run Board, chat steering);
  - Session 2: Inbox, skills and background tasks;
  - Session 3: mission control and the usage/spend engine (`agent_host/core/mission*`, `docs/mission-protocol.md`), plus Lead + workers;
  - Session 4: the desktop redesign (Workspaces → Runs window, branch `feat/runs-redesign`, landing soon);
  - Session 5: the VM and the shell.

## Owner goals (binding)
1. **Speed, reliability and very high responsiveness** of the desktop app and the chat UI. Set measurable gates and meet them with offline tests (signposts / main-thread CPU, like Session 4's `AI_AGENT_PERF_GATE`):
   - typing in the composer: under 16 ms per keystroke, with no main-thread stall over 8 ms while replies stream;
   - streaming at 60–120 fps with several chats answering at once;
   - switching chats in under 100 ms;
   - long chats stay smooth (lazy lists, bounded memory);
   - warm launch to ready in under 1.5 s;
   - no beachballs.

   Also find and fix reliability problems: dropped or duplicated messages, reconnects, races, leaks.
2. **Several chats at once, like ChatGPT or Claude.** The owner chose this:
   - a chat **keeps running when you switch away**;
   - several chats can answer at the same time;
   - the sidebar shows a **live dot** on chats that are working;
   - you get a **notification when a chat finishes or needs you**;
   - switching is instant, and each chat's state is isolated.

   Today the app keeps a single current request (for example `IPCClient.currentRequestId` and the single `currentToolCall`). Make that per-chat throughout. Build concurrency on Session 1's RunManager and governor, not a second system. Approvals stay per chat and never leak across chats.
3. **Live usage meter.** The owner chose "in chat + totals":
   - while a reply streams, a small meter under it shows **input, output and cached tokens plus cost, updating live**;
   - **each chat's total** shows in its header;
   - a **Usage page** shows **today and this month, by model and by chat**.

   Use ONE source of truth: the existing usage observers and price table (Session 3's mission/spend engine, and Session 1's run cost). Persist per-chat usage. Never store prompt text.
4. **Improve the desktop UI and the session chats.** Polish only, built on top of Session 4's window once it lands. Follow the Redesign rules in `CLAUDE.md`.

## How to work
- **Worktree:** `git worktree add ../ai-agent-desktop-perf -b feat/desktop-perf main`. Never switch the main checkout's branch.
- **Order:**
  1. Now, while Session 4 is landing: profile and measure first, write the performance gates, then fix backend and app reliability, per-chat request state, backend concurrency for parallel chats, and the usage data pipeline.
  2. **After Session 4's `feat/runs-redesign` is on `main`**: merge `main`, then build the UI parts (sidebar live dots, usage meter views, polish) in Session 4's new window. Don't duplicate its screens; extend them.
  3. To change another session's files, keep the change small and additive. Message the coordinator first if it's more than a few lines.
- **TDD:** a failing test, then the code, then a passing test, then a commit with a conventional prefix and the trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **No subagents.** Run tool calls in parallel and put builds and suites in background shells.
- **Offline only:**
  - NEVER launch the app, and NEVER run live tests; the Gemini key is off.
  - Allowed: `poetry run pytest` (fake LLMs), `swift build --package-path ui`, `swift test --package-path ui`, and `scripts/start_latest_app.sh frontend --assemble-only`.
  - Every check runs under `timeout` (1800 s for pytest, 1200 s for Swift).
- **Landing:**
  - Ask the coordinator for a slot; the current queue is Sessions 4, 3, 1, then the coordinator.
  - Merge `main` into your branch, verify there, take the merge lock, fast-forward `main`, verify `main` under timeouts, and release the lock. Release it immediately on any stall.
  - Land in coherent slices (for example 1) perf gates and reliability, 2) parallel chats, 3) usage meter, 4) UI polish) rather than one giant batch at the end.
- **Status:** keep `docs/superpowers/plans/2026-10-27-session6-status.md` updated, and message the coordinator at each milestone and landing.
- **Done means:** all four goals on `main`, reachable in the app (no stubs, nothing hidden), tests green, the status doc complete, and a final message to the coordinator.
