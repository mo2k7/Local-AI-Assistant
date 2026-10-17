# Live Computer Use — Design

Date: 2026-10-17 · Status: design + builder-check answers recorded (§8a); awaiting owner approval
Mockup: `docs/superpowers/specs/assets/2026-10-17-live-computer-use-mockup.html` (open in a browser)
Supersedes the interaction model in `2026-06-24-computer-use-agent-design.md` and `docs/computer-use.md`;
keeps their security invariants.

---

## 1. Intent — why this exists

The owner wants a **real computer-use tool they can just talk to**: the agent drives the Mac like a
normal person would — browsing and filling forms, making *precise* edits inside documents and text,
using native Mac apps, chaining apps together — **live, visibly, and safely**, while the owner can
interrupt, steer, correct or veto at any moment and see the effect immediately.

What exists today (Oct 2026) is a screenshot → coordinates → synthetic mouse loop that (a) seizes the
real mouse, (b) is imprecise (coordinate guessing on a 0–999 grid), (c) has a thin presence overlay,
(d) was only verified headlessly, and (e) crashed/looped on first real use (fixed piecemeal). The owner
asked for it to be redesigned to be "live, reliable, not buggy, seamless in real time, instantaneous in
feedback".

## 2. Locked UX (the owner approved this mockup)

**Whole-screen control frame — "like Zoom remote control".** While a task runs, the entire display
gets a purple frame and a top control bar: `● Agent working · listening  [⏸ Pause] [↶ Undo]
[✋ Take over] [■ Stop]`. ⌘⌥Esc = Stop, always.

**The agent's own mouse arrow.** A purple arrow (same shape as the macOS pointer) labelled "AI Agent"
glides to each target, the target is outlined first, the arrow tip lands dead-centre, then it acts.
**The owner's own black cursor stays theirs** ("You").

**Live task panel** (right side): the task, steps done ✓, the step in progress (with what it checked,
e.g. "button found"), the next step, a mic strip, and a mode chip row: `Auto | Step-by-step | Guard: strict`.

**Push-to-talk voice, instant course-correction** (see §8a). Speech while the talk key is held is transcribed live; the panel
shows `🎙 Heard: "only the PDFs, leave the screenshots" → Adjusted plan`, and the agent changes course
at the very next step (in-flight reasoning is cancelled, not waited on).

**Steering channels (all four requested):** voice anytime · typed chat · point-and-click ("this one":
the owner clicks/drags on screen to indicate a target or region) · Step-by-step mode (agent proposes
each action and waits for a go-ahead).

**Guard stop for destructive actions.** Everything freezes on the exact target (outlined red, frame
turns red, bar shows `Paused — needs your OK`). A card shows *what* (e.g. the exact files / command /
recipient / amount), *why*, and `Deny · Show me first · Allow once · Allow for this task`, with a
countdown that **defaults to Deny**. Destructive = deleting/trashing, sending/submitting/posting,
purchases/payments, shell commands, system settings changes, closing/discarding unsaved work,
granting permissions, anything credential-related.

**Autonomy level:** autonomous by default ("Reliable, checks its work"): it verifies each step,
retries or asks when unsure, only stops for guarded actions or when the owner intervenes.

## 3. Goals

1. **Precise.** Acts on *elements*, not guessed pixels, wherever the app exposes them; text edits are
   exact (select this sentence / replace this word / reformat) and verified by reading back.
2. **Live & instant.** On-screen feedback (arrow motion, outline, panel line) appears before/as each
   action happens; control-bar actions take effect immediately; voice/typed corrections take effect at
   the next step with in-flight model calls cancelled.
3. **Reliable.** Every action has a pre-check (target still there, enabled, in view) and a post-check
   (state actually changed); failures are retried/re-planned, never silently reported as success.
   No crashes, no approval loops, no stuck "Queued" states.
4. **Safe.** LLM stays an untrusted principal: guard stop on destructive actions (default deny), audit
   everything before execution, kill switch, path/secret hygiene. Screenshots/AX text go only to the
   model the user selected.
5. **Model-agnostic.** Runs on the model the user selected (owner decision 2026-10-17: *only* that
   model, no silent substitute). Must not depend on a vendor-specific "computer use" tool.

## 4. Non-goals / anti-goals

- **Not** a remote-desktop / second-machine product; it drives *this* Mac.
- **Not** fully unattended overnight automation; a human is assumed present (guards default-deny).
- **Anti-goal:** fabricating success ("Done!" without having verified). A task is only reported done
  after a verified final state, otherwise it reports exactly what failed.
- **Anti-goal:** hijacking the owner's mouse/keyboard when not necessary, or leaving the system in a
  half-changed state silently.
- **Anti-goal:** asking for approval of the same thing repeatedly (the loop bug).
- **Not** in scope now: iOS, multi-display spanning tasks (primary display first — see §8), learning
  from past sessions.

## 5. Constraints (non-negotiable — from CLAUDE.md and prior owner decisions)

- Hexagonal rings; LLM = untrusted principal; audit log append-only, encrypted, **audit before execute**;
  ⌘⌥Esc kill switch; tests must never touch the production Keychain or real screen/mouse.
