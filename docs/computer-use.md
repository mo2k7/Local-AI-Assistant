# Computer-Use Runbook

The computer-use feature lets the agent *drive the Mac* — it captures the screen,
sends the screenshot to Google's Gemini computer-use model, and replays the
returned actions (clicks, typing, scrolling, app launches, shell commands) on the
real machine. It is **fully autonomous**: once started, it runs the model→action
loop until the task is done, a safety limit trips, or you stop it.

> **Read the [Privacy reality](#privacy-reality) and [Autonomy & safety](#autonomy--safety-decisions)
> sections before using this on a machine with sensitive data on screen.**

---

## Starting / stopping a session

The session is driven over the WebSocket IPC as two JSON-RPC methods (registered
in `agent_host/main.py`, handled in `agent_host/core/handlers/infrastructure.py`):

- **Start** — `computer.start` with `{ "task": "<natural-language goal>" }`.
  Normally you don't call this by hand: asking the agent to use the
  `computer_use` tool emits a `delegate: computer.start` marker
  (`agent_host/adapters/tools/computer_use/plugin.py`) which the orchestrator
  turns into the round-trip. The backend replies `"started"` and then streams
  `computer`-domain lifecycle events (`step` / `done` / `error`) back to the UI,
  which drives the Spotlight presence overlay.
- **Stop** — `computer.stop`. Stops the runner's session
  (`SafetyGovernor.stop()`) and cancels any in-flight capture/execute requests
  (`PendingRegistry.cancel_all()`). The backend replies `"stopped"`.

### Kill switch — ⌘⌥Esc

Press **Command + Option + Escape** at any time to abort. This is wired in
`ui/AIAgentUI/State/AppState.swift` (`GlobalHotkeyManager.onKillSwitchPressed`):
it hides the presence overlay immediately and sends `computer.stop` to the
backend. It uses a dedicated kill-switch hotkey path so it does **not** clobber
the Cmd+K global hotkey.

---

## Safety limits

Every session runs under a `SafetyGovernor` (`agent_host/computer_use/governor.py`)
with a `SessionPolicy` (`types.py`) whose defaults are:

- `max_steps = 40` — hard cap on model turns.
- `max_seconds = 300.0` — wall-clock cap.
- `loop_repeat_limit = 4` — stops if the screenshot hash repeats (no-progress
  loop detection).

Hitting any limit ends the session with an `error` event (`max_steps`,
`max_seconds`, `no_progress`, or `killed`).

### Error recovery (Plan 5 Task 6)

- An **action that fails** (`execute` returns `ok=False`) is reported on its
  `step` event's `error` field and the loop **continues** — the model re-plans
  from the next screenshot.
- A **capture that fails / times out** (e.g. the app disconnects mid-session)
  emits a single `error` event (`capture_failed: …`) and stops cleanly, instead
  of wedging.
- `BackendOSActionClient` capture/execute requests time out after `timeout`
  seconds (default 30s). On timeout the pending request is discarded so it can't
  leak, and the `asyncio.TimeoutError` surfaces as a session `error`.

---

## Where the audit log lives

Every dispatched action is written to the encrypted, append-only audit log
**before** it executes (`handle_computer_start` registers
`audit_cb → AuditLogger.log_event("computer_action", {"action": action})`).

- Default path: `~/.local/share/ai-agent/audit.log`
  (`_default_audit_log_path()` in `agent_host/config.py`).
- Override with `AI_AGENT_AUDIT_LOG_PATH`.
- The log is AES-256-GCM encrypted and HMAC-chained (append-only) — see the
  security invariants in `CLAUDE.md`. **`run_shell` commands and `open_app`
  launches appear verbatim** in this log.

---

## Required macOS permissions

Computer-use refuses to capture or act unless **both** of these are granted
(`ComputerUseAgent.permissionsOK()`):

1. **Accessibility** — to move the cursor, click, type, and send key combos.
2. **Screen Recording** — to capture the screen the model reasons over.

If either is missing, capture/execute reply `error: "permissions_missing"`, and
(Plan 5 Task 1) the app now makes that **actionable**: it triggers the OS prompts
for the two permissions, raises `showPermissionsModal`, and posts
`.computerUsePermissionsMissing` to open the existing permissions surface
(`PermissionsView` / `PermissionsManager`). macOS TCC permissions cannot be
granted programmatically — the user must toggle them in
**System Settings → Privacy & Security**.

---

## Privacy reality

**Screenshots of your screen are sent to Google.** Each step uploads a JPEG of
the active display to the `gemini-2.5-computer-use-preview-10-2025` model
(`agent_host/computer_use/gemini_cu.py`). Anything visible — open documents,
messages, passwords, notifications — is included in that image. Do not run
computer-use over sensitive content you would not paste into a Gemini prompt.
Close or move private windows off the captured display first.

---

## Autonomy & safety decisions

- **Fully autonomous, no per-action approval.** The loop dispatches model
  actions without prompting. The only brakes are the `SafetyGovernor` limits and
  the ⌘⌥Esc kill switch.
- **No `run_shell` blocklist.** Shell commands the model emits run as-is in `zsh`
  (`run_shell` custom function, `agent_host/computer_use/gemini_cu.py` /
  `translate.py`). There is intentionally **no command allow/deny list** — the
  mitigations are the audit log (every command is recorded verbatim before it
  runs) and the kill switch. `_is_high_stakes()` in `session.py` flags shell and
  destructive-looking actions (`submit`/`send`/`buy`/`delete`/`password`) so the
  overlay can warn, but it does **not** block them.

If you need a stricter posture (per-action confirmation, a shell allowlist),
that is a future change — it is deliberately not enabled today.

---

## On-device / live verification checklist

The interception gap is **closed** and the reasoning path is **calibrated
against the live model** (2026-07-03). What remains is genuinely on-device: real
cursor/screen and (for voice) the local ML models. Status per task below.

**Done (verified):**
- §7 interception — `computer_use` runs the real session; the audit log shows
  every dispatched action (a live run logged 5 `computer_action` events where the
  old fabrication logged 0). Backends: `orchestrator.py` →
  `InfrastructureHandlers.run_computer_session`.
- Task 2 live calibration — multi-turn `build_contents`, real function vocabulary
  (`click_at`, `type_text_at`, `hover_at`, `scroll_at`/`scroll_document`,
  `drag_and_drop`, `key_combination`, `navigate`, `go_back`/`go_forward`,
  `open_web_browser`, `wait_5_seconds`), 0-999 coords, PNG capture, per-turn
  `url` — all reconciled against `gemini-2.5-computer-use-preview-10-2025` and
  pinned in `tests/unit/test_computer_use_translate.py`.
- Voice (§9) backend — STT/TTS/VAD pipeline + ternary `ask_user` + double-poll
  interrupts, all headless-tested; Swift audio layer compiles.

### Task 1 — permissions grant flow ⟦ON-DEVICE⟧
- With Accessibility **and** Screen Recording revoked, start a session.
- **Pass:** the grant prompt / permissions UI appears; after granting both and
  re-running, capture/execute proceed (no more `permissions_missing`).

### Task 2 — live Gemini-CU calibration ⟦LIVE⟧
`gemini_cu.py` (`_build_contents`, `_CUSTOM_FUNCTIONS`) and `translate.py` pin
**assumed** predefined-function names (`click_at`, `double_click_at`,
`type_text_at`, `scroll`, `drag_and_drop`, `key_combination`,
`open_web_browser`) and a **single-turn** content build. These must be
reconciled against the real model — **do not edit the fixtures blindly**:
1. ⟦LIVE⟧ Run one real `generate_content` with the computer-use tool against a
   captured screenshot; log the exact function-call `name`s and `args` keys.
2. Update `translate_call` **and** its pinned fixtures in
   `tests/unit/test_computer_use_translate.py` together to match the real
   names/arg keys, then `pytest tests/unit/test_computer_use_translate.py -v`
   → PASS.
3. Implement the real multi-turn `_build_contents`: after the first turn, for
   each executed call append a `function_response` part carrying
   `{text: status/url}` plus the new screenshot image (per the docs'
   `get_function_responses` shape) and the prior model turn. Keep
   `parse_response` (already unit-tested) unchanged.
4. ⟦LIVE⟧ **Pass:** a 3–5 step browser task drives multiple real model turns to
   a final text answer (the loop terminates correctly).

### Task 3 — coordinate calibration ⟦ON-DEVICE⟧
The model returns normalized coords; `coordinates.denormalize` maps them to the
`width_pt`/`height_pt` the Service reports, and `MacActionExecutor` replays via
CGEvent global points.
1. ⟦ON-DEVICE⟧ Run `MacActionExecutor().execute(.move(x: cx, y: cy))` for
   several known points; measure cursor landing vs. where a known UI element
   actually is on the captured screenshot.
2. If off, confirm `ComputerUseAgent.doCapture` reports the `width_pt/height_pt`
   the Service denormalizes against, and that CGEvent uses **top-left global
   points**; document the final mapping in a comment.
- **Pass:** clicking a denormalized model coordinate lands on the correct
  on-screen element within a few pixels, across the whole screen.

### Task 4 — acceptance: browser task E2E ⟦LIVE⟧
- From a clean state:
  `computer.start { task: "Open Safari, go to en.wikipedia.org, search for
  'computer mouse', and tell me the first sentence." }`
- **Pass:** the agent opens/uses Safari, navigates, searches, and reads the
  result back as a final answer; the Spotlight overlay tracks each action;
  ⌘⌥Esc stops it mid-run; the audit log shows every action. Record a screen
  capture of the run.

### Task 5 — acceptance: open_app + run_shell + native best-effort ⟦LIVE⟧
1. ⟦LIVE⟧ `task: "Open the Calculator app and compute 12 × 9"` (exercises
   `open_app` + native clicks).
2. ⟦LIVE⟧ `task: "Make a folder called demo on my Desktop"` (the model may pick
   `run_shell mkdir ~/Desktop/demo` or Finder).
- **Pass:** both complete; `run_shell` actions appear verbatim in the audit log;
  native-app clicks succeed often enough to be useful (note failure modes for a
  future Accessibility-API fallback).

### Task 6 — disconnection ⟦ON-DEVICE⟧
- The unit half is done (see [Error recovery](#error-recovery-plan-5-task-6)).
- ⟦ON-DEVICE⟧ **Pass:** killing the app mid-session stops the backend session
  within the timeout without wedging.

### Task 7 — performance ⟦ON-DEVICE⟧
- Step 1 (overlay throttle to ≤20 Hz, drop redundant states) is done in
  `PresenceOverlayController.update()`.
- ⟦ON-DEVICE⟧ Step 2: confirm per-step latency is dominated by the model call
  (~1–3s), not capture/encode. If capture is heavy, cap the PNG longest side
  (the existing `maxDimension = 2048` default is fine — normalized coords stay
  valid regardless).
- **Pass:** a 10-step task runs smoothly; the overlay doesn't stutter; CPU stays
  reasonable.

## Voice (§9) — talk to it while it works

Voice is a concurrent out-of-band channel, not a mode. The mic streams to the
backend (16 kHz PCM); the backend runs VAD/STT/TTS. It is fully **opt-in**: with
no models installed the pipeline degrades to silent and the rest of the loop is
unaffected.

### Enabling the local models
The engines load lazily and are absent from the default install (heavy wheels;
avoids breaking the Python 3.14 env). Install them when you want live voice:

```bash
poetry run pip install faster-whisper   # STT  (base.en; CPU int8 on Mac)
poetry run pip install mlx-audio         # TTS  (Kokoro-82M, on-device)
poetry run pip install torch numpy       # VAD  (Silero via torch.hub) + audio math
```

Toggles (all default to the engine, which self-disables if missing):
`AI_AGENT_VOICE_STT=off|faster-whisper`, `AI_AGENT_VOICE_TTS=off|kokoro`,
`AI_AGENT_VOICE_VAD=off|silero`, `AI_AGENT_VOICE_STT_MODEL=base.en`.

The Mac app needs **Microphone** permission (added to `Info.plist` /
`AIAgent.entitlements`); it prompts on first use.

### Task 8 — voice acceptance ⟦LIVE⟧
Start a computer-use session, then while it runs:
1. Speak an interjection ("actually, check AMD instead"). **Pass:** the overlay
   shows *Listening…*, the next reasoning turn incorporates it (no separate code
   path from a typed goal).
2. Trigger an `ask_user` (give a deliberately ambiguous task). **Pass:** the
   agent *speaks* a clarifying question (Kokoro), the overlay shows *asking…*,
   the loop pauses, and your spoken reply resumes it.
3. Say a stop-word ("stop"/"wait"). **Pass:** the session hard-stops immediately
   — same path as ⌘⌥Esc — even mid-action-boundary and even while it's speaking
   (half-duplex: mic muted during TTS, stop-words still honored).
- The grounding rule binds voice too (§11): a spoken *answer* that skipped
  grounding is refused the same way a typed one is; a spoken *question* is fine.
