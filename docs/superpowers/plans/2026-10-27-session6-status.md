# Session 6: desktop speed, parallel chats, usage meter (status)

Branch `feat/desktop-perf` (worktree `~/Developer/ai-agent-desktop-perf`). Coordinator
`personal-ai-agent-da`. Offline verification only: the app was never launched, no live tests,
no live model calls. Landed as one slice (approved: the pieces interlock).

## Goals and where they stand

| Goal | State |
|---|---|
| 1 Speed and reliability | Done. Gates below pass on the merged branch. |
| 2 Several chats at once | Done: backend admission, app per-chat state, live dots, notifications, both windows. |
| 3 Live usage meter | Done: cached tokens priced, persisted ledger, live meter, chat totals, Usage page. |
| 4 Desktop UI and session chats | Done for this slice: sidebar Chats (Session 4's window), meters, Usage page, chat dots; polish follow-ups listed below. |
| 5 Time to first token | Done: model catalog off the request path, overlapped embeddings, warm connection. |

## What was found (measured, not guessed)

- **Two model calls at a time, total.** The `model` worker lane had capacity 2; a third chat or
  run queued while its own model timeout ran down. Now sized from the governor (17).
- **One prompt per connection, two at most.** `IPCClient.currentRequestId` dropped every other
  request's events; switching chats *cancelled* the answering prompt. Backend capped owner
  prompts at 2 per connection beside the RunManager's governor.
- **Every token and keystroke redrew the chat window.** `ChatState.streamingText` and
  `currentInput` were `@Published`; every view observing the chat re-rendered. Streaming the
  visible chat cost p95 13 ms per frame; a keystroke ~12 ms.
- **Chat switch rendered twice** (before and after the history page) and the list drew from
  the top, then jumped to the bottom 80 ms later. Hot spots in sampled stacks: a main-thread
  `UserDefaults` write three times per switch, `DebugLogger.isEnabled` copying the whole
  environment per IPC log, `SkillModeStore` reading `UserDefaults` in the composer's body.
- **~0.9 s of our own overhead before the model (owner's log).** A stale model catalog fetched
  `GET /models` on the request path (every prompt after 10 idle minutes); memory recall made two
  embedding round trips back to back; httpx closed the provider connection after 5 s idle, so a
  prompt after a pause paid a new TCP + TLS handshake.
- **A follow-up right after an answer bounced** (`chat_busy`) once one prompt per chat applied:
  the answer reaches the app before its prompt finishes saving the turn. The first fix waited
  5 s for that tail, which a busy Mac outlasts (found by Session 1 after landing: 4 shell
  workload tests bounced at load ~100). The follow-up now waits until the tail really ends
  (deadline 120 s, only for a wedged save; Stop cancels the wait), tested with the tail held
  on a gate 6 s past the moment the server starts waiting, and mutation-checked (a 5 s cap or
  no wait both fail). A second, instant race remained (refusals within 1-3 ms in the landing
  check; Session 1's report also said 8 ms): a diagnostic on the workload backend caught the
  previous prompt's task already done while its done-callback had not yet released the chat.
  Now only a holder that has sent no answer and is still preparing or running refuses at once
  (`ChatAdmission.bind_task` knows its task); any other waits on the release itself
  (`ChatAdmission.wait_released`). Deterministic tests force that gap; three mutations
  (finished counted as answering, no wait, a sent answer ignored) each fail them.

## Gates (offline, real code paths)

| Gate | Budget | Measured (merged branch) |
|---|---|---|
| Five chats streaming, owner typing (`ChatPerformanceTests`, real window, keystrokes through AppKit) | streaming p95 < 4.17 ms, no frame > 8 ms, keystroke frame < 16 ms | p95 1.6 ms, max 3.9 ms, keystroke max 10.6 ms (best of 3, 120 Hz) |
| Chat switch, click to first frame (20 switches, answering and idle chats, 50-message histories) | p95 < 100 ms | p95 88 ms |
| Session 4's 8 runs streaming (`BoardPerformanceTests`, with the usage meter in) | p95 < 4.17 ms, max < 8.33 ms | p95 3.3 ms, max 6.9 ms |
| Long chat (always on) | 100 turns stay ≤ 50 rendered rows, no tracks left | pass |
| Send → model request (real server, fake model, `PERF_GATE=1`) | p95 < 100 ms | p50 8.5 ms, p95 17–21 ms |
| Backend first token → client | p95 < 50 ms | p50 2.4 ms, p95 2.9–6.7 ms |
| Provider connection after a 6 s pause (mock API, 150 ms per handshake) | no new handshake | 5.3 ms (156 ms with the old 5 s keep-alive) |
| Stale model catalog | no blocking fetch | < 50 ms for 5 prompts with a slow provider |
| Memory recall with 0.3 s embedding latency | one round trip | ~0.33 s (was 0.65 s) |
| Recall at Send for a draft prepared while typing (real MemoryManager + EmbeddingService, 0.3 s latency) | no round trip | 16 ms (317 ms unprepared): ~0.3 s saved per prompt |
| A reply's first words in the app (real AppState + IPC) | no coalescing frame | applied in the same main-actor hop (< 16 ms) |

Swift timing gates: `AI_AGENT_PERF_GATE=1 swift test --package-path ui --filter <name>`, run
alone. Python: `PERF_GATE=1` (conftest scrubs `AI_AGENT_*`). Diagnostics: `AI_AGENT_PERF_PROFILE`
(Swift) / `PERF_PROFILE=1` (Python) print per-source and per-step costs.

## What shipped

**Backend**
- `runtime_services.MODEL_LANE_CAPACITY` (governor ceiling + owner reserve).
- `core/services/chat_admission.py`: owner chats admitted on the RunManager's governor (one
  system), one prompt per chat (`chat_busy`, new stable reason), runs count the owner's working
  chats as load (`RunManager(external_load=)`, `capacity_changed()`); a follow-up to a chat whose
  answer already went out waits for its saving tail (bridge `terminal_sent`).
- `main.py` wires all of Session 6 with one `composition.build_session6(...)` call (usage
  meter, `model.warm`, `prompt.prepare`), 1,488 of the 1,500-line guard.
- Stale-while-revalidate model catalog; overlapped query embedding with a 2 s budget; one HTTP
  client with 240 s keep-alive; `model.warm` (UI-only) when the owner types.
- Speculative recall (`core/services/speculative_recall.py`, `prompt.prepare`, UI-only): after
  the owner pauses typing (1 s), the draft's query embedding is computed; at Send an identical
  prompt takes it (primed into the embedding cache) or waits for it if still computing. One
  embedding in flight, newest draft wins, held in memory until Send or 120 s, never stored;
  every one is a model call marked speculative (embedding price row, counts estimated) and a
  ledger bucket of its own. Owner decision (integrator, 2026-10-27): default ON, toggle in
  Settings › Privacy ("Prepare answers while I type"), listed under Sent to Gemini.
- Usage: `ModelCallUsage.cached_tokens` (+ suspect-count guard), per-row cached rates
  (`CACHED_PRICES_AS_OF`, agreed with Session 3), run cost uses them too (told Session 1);
  `core/services/usage_ledger.py` (observer, memory-only under a lock, async pump),
  `<state>/usage/usage.json` (counts only), `usage.summary` / `usage.chat` (UI-only),
  `usage.changed` broadcast, streaming progress from the provider's per-chunk counts.
  Wire: `docs/usage-protocol.md`.

**App**
- `IPCClient` tracks every prompt by request id; the visible chat's prompt is the foreground;
  `focus(requestId:)` replays a chat's track on return; `cancel(requestId:)`; disconnect ends
  off-screen chats as failures.
- `AppState` parks an answering chat when the owner switches or starts a new chat (rows, tool
  call, approval card, run-event mapper) and restores it; approvals stay in their chat.
- `ParallelChats` (per-chat activity entries) → `ChatActivityDot` in the chat sidebar, whose
  context menu stops a chat that is answering without opening it;
  `ChatNotifier` / `RunChatNotifier` (title and state only, never model text; clicks open the
  chat or reveal the run).
- Session 4's window: sidebar **Chats** (ids from the board index, each row observes its own
  run), **Usage** destination, meter under a run's latest answer, usage chip in the inspector.
- Usage meter: `UsageMeterStore` (fed synchronously by `SystemEventRouter`), `UsageMeterLine`,
  `UsageTotalLabel`, `UsagePageView` (today / this month, by model and by chat).
- Perf: `ComposerDraft`, non-published `streamingText`, prefetched one-turn chat switch,
  `defaultScrollAnchor(.bottom)`, coalesced bootstrap write, cached logger flag and skill mode;
  a reply's first words are applied in the same main-actor hop (no coalescing frame).

**Reliability fixes found on the way (each with a regression test)**
- Switching chats cancelled the answering prompt; starting a new chat routed the running
  prompt's events into the new chat.
- A follow-up sent the moment an answer landed could start before the previous turn was saved.
- A conversation deleted while another prompt read memory raised `Unknown session` out of that
  prompt's recall (`MemoryStore.load_records_by_ids`).
- `DebugLogger.isEnabled` copied the whole process environment on every IPC log call.
- With Session 1's pause after this step (merged 2026-10-27): pausing chat A and opening an idle
  chat B wiped A's pause (the composer cleared it whenever the chat on screen went idle), so back
  on A there was no Paused label and no Continue while the backend kept it parked; two chats
  paused at once overwrote each other; and an off-screen chat's "Paused after step N" note landed
  in the chat on screen. `ChatPause` now keeps one state per prompt (64, only ended prompts
  evicted), cleared only by that prompt's end (`IPCClient.onPromptEnded`: done, Stop, failure,
  dropped connection), and puts each note in its own chat's run. Agreed with Session 1.
