# Computer-Use Agent — Design Spec

- **Date:** 2026-06-24
- **Status:** Approved (brainstorm) — ready for implementation planning
- **Owner:** (you)

## 1. Goal

Give the agent the ability to **see the screen and use the Mac like a human** — open apps, operate native apps and the browser, and run Terminal commands — driven by natural-language tasks. Voice ("talk to it") is an explicit **fast-follow**, layered on after the computer-use core works.

## 2. Scope

**In (v1):**
- A dedicated **Computer-Use Service** that runs a screenshot → Gemini Computer Use → action → screenshot loop against the user's real Mac (main display).
- An **OS-Action Agent** (in the existing SwiftUI macOS app) that captures the screen and executes actions (CGEvent mouse/keyboard, `open_app`, `run_shell`).
- A **Spotlight presence overlay** showing the agent is in control, with an amber high-stakes escalation and a kill-switch hint.
- A **`computer_use` tool** in the main backend that delegates a task to the Service and streams progress.
- **Safety backstops:** global kill switch + full audit logging.

**Out (deferred):**
- Voice (STT in / TTS out) — fast-follow, sits in front of the same entry point.
- Multi-display targeting (v1 = main display).
- Accessibility-API (AXUIElement) element-level fallback for native apps the model fumbles — noted as a reliability upgrade.
- Driving machines other than the local Mac (the architecture allows it; not built in v1).

## 3. Locked decisions (with rationale + accepted risk)

| Decision | Choice | Why / risk accepted |
|---|---|---|
| Control surface | **Real Mac, full access** | Maximum capability; the model is effectively a trusted operator. |
| Grounding / brain | **Gemini 2.5 Computer Use (cloud)** — `gemini-2.5-computer-use-preview-10-2025` | Least code; reuses the existing `google-genai` integration. **Privacy note:** screenshots of whatever is on screen are sent to Google's API. User accepted. |
| Autonomy | **Fully autonomous** — no per-action confirmation | Frictionless. Backstops = kill switch + audit only. |
| `run_shell` guardrail | **No blocklist** | User explicitly declined a catastrophic-command blocklist. A hallucinated destructive command (e.g. `rm -rf ~`) *will* execute; only the kill switch + audit mitigate. Recorded as an informed decision. |
| Architecture | **Dedicated microservice** | Isolation (own failure domain / kill switch) + scalability (stateless, N sessions). Matches the "untrusted-LLM" containment ethos. |
| First target | **Full native control** (open apps, native apps, terminal) | Most ambitious; Gemini CU is browser-optimized, so native reliability comes from custom functions + best-effort pixel actions. |
| Presence | **Spotlight Focus + amber high-stakes escalation + kill-switch hint** | Draws the eye to where the agent acts; amber is a heads-up (not a gate, per full-autonomy). |
| Voice | **Fast-follow** | Separable subsystem; harden computer-use first. |

## 4. Architecture & topology

```
 You (typed in v1; voice fast-follow)
        │
        ▼
 ┌─────────────────────┐   "run computer task" ──▶        ┌───────────────────────────┐
 │  agent_host backend │   ◀── streamed steps/result      │  Computer-Use Service      │
 │  brain · convo ·    │ ═════════════════════════════════│  (NEW, isolated process)   │
 │  audit · modes      │                                   │  • Gemini CU see→act loop  │
 └─────────────────────┘                                   │  • session lifecycle       │
                                                           │  • safety governor         │
                                                           │  • per-step audit          │
                                                           └─────────────┬─────────────┘
                                              capture() / execute(action) │  ← OS-action contract
                                                                          ▼
                                                           ┌───────────────────────────┐
                                                           │  OS-Action Agent (Swift)   │
                                                           │  • ScreenCaptureKit (eyes) │
                                                           │  • CGEvent click/type/scrl │
                                                           │  • open_app · run_shell    │
                                                           │  • Spotlight presence      │
                                                           │  • kill-switch hotkey      │
                                                           └─────────────┬─────────────┘
                                                                         ▼  the Mac
```

**Three components, two interfaces.** The Service is the OS-agnostic orchestrator (portable, stateless, restartable). The OS-Action Agent is the *only* OS-specific, permissioned piece. The main backend delegates and keeps conversation coherence.

## 5. Component specs

### 5.1 Computer-Use Service (new, isolated Python process)
Reuses the existing `google-genai` client and audit-log libraries.

**Loop (per session):**
1. `capture()` → `{png, width, height, displayId}` from the OS-Action Agent.
2. Call `gemini-2.5-computer-use-preview-10-2025` with: task text, latest screenshot, prior turns, and tool config:
   - `types.Tool(computer_use=types.ComputerUse(environment=ENVIRONMENT_BROWSER, excluded_predefined_functions=[...]))`
   - `types.Tool(function_declarations=[open_app, run_shell, keyboard_shortcut])` (custom native primitives)
3. Model returns one or more function calls:
   - **Predefined** (browser-trained, coords normalized 0–1000): `open_web_browser`, `click_at`, `type_text_at`, `scroll`, `drag_and_drop`, key presses.
   - **Custom**: `open_app(name)`, `run_shell(command)`, `keyboard_shortcut(keys)`.
4. Denormalize coords against the captured display (`x = round(nx/1000 * width)`), map to an `execute(action)` call.
5. Agent executes → `{ok,error?}`. Service captures a fresh screenshot and returns a `function_result` (text `{status,url?}` + base64 PNG image) for **each** call.
6. Repeat until the model emits a final text answer (task done), or a safety cap trips, or the kill switch fires.

**Session lifecycle:** `start(task, policy) → session_id`; emits `step` events (action + thumbnail + high-stakes flag + status text); `stop(session_id)`. Stateless across sessions → supports N concurrent.

