# Computer-Use Runbook

The computer-use feature lets the agent *drive the Mac* — it captures the screen,
sends the screenshot to Google's Gemini computer-use model, and replays the
returned actions (clicks, typing, scrolling, app launches, shell commands) on the
real machine. You approve the **task** once before anything starts; after that
the model→action loop runs on its own until the task is done, a safety limit
trips, or you stop it — **except** for shell commands, actions Gemini flags with
a `safety_decision`, and high-stakes typing, which each need your explicit
approval (see [Approvals](#approvals-human-in-the-loop)).

> **Read the [Privacy reality](#privacy-reality) and [Autonomy & safety](#autonomy--safety-decisions)
> sections before using this on a machine with sensitive data on screen.**

---

## Starting / stopping a session

The session is driven over the WebSocket IPC as two JSON-RPC methods (registered
in `agent_host/main.py`, handled in `agent_host/core/handlers/infrastructure.py`):

- **Via the agent (normal path)** — when the model calls the `computer_use`
  tool, the orchestrator (`agent_host/core/orchestrator.py`) first asks **you**
  to approve the task (see below). Only after an explicit approval does it call
  `InfrastructureHandlers.run_computer_session`; denial or timeout launches
  nothing and the model is told the computer was **not** operated.
- **Start (from the app)** — `computer.start` with `{ "task": "<goal>" }`. The
  user starting it from the app is the task approval. The backend replies
  `"started"` and runs the session as a background task (so the client can
  still send `tool.confirm` / `computer.stop` while it runs).
- Either way the backend streams `computer`-domain lifecycle events (`step` /
  `done` / `error` / `approval_request` / `approval_resolved`) to the UI, which
  drives the Spotlight presence overlay and the approval prompt.
- **Stop** — `computer.stop`. Stops the runner's session
  (`SafetyGovernor.stop()`), cancels any in-flight capture/execute requests
  (`PendingRegistry.cancel_all()`), and resolves every pending computer-use
  approval (task or per-action) as **denied** immediately. The backend replies
  `"stopped"`. A client disconnect does the same for that client's session.

### Kill switch — ⌘⌥Esc

Press **Command + Option + Escape** at any time to abort. This is wired in
`ui/AIAgentUI/State/AppState.swift` (`GlobalHotkeyManager.onKillSwitchPressed`):
it hides the presence overlay and any approval prompt immediately and sends
`computer.stop` to the backend (which denies anything still awaiting approval).
It uses a dedicated kill-switch hotkey path so it does **not** clobber the Cmd+K
global hotkey.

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
**before** it executes (`run_computer_session` registers
`audit_cb → AuditLogger.log_event("computer_action", {"action": action})`).
Also logged:

- `computer_session` start/end. The free-text **task** and final **output** are
  recorded only as `task_sha256`/`task_chars` and `output_sha256`/`output_chars`
  unless `audit_include_prompt` is enabled (secure default: off); when enabled
  the text is also logged after the `redaction.py` pipeline.
- `computer_approval` for every approval decision (`approved` / `denied` /
  `timeout`), with the kind (`task`, `run_shell`, `safety_decision`,
  `high_stakes_text`) and the shown text as hash + length (text only when
  `audit_include_prompt` is on). A denied action is never logged as a
  `computer_action` because it never runs.

- Default path: `~/.local/share/ai-agent/audit.log`
  (`_default_audit_log_path()` in `agent_host/config.py`).
- Override with `AI_AGENT_AUDIT_LOG_PATH`.
- The log is AES-256-GCM encrypted and HMAC-chained (append-only) — see the
  security invariants in `CLAUDE.md`. **Executed `run_shell` commands and
  `open_app` launches appear verbatim** in the `computer_action` records.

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

**Screenshots of your screen are sent to Google.** Each step uploads an image of
the active display to **the model you selected in the app** — computer use runs
only on that model (there is no hidden substitute; if the selected model can't
do computer use, the task fails with an error naming it). An operator can pin a
model explicitly with `AI_AGENT_COMPUTER_USE_MODEL`, used only when no model is
selected (`agent_host/computer_use/gemini_cu.py`). Anything visible — open documents,
messages, passwords, notifications — is included in that image. Do not run
computer-use over sensitive content you would not paste into a Gemini prompt.
Close or move private windows off the captured display first.

---

## Autonomy & safety decisions

The model is an **untrusted principal**. Everything below fails closed: no
answer, a timeout, an error, the kill switch or a disconnect all mean *denied*.

### Approvals (human in the loop)

1. **Task approval — before any session.** `computer_use` is on the mandatory
   confirmation path (`ALWAYS_CONFIRM_TOOL_NAMES` in `orchestrator.py`, plus
   `destructive_tool_names` in `main.py`). It reuses the existing mechanism:
   `_pending_tool_confirmations[request_id]`, an `awaiting_approval` status, and
   the client answering `tool.confirm {request_id, approved}`. Denied / timed out
   (`confirmation_timeout_seconds`, 60s) → no session; the model gets
   `ok: false … the computer was NOT operated`, and a retry in the same request
   is refused without asking again. The system-prompt `request_permission`
   step is no longer the gate.
2. **Per-action approval — inside the session.** The session
   (`agent_host/computer_use/session.py`) awaits the injected
   `ActionApprovalClient` (`ports.py`; default `DenyAllApprover`) **before** it
   audits or executes:
   - every **`run_shell`** — the prompt shows the **exact** command;
   - every action from a turn carrying a Gemini **`safety_decision`** — the
     prompt shows the decision/explanation. Only after you approve is
     `safety_acknowledgement: true` sent back to Gemini for that call;
   - **typed text** matching the high-stakes hints
     (`submit`/`send`/`buy`/`purchase`/`delete`/`password`).

   Denied / timed out → the action does **not** run, no
   `safety_acknowledgement` is sent, the rest of that turn is skipped, and the
   function response tells the model the user declined so it can adapt or
   stop. Each approval uses a unique `cu-approval-<uuid>` id in
   `_pending_tool_confirmations` (owner = the session's client), so a late
   click can never approve a different action.
3. **The prompt** is a floating panel above the presence overlay
   (`ui/AIAgentUI/Views/ComputerUse/ComputerUseApprovalView.swift`), so it is
   usable while the main panel is hidden. It answers with
   `tool.confirm {request_id: <approval_id>, approved}`.

There is still **no shell allow/deny list**: the command you approve runs as-is
in `zsh`. `open_app`, clicks, scrolling and ordinary typing run without
prompting.

> **Residual risk:** the shell gate covers the `run_shell` *function* only. The
> model can still reach a shell through the GUI — e.g. `open_app("Terminal")`
> then `type_text_at(..., press_enter=true)` — and typed text is only gated when
> it matches the high-stakes hints (a typed `rm -rf ~` matches none of them).
> The task approval, the overlay, the audit log and ⌘⌥Esc are the brakes on
> that path.

### `navigate` only opens web URLs

`navigate` is executed with `NSWorkspace.open`, which would open *any*
registered scheme. Only `http`/`https` URLs with a host are allowed (a bare host
gets `https://`); `file:`, `javascript:`, `x-apple.systempreferences:`, `smb:`,
`zoommtg:` and the rest are refused — in `translate.py`
(`normalize_navigate_url`, the model is told why) **and** again in Swift
(`MacActionExecutor.validatedNavigateURL`, also enforced by
`ComputerAction.decode`).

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
- **Pass:** both complete; the `run_shell` approval prompt shows the exact
  command and nothing runs until you approve; approved `run_shell` actions appear
  verbatim in the audit log; native-app clicks succeed often enough to be useful
  (note failure modes for a future Accessibility-API fallback).

### Task 5b — approvals ⟦ON-DEVICE⟧ (unverified on a real Mac)
The approval flow is covered headlessly (`tests/unit/test_computer_use_approval_*.py`,
`test_computer_use_task_approval.py`, Swift `ComputerUseSafetyTests`). Still to
check on device:
1. Ask the agent to use the computer. **Pass:** the task prompt appears; Deny →
   nothing moves and the agent says it did not operate the computer.
2. Approve a task that needs a shell command. **Pass:** with the main panel
   hidden and the overlay up, the command prompt is visible and clickable above
   the overlay; Deny → the command does not run.
3. While a prompt is up, press ⌘⌥Esc. **Pass:** the prompt and overlay vanish at
   once and the session ends as `killed` (no 60s wait).
4. Unverified against the live model: whether Gemini accepts a function
   response for a declined `require_confirmation` call (no
   `safety_acknowledgement`). If it rejects it, the next turn fails as
   `reason_failed` — which is still fail-closed.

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