- Switching away from an answering chat ended its run in the timeline (outcome "finished" at the
  moment of the switch, nothing recorded after it). The run now stays open off screen
  (`TimelineRunRecorder.park`/`resume`) and ends when its prompt does, with that outcome
  (`endParked`).

## Decisions made for the owner (cost if wrong)

- **HTTP/2: shipped behind h2's presence.** The owner approved h2; the integrator ran
  `poetry add "h2>=4.1,<5" --lock` (adds only h2, hpack, hyperframe). This session did not
  install it: that action was denied by its own permission check and was neither retried nor
  routed through another session. The client's `http_client_args` turns HTTP/2 on only when
  h2 can be imported (ALPN picks it with the provider; an HTTP/1.1-only server still gets
  HTTP/1.1); without h2 the same 240 s keep-alive pool speaks HTTP/1.1, so a missing optional
  package never breaks a model call. Tests: the switch follows h2; with h2 hidden a real
  streamed SDK prompt completes over HTTP/1.1; with h2 installed five calls (four concurrent)
  share one HTTP/2 connection (reported as skipped until h2 is installed). Remaining owner-side
  step: `poetry install` in the main checkout (the integrator runs it with the owner's
  approval), then that h2 test once.
- **No explicit provider context cache.** The static prefix (system instruction + tool
  declarations) is pinned byte-identical across a chat's prompts, so Gemini's implicit cache
  applies; the ledger reports `tokens_cached` to show it.