**Safety governor:** max-steps cap, max wall-clock cap, no-progress/loop detection (identical screenshot N times → abort), immediate kill-switch honoring. Every action → append-only HMAC-chained audit log. High-stakes classifier (`run_shell`, submit/send, purchase, delete, credential entry) sets the high-stakes flag (drives amber presence + flagged audit entry). **No `run_shell` blocklist (per decision).**

### 5.2 OS-Action Agent (in the SwiftUI macOS app)
**Contract:** `capture() → {png,w,h,displayId}`; `execute(action) → {ok,error?}`.

**Execution:**
- Pixel actions (`move`, `click_at`, `double_click`, `type_text_at`, `key`, `scroll`, `drag`) → CGEvent. **Requires Accessibility permission.**
- `open_app(name)` → `NSWorkspace`.
- `run_shell(command)` → `Process` (zsh -c). No filter (per decision); fully audited.
- `keyboard_shortcut(keys)` → CGEvent modifier+key.
- `capture()` → existing `ScreenCaptureService` (ScreenCaptureKit). **Requires Screen Recording permission.**

**Permissions:** first-run flow via `PermissionsManager` requests Screen Recording + Accessibility; the agent refuses to start a session until both are granted.

### 5.3 Presence Layer (Spotlight overlay, in the Swift app)
- A transparent, click-through, full-screen `NSWindow` (floating level, `ignoresMouseEvents = true`) above all apps.
- Renders: dim veil with a soft **spotlight that tracks the agent cursor**, a warm-glow **agent pointer**, and a **status caption** ("Clicking 'Compose'…").
- **High-stakes escalation:** on flagged steps the spotlight + cursor + a screen rim turn **amber**, and a stop-hint appears (`⌘⌥Esc to stop · <what it's about to do>`).
- Driven by the Service's `step` stream (each step → where / what / high-stakes).
- Tears down instantly on session end or kill switch.

### 5.4 Kill switch
Global `⌘⌥Esc` (reuses `GlobalHotkey`) → halt the Service session immediately, revoke control, tear down overlay. Mirrored as a menu-bar item. The Service treats the stop signal as the highest-priority event in its loop.

### 5.5 Main-backend integration
A schema-validated **`computer_use` tool** (input: `task` string + optional constraints) in `tools/executor.py`. When the agent (or the user directly) invokes it, the backend delegates to the Service and streams progress into the conversation + frontend. Plan/Teacher modes may later wrap it (e.g. preview the task before launch). Voice (fast-follow) sits in front of this same entry point; TTS can read the status captions.

## 6. Interfaces (concrete)

**Main ↔ Service** (delegate + stream): `computer_use.start{task, policy}` → stream of `{type: step|done|error, ...}`; `computer_use.stop{session_id}`.

**Service ↔ OS-Action Agent.** v1 routes these calls through the main backend (path: app ↔ backend ↔ Service) so the Swift app keeps its single existing IPC connection and the backend stays the hub; a direct app ↔ Service channel is a later optimization once the Service needs to drive agents independently. Calls:
- `computer.capture{}` → `{png_b64, width, height, display_id}`
- `computer.execute{action}` → `{ok, error?}` where `action` is one of the predefined/custom action shapes above (already pixel-denormalized).
- `computer.presence{state}` → drives the overlay (`idle|acting{x,y,caption}|highstakes{x,y,caption,hint}`).

## 7. Safety, accountability & privacy
- **Backstops only** (per full-autonomy): kill switch + complete audit trail. Every action — including the exact `run_shell` command string — is written to the append-only encrypted, HMAC-chained audit log.
- **Caps & loop-guard** prevent runaway/wedged sessions without gating normal actions.
- **Privacy:** full-screen screenshots are uploaded to Google's API every step. This is a real exposure of on-screen content (email, banking, messages, credentials). Accepted; documented here so it's a conscious, revisitable choice (a future privacy-tiered/local-grounding mode is the mitigation path).
- **Untrusted-LLM tension:** this feature deliberately relaxes the project's "LLM is an untrusted principal" stance for the computer-use surface. The microservice isolation + audit + kill switch are what remain of the containment model.

## 8. Testing strategy
- **Service loop + governor:** unit tests against a **mock Gemini** (recorded function-call scripts) and a **mock OS-Action Agent** — assert correct `execute()` calls, coordinate denormalization, cap/loop/kill behavior, and audit emission.
- **OS-Action Agent:** unit-test action-mapping + coordinate math; CGEvent/capture verified by manual/integration runs on a real Mac.
- **Presence overlay:** manual/snapshot.
- **Acceptance demo:** a scripted **browser** task end-to-end (Gemini CU's strongest area), plus an `open_app` + `run_shell` smoke.

## 9. Open questions / future
- Voice fast-follow (STT entry + TTS narration of captions).
- Native reliability upgrade: AXUIElement accessibility-tree actions where pixel-clicking is unreliable.
- Multi-display + Spaces.
- Scaling the orchestrator to drive multiple OS-Action Agents / machines.
- Optional later: privacy-tiered grounding (local on sensitive screens).

## 10. Build sequence (feeds implementation planning)
1. OS-Action Agent: `capture()` + `execute(action)` over IPC, permissions flow. (No model yet — driven by canned actions.)
2. Computer-Use Service skeleton: session lifecycle + the Gemini CU loop against the Agent, with caps + audit.
3. `computer_use` tool + delegation + progress streaming in the main backend.
4. Spotlight presence overlay + kill switch.
5. End-to-end hardening (browser demo, open_app/run_shell smoke), then voice fast-follow as a separate spec.