- Per-action approval for `run_shell`, Gemini/model safety decisions, high-stakes typing (owner
  decision 2026-10-17) — generalised here into the Guard.
- Computer use runs only on the user-selected model (owner decision 2026-10-17).
- Keys: Keychain storage, stdin handoff to the backend (already built).
- macOS: unsandboxed app; needs Accessibility + Screen Recording (+ Microphone for voice). The app bundle
  must carry every `*UsageDescription` (launch script now enforces this).
- No live computer-use runs by the builder agents (they'd seize the owner's mouse). Verification is
  headless + an owner-run on-device checklist.

## 6. The how — decided

### 6.1 Perception: hybrid "element map" (decided)
Each step the Mac side produces a **Screen State**:
- a screenshot of the target display (downscaled for the model), **and**
- an **element map** from the macOS Accessibility (AX) API for the frontmost app/window (plus menubar):
  for each actionable/readable element — stable id, role, label/title/value (truncated, secrets
  masked: `AXSecureTextField` values never read), frame, enabled/focused/selected, and for text
  elements the selected range and nearby text.
- The screenshot is **annotated with the element ids** ("set-of-marks") so the model can refer to
  `#42` instead of guessing coordinates.

The model chooses actions **by element id** whenever one exists; raw coordinates are a fallback for
apps that expose no AX tree (games, some web canvases) and must come with a short justification.

### 6.2 Actions: our own small, model-agnostic vocabulary via normal function calling (decided)
Not Google's `ComputerUse` tool (model-specific, imprecise). Proposed set (builder may refine names):
`click(el|x,y)`, `double_click`, `right_click`, `type_text(el, text, mode=insert|replace_selection|replace_all)`,
`select_text(el, range|match)`, `key(combo)`, `scroll(el|direction, amount)`, `drag(from, to)`,
`open_app(name)`, `focus_window(app, title)`, `navigate(url)` (http/https only — existing policy),
`run_shell(cmd)` (always guarded), `wait(ms)`, `ask_user(question)`, `done(summary, evidence)`.
Every action carries a one-line `intent` the panel shows ("Clicking Search to run the query").

### 6.3 Execution: Accessibility-first, cursor-preserving (decided)
The Swift executor performs actions via AX when possible (`AXPress`, `AXSetValue`/selected-text
range, `AXRaise`, menu actions), which **does not move the owner's mouse**. When an action needs real
input events (no AX action available, drag, canvas), it posts CGEvents and **restores the owner's
cursor position immediately after**. The purple arrow is a purely visual overlay animated to the
target; its motion is decoupled from the real cursor.

### 6.4 Verification loop (decided)
Per action: **pre-check** (element resolves, still at a compatible frame, enabled, on-screen; otherwise
re-perceive and re-plan) → **audit** → **act** → **post-check** (fresh Screen State; the model or a
deterministic check confirms the expected change — e.g. text value now contains the replacement,
window title changed, element appeared). `done` must cite evidence from the final Screen State.

### 6.5 Live loop & interrupts (decided)
- One session = an async loop in the backend; each model call is **cancellable**. Pause/Stop/Take over
  and new user input (voice/typed/point) cancel the in-flight call immediately; the next turn includes
  the user's message prominently ("User said: …").
- **Take over**: agent suspends, overlay shows "You're driving"; on hand-back it re-perceives and
  continues (the model is told what changed).
- **Undo**: best-effort per action type — text edits via the app's ⌘Z, file moves/trash via the
  operation journal, otherwise "can't undo this one" stated plainly. Never claims an undo it didn't do.
- **Step-by-step**: each proposed action is shown on screen (arrow on target + intent) and waits for
  Go / Skip / Stop.

### 6.6 Guard (decided)
A deterministic classifier on the *proposed action + its target* (role/label/app/URL/command) flags
destructive actions (list in §2) → Guard stop UI on the target, default-deny countdown (60 s),
`Allow once / Allow for this task` scoped to the session. The model's own safety signals also trigger it.
Unknown/ambiguous high-impact actions err toward guarding. Decisions are audited (hashes unless
`audit_include_prompt`). This replaces the current ad-hoc `_HIGH_STAKES_HINTS` text match.

### 6.7 Transport (decided)
Reuse the existing WebSocket JSON-RPC + `computer.*` lifecycle events, extended with: `screen_state`
(Swift → backend: screenshot + element map), `act` / `act_result` (backend → Swift → backend, with
pre/post-check data), `ui` events (panel lines, arrow targets, guard cards, mode), and control
messages from the overlay (`pause`, `resume`, `undo`, `take_over`, `hand_back`, `stop`, `step_go`,
`say`, `point`). Large payloads (screenshots) stay out of the audit log (hash only).

### 6.8 Voice (decided, builds on existing v1–v3)
Mic streams while a task runs (VAD/STT backend pipeline already exists, optional local models). Partial
transcripts show in the panel immediately; a final utterance becomes a steering message. If STT models
aren't installed, the mic strip says so and typed chat is the steering path (no crash, no silent drop).

