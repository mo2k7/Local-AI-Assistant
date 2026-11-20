# Session 1: runs, steering, rich chat (status)

Branch `feat/runs-steering` (worktree `~/Developer/ai-agent-runs-steering`). Coordinator
`personal-ai-agent-da`. Offline verification only: the app was never launched, no live tests,
no live model calls. Earlier landings: d09f5ac0 / 5d2bd287 (runs, steering, rich chat),
26285fd9 (pause, waiting cards, incremental parser, Mermaid state / sequence / pie).

## This landing

| Piece | Commits | State |
|---|---|---|
| Rewind undoes approved plans (Phase 2 FileUndoPort subset, `files/plan_undo.py`) | a385b960 | Done; security review, no finding ≥ 8 |
| VoiceOver reads a diagram's start, end and edge labels | 85b81818 | Done |
| One pause control everywhere (Pause / Don't Pause / Continue, ⌘⌥P); Rewind on ended runs | aeecca38 | Done |
| A chat prompt stops taking pause and corrections before it says it ended | 9487ff1f | Done (real ordering bug) |
| A cancel while `shell.run` is still being sent stops the command | 9cc80abf | Done (real ordering bug) |
| Copy as Image and Copy Source for diagrams | ef09bd89 | Done |
| Native Mermaid class, ER and Gantt diagrams | 376d2757 | Done |
| The parser's 2,000-token budget measures thread CPU | d4c9590c | Done |

## What was found (measured, not guessed)

- **Why the owner said "the rewind doesn't work".** An approved `files apply` ends the prompt's
  turn without a function response, so rewind never saw the plan in the run's history (now a
  server-side ledger). The Runs window (Session 4) also offered Rewind only on live runs, while
  the backend rewinds an ended run by starting it again. And that window had no pause control
  at all.
- **"The peer has the message" happens before "the send returned".** The IPC bridge hands the
  bytes to the client, then still awaits its outbox bookkeeping (`mark_sent` on a storage
  worker). Two Session 1 paths changed state after that await:
  - Chat steering closed only in the `finally`, so a `prompt.pause` or `prompt.steer` right
    after "complete" was accepted for a prompt with no step left.
  - `shell.run` was sent outside the try that turns a cancel into `shell.stop`, so an
    interrupt, Stop or prompt cancel in that window left the command running in the app with
    nothing waiting for it.

  Both now change state before the visible send. Each has a RED test that triggers the peer's
  action from inside the delivery, so neither depends on load.

## Known failures on main, not this branch

- `tests/integration/shell_workload`: these 4 fail under load and pass alone, on this branch
  and on a clean main:
  - `test_sudo_without_touch_id_for_sudo_is_refused_with_guidance`
  - `test_sensitive_paths_never_reach_the_model`
  - `test_pip_download_through_host_scoped_proxy_and_direct_network_is_denied`
  - `test_cwd_and_exports_carry`

  The cause is Session 6's chat handoff on main: `_await_chat_handoff` waited only 5 s for the
  previous prompt's tail, so a follow-up sent right after "complete" was refused with
  `chat_busy`. Session 6's chat_busy slice fixes it.
- `test_runs_steering::test_interrupt_stops_a_running_shell_command_through_its_stop_path` was
  seen again on main in Session 3's landing check. That's the shell-send race this landing
  fixes (9cc80abf).

- Landing check (main 58d96344 merged in, the Swift and Python suites run in parallel):
  Python 9237 passed and 5 failed, all the same `chat_busy` handoff race:
  - `test_sensitive_paths_never_reach_the_model`
  - `test_tail_follow_in_the_foreground_times_out_card_less`
  - `test_background_job_listed_stopped_and_gone`
  - `test_secrets_never_reach_model_audit_or_drawer`
  - `test_card_less_round_trip_budget`

  Alone, 4 pass and the sensitive-paths test fails in 1 of 6 runs. In that run the turn is a
  `chat_busy` refusal 0.5 ms after the request, with no shell call made, so nothing was read
  and no card was skipped. It also passes on a clean main. Session 6's second chat_busy fix is
  queued. Swift: 2515/2515.

## Part C landing (rewind undoes a run's VM landings)

On top of Session 5's B+C (ceb982cb: `LandingUndo.reverse` checked fd-relative, `tokens_for`).
Scope: everything, because the slice changes Python and docs/runs-protocol.md.
- Swift: 2563/2563.
- Python (-n 3): 9335 passed, 3 failed. All three are timing budgets that ran while the full
  Swift suite loaded the machine (load 83), and all three pass alone:
  - `test_budget_recursive_walk_over_realistic_repo`
  - `test_real_bridge_blocked_outbox_cannot_extend_card_or_send_late`
  - `test_one_megabyte_output_to_model_text_budget`
- ruff and mypy: clean.
- The symlink-swap guard (f97a7024) passes now that B is on main.

## Not in this landing

- **Part C: rewind undoes a run's VM landings.** On `feat/runs-rewind-vm`
  (`~/Developer/ai-agent-runs-rewind-vm`, c76a271f + f97a7024), on top of Session 5's 61b1ec82
  (`LandingUndo.tokens_for`). It lands after Session 5's slice B, which carries the checked,
  fd-relative `LandingUndo.reverse()` (e22b3b6e, 5b7dc4ef); it gets rebased onto main and lands
  as its own slice. f97a7024's symlink-swap test fails on 61b1ec82 and passes on B (145/145 in a
  throwaway merge with 5b7dc4ef), so C can't go green on a base without that fix.

## Verification (pre-lock, this branch with main merged at 62b03168)

- Swift: build with tests. Filtered suites (Run, ChatPause, ChatSteering, Palette, Session1,
  Composer, RichMarkdown, Mermaid, SwiftMath, IconMap, Workspace): 545/545 before the diagram
  work. Diagram and rich Markdown suites after it: 71/71, plus 12/12 for the parser.