- **DB writes before the model call stay.** Measured ~6 ms total here. The request checkpoint
  is part of the prompt's own context (moving it changes the model input); delivery retention
  must settle before the first frame (a memory-off chat's frames never reach the durable
  outbox); memory-mode re-reads honour a mode switched off mid-request.
- **Speculative recall while typing: ON by owner decision** (above). Local-only prep (connection
  warm-up, static prefix identical across prompts) runs regardless.
- **One prompt per chat.** A second prompt to an answering chat is refused (`chat_busy`); the
  owner corrects a working chat with `prompt.steer`.
- **Run meters key on the run's prompt ids** (`run-…`, `run-….n`); the run card's cost stays
  Session 1's snapshot (same price table), so card and inspector never disagree.

## Seams with other sessions

- Session 4 (Claude.ai-style sidebar, landed 89fb86be): its Projects and Recents replaced the
  interim run-based Chats section (removed); each `SidebarChatRow` shows the chat's live dot
  (`ParallelChats.entry`) and, while it answers or needs you, Stop Answering
  (`ParallelChats.stop`). `WorkspaceDestination.usage` sits beside its project and chat pages. A
  chat deleted from its window (`session.delete`) still stops and discards a chat answering off
  screen, through `AppState`'s `session.deleted` handler.
- Session 1 (pause after this step, landed 26285fd9): `ChatPause` is per prompt with parallel
  chats (see the reliability fixes above), agreed with Session 1.
- Session 7 (memory architecture): extends this ledger and price table (one `PriceCatalog`,
  one `UsageLedger`): optional `ModelCallUsage` fields, a per-call journal fed by an observer,
  `call_cost` delegating to a Decimal catalog with these cached rates as one dated version.

## Follow-ups

- Switching to a never-opened chat still costs one full window render (~70 ms of SwiftUI layout
  in the legacy window); keeping the last few chats' views alive would make it near-zero.
- HTTP/2 (above). Explicit context caching if implicit hits turn out low in the ledger.
- Under heavy machine load (load average 50–200 tonight) the full Swift suite also fails
  accessibility-permission tests (no AX grant for the test runner) and shell/IPC timing tests
  (3 s `auth.hello`, process-group kills) that pass alone; my own parallel-chat tests retry a slow
  first handshake and wait up to 30 s. The always-on Python suites include load-sensitive shell timing tests
  (`test_sudo_with_touch_id_and_argv_injection`, `test_ten_megabytes_of_mixed_ansi_output`) that
  fail only under heavy machine load, identically on pristine `main`.
  The one Session 6 test that missed its deadline in a full run at load 109
  (`twoChatsStreamAtOnceAndNeitherAnswerLeaksIntoTheOther`, 30 s) is starved, not serialized: both
  chats share one socket and its one ordered receive loop by design (one main-actor hop per frame,
  no per-chat lock or actor), and the five-chat gate on that same path draws at p95 1.6 ms a frame.