## 7. Performance targets (my call — builder may tune)
- Overlay reacts to control-bar clicks in < 100 ms; Stop/⌘⌥Esc halts input injection in < 200 ms.
- Steering message → in-flight model call cancelled < 300 ms; next action reflects it.
- Perception (AX map + screenshot) < 400 ms for a typical window; element map capped (e.g. ≤ 400
  elements, depth-limited, visible-only) with truncation flagged to the model.

## 8. Left to the builder
- Exact action/event field names and Python/Swift module layout (respect the rings; core stays framework-free).
- AX traversal strategy, element-id stability scheme, caps, and how to mark/annotate the screenshot.
- Which deterministic post-checks exist per action type vs. model-judged ones.
- Multi-display: primary display first; others may be left for later if costly.
- Overlay implementation details (NSPanel levels, click-through vs. clickable control bar).
- How much of the existing `session.py`/`translate.py`/`MacActionExecutor` survives (rewrite authorised).

## 8a. Decisions from the builder check (2026-10-17)

**Owner answers:**
1. **The owner watches; their input = Take over.** The agent owns the screen while it runs. Any real
   owner mouse movement/click or keypress (not synthetic) immediately pauses the agent and switches to
   "You're driving"; the owner hands back to resume (the agent re-perceives first). No parallel
   working mode. Perception targets the agent's current app/window; the agent may bring it to front.
2. **App coverage: "pretty much everything, with safety built in extensively".** Tiers the builder
   should plan for, in this priority order:
   - Safari + Apple apps (Notes, TextEdit, Pages, Mail, Finder, Settings) — full AX precision.
   - Chrome — force web-content AX on (`AXEnhancedUserInterface`/`AXManualAccessibility`) for DOM-level
     elements; Electron apps (Slack, VS Code, Notion, Discord) — `AXManualAccessibility`, precision varies.
   - Canvas-rendered editors (Google Docs, Office web) — coordinate + keyboard fallback with
     screenshot-based post-checks; edits there are reported as "verified visually", never claimed exact.
   The guard and verification apply identically in every tier.
3. **Guard fires on every form submission** — any submit/send/"Next"/search/login-submit, plus the §2
   list (deletes, sending, purchases, shell, settings, discarding unsaved work, permissions,
   credentials). "Allow for this task" exists precisely to avoid repeated stops on, e.g., the same
   search box (see scope rule below).
4. **Voice is push-to-talk** (hold a key or the mic button in the control bar). Nothing else the mic
   hears steers the agent. Replaces "always listening" in §2/§6.8; the panel still shows
   `🎙 Heard: "…" → Adjusted plan` immediately after release.

**Already settled by earlier owner decisions:**
- Tasks still start with the one-time **task approval** (chat confirmation); everything after runs
  autonomously except guard stops. Starting tasks by voice outside chat is out of scope.
- `run_shell` asks **every time** with the exact command — "Allow for this task" never covers it.

**"Allow once" on every approval (owner request):** every prompt that asks the owner — the task
approval at the start, every guard stop, every `run_shell` command — offers **Allow once**, which
permits exactly that one action on that one target and nothing else (the next occurrence asks again).
Prompts show `Deny · Show me first · Allow once` plus `Allow for this task` only where that scope is
permitted (never for `run_shell`, payments/purchases, credential entry, or deletes — those offer
Allow once as the only "yes").

**My calls (owner may override):**
- **One guard level.** The "Guard" chip only shows that the guard is on (no relaxed mode).
- **"Allow for this task" scope** = the same guard *category* on the same target (same app + same
  element role/label, or same URL host for web forms) for the rest of the current task. It never covers
  `run_shell`, payments/purchases, credential entry, or deletes of different items.
- **After Deny or timeout:** the agent is told it was denied and must re-plan around it; that exact
  action on that target (and near-identical variants: same category + same target) stays denied for the
  session — it may not re-propose it. If no path remains, it stops and says what it couldn't do.
- **Voice can never approve a guard** (screen audio could otherwise approve a delete) — guards need a
  click/keypress on the guard card.
- **Live transcripts:** Apple Speech framework with `requiresOnDeviceRecognition = true` (audio never
  leaves the Mac), falling back to the existing backend STT; requires `NSSpeechRecognitionUsageDescription`
  in Info.plist (the launch script copies all usage keys). The agent does not speak aloud by default.
- **Model-agnostic** = any Gemini model in the app's picker via standard function calling; if the
  selected model can't take images or call functions, computer use refuses up front with a message
  naming the model. No provider-neutral second vendor in this phase.
- §9's checklist covers the four task families in §1 (browsing/forms, precise doc/text edits, native
  apps, multi-app workflows).

## 9. Done means
- Headless: full test coverage of the loop, guard, interrupts (pause/stop/steer/take-over/undo),
  pre/post-checks, element-id actions, coordinate fallback, cancellation timing, model-agnostic
  function calling; Swift tests for AX element map building (against a test window), executor,
  overlay state machine. No regression in the existing suites.
- On-device checklist the owner runs (documented): the four task families from §1, every control,
  voice steering, a guarded delete denied and allowed, ⌘⌥Esc mid-action.
