# Computer-Use — The Ambition

> **SUPERSEDED (2026-10-17 live redesign).** This document describes the retired computer-use loop
> (Gemini's computer-use tool, coordinate replay, `ActionApprovalClient`, server-side voice). None of
> it is the current design. See `docs/computer-use.md` (runbook and safety model) and
> `docs/computer-use-live-protocol.md` (wire contract). Kept for history only.

> **North star (the user's own framing):** *"Give this agent computer vision and
> use capabilities to use a computer like a normal human — and I can talk to it
> to do things."*

This document captures **what the computer-use tool is trying to be** — the
vision and the design that encodes it — and is honest about **what is real today
vs. still aspirational**. For the operational how-to, see the companion
[`computer-use.md`](./computer-use.md) runbook.

---

## 1. The one-sentence ambition

Turn a natural-language request ("open Safari and read me the first sentence
about the computer mouse") into the agent **actually operating the Mac the way a
person would** — looking at the screen, moving the real cursor, clicking, typing,
switching apps, running the odd shell command — with a **visible presence** so
you can watch it work, and a **kill switch** so you're never a passenger.

It is *not* a scripted RPA macro and *not* an API-only integration. The whole
point is generality: if a human could do it by looking at the screen and using
the mouse and keyboard, the agent should be able to attempt it too.

---

## 2. What "like a human" means, concretely

Four human faculties, each mapped to a real component:

| Human faculty | Agent equivalent | Where it lives |
|---|---|---|
| **Eyes** — see the screen | Screenshot capture of the active display | Swift `ComputerUseAgent.doCapture` → `Screenshot` |
| **Brain** — decide next action | Google's `gemini-2.5-computer-use-preview` reasoning over the screenshot | `agent_host/computer_use/gemini_cu.py` |
| **Hands** — move/click/type | Real `CGEvent` cursor, keyboard, and app control | Swift `MacActionExecutor` |
| **Presence** — be visibly "there" | Spotlight-style presence overlay that tracks each action | `PresenceOverlayController` (UI) |

Plus a **mouth/ears**: you talk to it in the normal chat, and it reports back a
final natural-language answer ("the first sentence says…").

---

## 3. The intended loop (perceive → reason → act → observe)

The heart of the ambition is a closed autonomous loop, expressed almost
literally in `session.py`:

```
capture screen  ──►  ask Gemini "what next?"  ──►  translate to a real action
     ▲                                                        │
     │                                                        ▼
observe result  ◄──  execute on the real Mac (cursor/keys/app/shell)
```

- **Perceive** — `os_client.capture()` returns a JPEG of the screen + its
  point dimensions.
- **Reason** — `gemini.next_actions(task, screenshot, history)` returns either a
  set of function-calls (click_at, type_text_at, open_app, run_shell, …) or a
  final text answer.
- **Act** — `translate_call()` maps the model's *normalized* coordinates and
  function names into concrete macOS actions, which the Swift executor replays.
- **Observe** — the new screenshot on the next turn *is* the feedback signal; the
  model re-plans from what actually happened, not from what it assumed.

The loop ends when the model returns text with no further calls (task done), a
`SafetyGovernor` limit trips, or the user hits the kill switch.

---

## 4. The architecture that realizes it

Deliberately **hexagonal** — the loop knows nothing about macOS or Google; it
only knows two ports (`ports.py`):

```
                 ┌───────────────────────────────────────────┐
   chat: "use    │            ComputerUseSession             │
   my computer"  │      (pure perceive→reason→act loop)      │
        │        └───────┬───────────────────────┬───────────┘
        ▼                │ GeminiCUClient port    │ OSActionClient port
  computer_use tool      ▼                        ▼
  → delegate marker   GeminiCU               BackendOSActionClient
        │            (Gemini preview)      (IPC → Swift agent over WebSocket)
        ▼                                        │
  computer.start RPC                             ▼
  (infrastructure handler)               Swift ComputerUseAgent
        │                                 • doCapture (Screen Recording)
        └── SafetyGovernor · audit_cb ────• MacActionExecutor (Accessibility)
            · presence overlay events      • presence overlay
            · ⌘⌥Esc kill switch
```

Key seams and why they matter to the ambition:

- **`OSActionClient` / `GeminiCUClient` Protocols** — the eyes and brain are
  swappable. `MockOSActionClient` + `ScriptedGeminiCU` drive the *entire* loop in
  headless tests, so the orchestration is verifiable without a Mac or an API key.
- **Delegation marker** — the `computer_use` tool is intentionally thin: it
  validates the task and returns `{delegate: "computer.start", task: …}`. The
  heavy loop lives in the infrastructure handler, launched as an IPC round-trip.
  This keeps the LLM-facing tool surface tiny and the risky machinery behind one
  auditable entry point.
- **Lifecycle events** — the session streams `computer`-domain `step`/`done`/
  `error` events back to the UI, which is what makes the presence overlay track
  the agent live.

---

## 5. Autonomy & safety posture (a deliberate stance)

The ambition explicitly favors **capability and flow over friction** — but with
real brakes, not none:

- **Fully autonomous within a session.** No per-action "are you sure?" prompts.
  Once you approve the task, the loop dispatches actions on its own — that's what
  makes it feel like handing the machine to a competent human, not clicking
  through a wizard.
- **No `run_shell` allow/deny list.** Shell commands the model emits run as-is.
  This is intentional generality, mitigated (not blocked) by the audit log and
  kill switch.
- **The brakes that *do* exist:**
  - `SafetyGovernor` — `max_steps=40`, `max_seconds=300`, and no-progress loop
    detection (`loop_repeat_limit=4`, trips when the screenshot hash repeats).
  - **⌘⌥Esc kill switch** — hides the overlay and sends `computer.stop`
    instantly, on a dedicated hotkey path so it can't be clobbered.
  - **Append-only encrypted audit log** — every dispatched action is written
    (AES-256-GCM, HMAC-chained) **before** it executes; `run_shell` and `open_app`
    appear verbatim.
  - **Amber high-stakes flagging** — `_is_high_stakes()` flags shell commands and
    destructive-looking text (`submit`/`send`/`buy`/`delete`/`password`) so the
    overlay can *warn*. It flags; it does not block.
- **Security tier T2 ("confirm once").** Per `schemas/computer_use.json`, starting
  a session is a one-time-confirm action: the agent confirms intent before
  handing over mouse/keyboard/app/shell control, then runs autonomously.

If a stricter posture is ever wanted (per-action confirmation, a shell
allowlist), that is a future toggle — deliberately off today.

---

## 6. Privacy reality (non-negotiable to state)

**Screenshots of your screen are sent to Google** — one JPEG of the active
display per step, to `gemini-2.5-computer-use-preview-10-2025`. Anything
visible (documents, messages, passwords, notifications) is in that image. The
ambition assumes an informed operator: move private windows off the captured
display before running it. Two macOS grants are hard prerequisites:
**Accessibility** (to move/click/type) and **Screen Recording** (to see).

---

## 7. Honest status — real vs. aspirational

The **shape** is fully built; the **last wire** and **live calibration** are not.

**✅ Real today**
- The full session engine: `session.py` loop, `SafetyGovernor`, `runner`,
  `translate`, ports, and the `computer.start`/`computer.stop` IPC handlers.
- Headless correctness: the loop, governor limits, and error-recovery paths are
  unit-tested against mock eyes/brain.
- Reachability: the model now *chooses* `computer_use` correctly (schema +
  routing playbook entry), and the Swift app has the two TCC grants applying
  (the `.app`-bundle-via-`open` launch fix).
- Safety scaffolding: audit logging, kill switch, presence overlay, amber
  flagging.

**⚠️ The gap that makes it "not work like described yet"**
- In the **active** execution path (`use_langgraph=False` → legacy
  `orchestrator.py`), the `delegate: computer.start` marker is **returned raw to
  the model instead of being intercepted**. `read_screen` has such an
  interception; `computer_use` does not. Result: the session **never runs**, and
  the model **fabricates** a plausible-sounding success. Proof: the audit log
  shows **0 `computer_action` events** for those "successful" runs.
- **Tier-4 live calibration deferred.** `gemini_cu._build_contents` is still
  **single-turn**, and the predefined function names/arg keys in `translate.py`
  are **assumed**, not reconciled against the real preview model. Coordinate
  denormalization needs on-device calibration too.
- **Live preview-model access unverified** — a hard prerequisite; if the API key
  can't reach `gemini-2.5-computer-use-preview`, none of the above can run.

**The path to fully realizing the ambition** (in order):
1. Intercept `computer_use` in the active orchestrator path and drive the
   existing `computer.start` session machinery, returning the *real* outcome to
   the model (kills the fabrication).
2. Verify live preview-model access (one probe call).
3. Calibrate against the live model: multi-turn `_build_contents`, real function
   names/arg keys, coordinate mapping — then the on-device acceptance runs in the
   runbook (Safari task, Calculator, folder creation).

---

## 8. The acceptance test that defines "done"

From the runbook, the canonical proof the ambition is met:

> `computer.start { task: "Open Safari, go to en.wikipedia.org, search for
> 'computer mouse', and tell me the first sentence." }`
>
> **Pass:** the agent opens and uses Safari, navigates, searches, and reads the
> result back as a final answer; the presence overlay tracks each action; ⌘⌥Esc
> stops it mid-run; and the audit log shows **every** action that ran.

When that runs for real — cursor visibly moving, Safari actually opening, a true
answer at the end, every action in the audit log — the tool is doing exactly what
it set out to do: **using the computer like a human, because you asked it to.**
