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