- Python: 8743 passed, 4 failed (the known Session 6 handoff failures above); ruff and mypy
  clean.
- The pause and steering fixes: 5 parallel copies of the pause, steering, prompt-steer and
  shell session-client suites through swift-slot at load 31 → 127: 5/5, 64/64 each.

## Rich chat: Markdown and LaTeX as models write them (fix/chat-math, 2026-10-27)

The owner: "the markdown formatting of the chat's text doesn't work where it incorporates LaTeX
natively inside the chat" and "markdown and LaTeX combined, of very high quality and clear".
Four root causes, all fixed:

1. **SwiftMath 1.7.3 lacks common model TeX.** 24 of ~150 everyday formulas fell back to Unicode:
   `\dfrac`/`\tfrac`, `\boxed`, `\operatorname`, `align`/`equation`/`gather*`/`array`, `\tag`,
   `\label`, `\nonumber`, `\implies`, `\lvert`/`\lVert`, `\dots`, `\bmod`/`\pmod`,
   `\overset`/`\underset`, `\underbrace`, `\varnothing` (`ModelMathCoverageTests`, RED against
   main's typesetter). `ModelTeX` rewrites them into TeX SwiftMath has, read the same way; a
   whole-formula `\boxed{…}` is drawn in a box; a matrix cell's leading minus is a sign.
2. **Emphasis around math showed literal `**`.** Each Markdown run was parsed alone; a line is
   now parsed once with formulas as placeholders (`RichMarkdownText.segments`, cached).
3. **Parser gaps.** `\[…\]` mid-sentence; currency before math ("$5, and x is $x$"); `|` inside
   table math; `$$a$$ text` swallowing the lines below it; bare `\begin{align}` with no
   delimiters; nested lists (levels, markers per level); while streaming: a half-arrived
   `\begin{`, a formula in a table row, an unclosed `**` (reads bold, an empty opener waits).
4. **The renderer switched mid-answer.** The chat bubble rendered prose through its own
   renderer (raw Markdown while streaming, formatted at the end) and switched to
   `RichMarkdownView` (13 pt, no line spacing, plain bullets) when the first `$` arrived. Every
   assistant answer now renders through `RichMarkdownView` in the bubble's own type
   (`RichMarkdownTypography`: size, face, line height, block rhythm, accented headings and
   markers), formatted while it streams. Math is set at the words' size; display math is
   centred and scrolls when wide; tables get a header band, wrap long cells and hug their
   content; inline code reads as a chip; quote bars match their text.

Gate: `RichChatGoldenTests` renders six Gemini-style answers (quadratic, calculus,
statistics table, linear algebra, physics with nested lists, code) in light and dark in a real
hidden window: every formula typesets, no streaming prefix ever shows raw TeX or `**`, OCR finds
none, text contrast ≥ 4.5 (median), calm when idle. `SMOKE_DUMP_DIR=<folder>` keeps the captures.
Deviation: the bubble's "lead paragraph" (first paragraph in title3 semibold) is gone with the
old renderer; answers read like the rest of the chat.

## Paused 2026-10-27 23:45 (owner's pause, relayed by the integrator)

- **Landed today:** 29305d19 (approval countdown, undo-ledger release, blackboard temp clean);
  31ba9476 (rich chat Markdown + LaTeX, above).
- **R1a** `feat/receipts-r1` @3c1126e6 (worktree `~/Developer/ai-agent-receipts-r1a`): current
  main merged (Session 2's `_send_final`/`_send_failure` kept beside the terminal notes), filtered
  Python checks green. Ready to land; scope Python (full pytest -n 3, ruff, mypy). Deferred with
  it: OperationJournal rotation (receipts read it by byte offset; rotation needs a generation in
  the offset, with R3).
- **R1b** `feat/receipts-r1b`: R1a + files/notes/shell recording; lands after R1a (merge main).
- **R2** `feat/receipts-r2` (worktree `~/Developer/ai-agent-receipts`, R1a/R1b/main merged):
  - backend (4d509082): `task.list` / `task.receipt` (UI-only, Mac app only), `receipt_wire`,
    docs/redesign-protocol.md §15 with examples checked against the real projection and the
    handlers, Swift fixture `tests/fixtures/redesign/task_receipt.json`. Python checks green.
  - app (WIP): IPCTaskModels, WireID, TaskListing, ReceiptWireMapper, ReceiptBuilder (host
    outcome wins, truncated counts, honest undone copy), TaskEventRouter (AppState routes `task`
    events before the seq guard), ReceiptCenter (receipt at run end on its own run row,
    refresh, open by id, reveal a created path), TaskHistoryStore + LiveTaskHistoryView,
    ReceiptFeatures seam (AppState wires `task.receipt` / `task.list`), live Onboarding row,
    Privacy retention row, plan sheet Open Receipt, notification click fetches by task id.
    Last full build of these suites: 217 tests, 3 failing checks, 2 fixed since (stub-pinning
    tests updated) and 1 a timing race in ChatHistorySmokeTests (light caught "Loading…"
    before the failed view; dark passed). Not yet re-run after the fixes.
  - Rulings: Task History leaves running tasks out (TaskHistoryItem.outcome isn't optional;
    they're live in the timeline). Still to do in R2: "Open in Terminal" selecting the
    receipt's command (`AppNavigation.openTerminal(selectingRun:)` + TerminalPanelView), and
    the notes drawer selecting a created note. R3: `files.undo`, LiveUndoBackend, Journal.merge,
    Undo All on the plan sheet.
- **Audit slice** `feat/audit-archive`: still parked for the owner's own OK in Session 1's window.
