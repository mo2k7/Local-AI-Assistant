# Session 6: desktop speed, parallel chats, usage meter (status)

Branch `feat/desktop-perf` (worktree `~/Developer/ai-agent-desktop-perf`). Coordinator
`personal-ai-agent-da`. Offline verification only: the app is never launched, no live tests.

## Findings that shape the work (2026-10-27)

- **Two model calls at a time, total.** `RuntimeServices` runs every blocking model call
  (streaming included) in a `model` worker lane of capacity 2 with 8 waiters. A third chat or
  run streaming at once waits in that queue, and the wait counts against its own model timeout.
  Neither parallel chats nor Session 4's 8 streaming runs can be real until the lane follows
  the concurrency governor.
- **Owner chat prompts have their own fixed cap** (`MAX_CLIENT_PROMPTS = 2` per connection,
  8 total) beside the RunManager's governor: two systems.
- **The app tracks one prompt.** `IPCClient.currentRequestId` gates every status, stream, tool
  call, usage and completion; any other request's events are dropped. `ChatState` holds one
  `currentToolCall`. The legacy sidebar disables switching while a chat works.
- **Usage**: per-prompt `UsageMeter` (sink) + Session 3's process-wide observers and price
  table (`core/mission/pricing.py`); Session 1's runs fold usage into `cost_usd` through the
  same table. Nothing counts cached tokens, nothing is per chat or persisted, and the app sees
  usage only once, in the final `result.usage`.
- After Session 4 lands, the main window is the Workspaces → Runs window whenever the
  backend speaks `run.*`; there a "chat" is a run thread (follow-ups continue it). The
  single-chat surface (`DesktopTaskSurface`) stays as the fallback and as the document of
  record for `IPCClient`'s request tracking.

## Plan (slices land in this order)

1. **Perf gates + reliability.** Model lane sized from the governor; Swift perf gates
   (`AI_AGENT_PERF_GATE=1`): keystroke < 16 ms with no main-thread stall > 8 ms while
   replies stream, streaming several chats at the display's rate, chat switch < 100 ms,
   long chats lazy and bounded, warm launch to ready < 1.5 s; reliability fixes found on the way.
2. **Parallel chats.** Backend: one prompt per chat session at a time, owner chats admitted
   on the RunManager's governor (runs yield to the owner's chats), no fixed per-connection cap.
   App: `IPCClient` tracks every prompt by request id; per-chat state; switching while a chat
   works; live dots; notifications when a chat finishes or needs you; approvals stay per chat.
3. **Usage meter.** Cached tokens counted and priced; live per-request usage events; a
   persisted per-chat, per-model, per-day ledger (counts only); `usage.*` UI-only RPCs; meter
   under the streaming reply, chat totals in the header, Usage page (today, this month, by
   model, by chat).
4. **UI polish** in Session 4's window once `feat/runs-redesign` is on `main`.

## Status

| Slice | State | Landed |
|---|---|---|
| 1 Perf gates + reliability | in progress | |
| 2 Parallel chats | | |
| 3 Usage meter | | |
| 4 UI polish | waits for Session 4 | |
