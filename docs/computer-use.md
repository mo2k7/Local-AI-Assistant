# Computer Use — Live Design Runbook

Computer use lets the agent operate the Mac the way a person would: it looks at the screen, decides
one step, does it, and looks again. You watch every step on an overlay and can steer, pause, undo,
take over or stop at any time. Risky steps stop at a guard card that only a real click (and, for
high-risk categories, Touch ID or your login password) can approve.

This file describes the **live design** built in the 2026-10-17 redesign:

- the spec: `docs/superpowers/specs/2026-10-17-live-computer-use-design.md`;
- the wire contract: `docs/computer-use-live-protocol.md`;
- the owner's on-device checklist: `docs/computer-use-live-checklist.md`.

The [2026-10-21 improvement ledger](superpowers/plans/2026-10-21-computer-use/TASKS.md)
records the first nine improvements and the remaining fourteen designs. Offline results
and live verification limits are recorded alongside it.

The old loop (Gemini's computer-use tool, a whole-screen screenshot, coordinate replay,
`ActionApprovalClient`, server-side voice) is **retired**. `docs/computer-use-updated.md` and
`docs/computer-use-ambition.md` describe that loop and are kept only as history.

> Read [What is not protected](#what-is-not-protected) and [Privacy](#privacy) before you use this on
> a machine with sensitive data on screen.

---

## 1. Architecture

```
            Python backend (agent_host/computer_use/)                  SwiftUI app (ui/…/ComputerUse/Live/)
 ┌──────────────────────────────────────────────────────────┐        ┌──────────────────────────────────────────┐
 │ LiveSession (live_session.py)                            │ perceive│ ScreenStateProvider: AX element map,      │
 │  1 perceive ─────────────────────────────────────────────┼────────►│  target-app-only screenshot, secure-field │
 │  2 plan: Reasoner (reasoner.py) on the owner's model     │◄────────┤  redaction, URL scrub, perceive_id        │
 │  3 re-validate: actions.validate_action                  │ screen_ │                                           │
 │  4 guard: Guard.check (guard.py) ─► card ───────────────►│ state   │ LiveOverlay: steps, arrows, outlines,     │
 │      (tool.confirm ◄── real click [+ Touch ID])          │   ui    │  guard cards, steer field, push-to-talk   │
 │  5 pre-check: fresh perceive; same app/host, targets,    │◄────────┤ UserInputMonitor: owner take-over         │
 │      verdict                                             │ act     │ LiveActionExecutor: AX first, tagged      │
 │  6 audit (before execute)                                │────────►│  events second, expiry, perceive_id check │
 │  7 act ──────────────────────────────────────────────────┼◄────────┤ ComputerUseShell + ShellApprovalLatch     │
 │  8 post-check: did the screen change as intended?        │ act_    │ ComputerUseAgent: halt latch, kill switch │
 └──────────────────────────────────────────────────────────┘ result  └──────────────────────────────────────────┘
```

**One step** goes through these stages:

1. **Perceive.** The backend asks the app for a `screen_state`. That is an annotated screenshot of the target app only, plus an accessibility (AX) element map with ids, roles, labels, values and frames. Each perceive is numbered (`perceive_id`).
2. **Plan.** The reasoner sends the state, the history and your steering to **the model you selected**. It never substitutes another model. The model replies with one action, whose `intent` is shown to you. It may add notebook calls (`set_plan`, `remember`, `recall`, `complete_step`) to the same reply, before or after the action: they are applied first, in the model's order, then the one action goes through the normal path below. The action is the first non-notebook call; a later action is ignored (never queued) and the model is told so in its history, with a short reason when it was invalid. If the first action is invalid nothing runs, and a later action never takes its place.
   Thinking follows the chat's deep-think toggle: off (the default) keeps each step quick (Gemini 3+: `thinking_level` from `AI_AGENT_CU_THINKING_LEVEL`, default `low`; Gemini 2.5: a token budget from `AI_AGENT_CU_THINKING_BUDGET`, default 1024); on uses the same high-thinking setting as a deep-think chat. Other models get no thinking setting. It never changes which model runs.
3. **Re-validate.** `actions.validate_action` checks the action against the vocabulary and the same screen. This covers ids, coordinates, key names, text limits and shell characters.
4. **Guard.** `Guard.check` classifies the action. If it is risky, a guard card waits for you.
5. **Pre-check.** A fresh perceive must show the same app, window title and web host, the same targets (role, label and ancestry within 8 pt, or a unique semantic selector), approved scope and the same guard verdict. Equal-distance duplicate targets are refused. Otherwise the session re-plans instead of acting. The pre-check's perceives ask the app for no screenshot (`want_image: false`, protocol C17): nothing in the comparison reads pixels, and the secure-field scan and element map still run. The re-plan after a refusal is preceded by one full perceive, so the model plans on a real screenshot (except a `read_text` continuation screen, which reuses the pre-check's image-less one).
6. **Audit**, then **act.** The app performs the action, preferring AX actions over synthetic events.
7. **Post-check.** Check the observed result and any explicit expectation. A screen change alone is not proof that a document was saved. Only selection of a trusted native browser radio tab can receive one no-effect retry through the full pre-check; arbitrary buttons and uncertain writes are never replayed.

   **Settle re-read.** After a `click`, `double_click`, `key` or `navigate` whose post-check screen looks unchanged, the session waits `SessionPolicy.settle_ms` (300 ms by default; `0` disables it) and looks once more without a screenshot. If that look differs, it takes one full perceive and treats the action as effective, so a late effect is not mistaken for "no visible effect" and no click is repeated; if not, the post-check result stands unchanged. It happens at most once per action, counts as agent time (not owner wait), and a stop, pause or take-over cuts the wait short (the action is then recorded as done but unverified). Keys with no visible effect by nature (`cmd+c`, `cmd+a`, a bare modifier) skip it. It is an extra observation only, never an act: the acted-on element is found again on the late screen, so a tab or checkbox whose selection lands late counts as an effect (and earns no blind radio-tab retry), and a settle look that fails leaves the first post-check standing instead of ending the session. The end-of-session audit record carries `settle_seconds`, `settle_reads` and `settle_late_effects`.

**Python lane.** The backend modules are:

| Module | Role |
|---|---|
| `live_session.py` | the loop |
| `reasoner.py` | the prompt and reply parsing |
| `actions.py` | vocabulary and validation |
| `guard.py` | categories, cards and denials |
| `controls.py` | pause, step, take-over, steer and undo |
| `live_ipc.py` | outbox, pending ops, IPC adapters, guard prompt |
| `ports.py` / `screen_state.py` | parsers |
| `permissions.py` / `contracts/types/computer_scope.py` | immutable owner-approved task scope |
| `task_memory.py` | full task, plan and source-labelled notebook |
| `document_actions.py` / `targets.py` | bounded document results and semantic targeting |
| `action_plan.py` / `recovery.py` | checked short routines, retries and durable denials |
| `adapters/computer_checkpoints.py` | opt-in encrypted resumable progress |
| `agent_host/core/handlers/infrastructure.py` | the RPC handlers |

**Swift lane.** The app modules are:

| Module | Role |
|---|---|
| `ScreenStateProvider` / `AXElementMap` / `MarkAnnotator` | perception |
| `LiveActionExecutor` | acting |
| `LiveOverlay*` | the UI |
| `UserInputMonitor` | take-over |
| `PushToTalk*` | voice |
| `ComputerUseShell` (→ `ShellSession`) / `ShellApprovalLatch` | shell commands |
| `ComputerUseAgent` | session wiring |

### Starting, steering and stopping

- **Start.** You ask for the task in chat. The agent calls its `computer_use` tool and **you approve the task** on the approval card first; denial or a timeout launches nothing.
  - `computer.start` is a backend-internal / test entry point. The app's own gate refuses it: the app runs a session only after an owner-approved task.
  - Waiting for that approval, and the whole session, never counts toward the chat's prompt timeout (R112).
- **One driver.** Only one session runs at a time. A start while an act is still finishing says *"The previous action is still finishing — try again in a moment."*
- **Controls (`computer.control`):**
  - pause and resume;
  - **step mode**, where each step waits for **Go** or **Skip**;
  - **undo** of the last content-changing step: it restores a field's exact previous text, or tries a best-effort ⌘Z, and refuses steps it cannot undo;
  - **take over** and **hand back**.
- **Steering (`computer.steer`):**
  - type in the steer field, or hold **fn/Globe** (or the mic button) to talk; transcription is Apple Speech, **on device only**;
  - **point** at something on screen.
  - Steering interrupts the current wait. Your words reach the model as owner messages; pointing reaches it as a structured element and coordinates, never as free text.
- **Questions.** When the agent asks you something (`ask_user`), the question shows in the panel. Your next steer answers it, and a late answer to a closed question is dropped.
- **Kill switch: ⌘⌥Esc.** It works from any state; see [Kill switch](#kill-switch).
- **Controls stay clear.** While the agent runs, the command bar moves to a clear screen edge
  if it covers the agent's pointer or target. It stays still during approvals, pause, takeover,
  hand-back, and owner interaction with the controls.

---

## 2. Safety mechanisms (by ruling family)

The model is an **untrusted principal**. Everything below fails closed: no answer, a timeout, an
error, a disconnect, a stop or the kill switch all mean *nothing more happens* and pending cards
are denied.

### 2.1 Validation (actions.py)

- **One vocabulary.** Unknown actions and unknown key names are rejected. Key combos are canonical, with aliases folded and modifiers sorted (R39/R66).
- **Ids are per-perceive.** Every element-targeted act carries `expect_role` / `expect_label` (and `expect_to_*`), and the app refuses it if the element no longer matches (R6/R10/R11). Coordinates need an image that turn and a stated reason (R21/R31).
- **`type_text`:**
  - at most 10 000 UTF-16 units (R66);
  - no control characters except tab, newline and return, and no U+0085, U+2028, U+2029, U+000B or U+000C (R92).
  - If the app stops typing at a Return/Tab, the backend records only the prefix actually typed (`typed_chars`) and re-plans. It **never retypes** (R92).
- **`run_shell`:** NUL, C0/C1 controls, line separators, every Cf/Default_Ignorable code point, unassigned, private-use and surrogate scalars, and variation selectors are rejected (R68/R77/R78). Non-English letters stay allowed.
- **`open_app`:** never builds a filesystem path from model text. The app resolves the name by bundle id or by display name, only directly inside `/Applications`, `/System/Applications(/Utilities)`, Apple's `/System/Cryptexes/App/System/Applications` (Safari), or `~/Applications`. User Applications folders allow one subfolder level; symlink destinations must remain inside these allowed roots (R48/R55c).
- **`navigate`:** opens `http(s)` URLs only.

### 2.2 Guard categories (guard.py)

| Category | Typical trigger | "Allow for this task"? | Touch ID / password? |
|---|---|---|---|
| `delete` | Delete, Move to Trash, drag to the Trash, ⌘⌫ in Finder | never | yes |
| `send_submit` | Send, Submit, Return in a form, navigating to another host or with a query | yes (by target) | no |
| `purchase` | Buy, Pay, Checkout, Subscribe | never | yes |
| `shell` | `run_shell`; typing a command into a terminal; launchers | never | yes |
| `settings` | anything in System Settings | yes | yes |
| `discard_unsaved` | Don't Save, Discard, Revert | yes | no |
| `permission` | Allow, Grant access | yes | yes |
| `credential` | typing into a secure, secret-labelled or unknown field; keys into a secure focus | never | yes |
| `unknown` | activation on a canvas, unresolved target or opaque container with no stronger classification | never | yes |

**How actions are classified:**

- Word rules run on the target's label and enclosing context. Actual native ancestry distinguishes browser tabs from web purchase buttons. Intent cannot downgrade an unresolved click: without a stronger finding it is `unknown` and requires approval.
- The most severe category wins.
- Over-long content (more than 20 000 scalars) is guarded as `send_submit` "Content too long to check", allow once only (R82).

**Judge where the click lands (R104/R105/R105b/R107):**

- An element named by id is clicked at its frame centre. Whatever lies under that point is judged too, including every element tied for the smallest area. So a wrapper, row or same-frame parent can never hide a Send or Delete.
- When the landing element contributes the category, the card names it, e.g. `Click "Send" (inside "Message actions")`. Such a card is **Allow once** only.

**Containers (R95/R97):**

- A container is a web area, window, scroll area, group, split group, layout area, sheet, table, outline, list, browser, tab group or application, or anything covering at least 25% of the window. "The window" is the largest AXWindow, else the bounding box of all elements; never the screen size.
- A container is never task-allowed, and a denial on a container is keyed on the **point**. Denying one click on a web page does not block the rest of the page.

**Denials are sticky for the session:**

- A re-proposal is refused without asking again, however it is reworded.
- A re-proposal matches a denial by:
  - the same target key;
  - the same physical point within 8 pt (click kinds folded);
  - or the same landing element, whatever category it reports.
- A new task clears "Allow for this task" allowances but keeps denials (R29).

**Pre-check (R45/R86/R84):**

- The verdict, including the deny key, the set of landing elements and task permission, must be identical on the fresh screen, or the step is re-planned.
- The app refuses any act whose `perceive_id` is no longer its latest perceive.
- It also refuses any act read after `expires_at_ms`.

### 2.3 Guard cards and owner authentication (R32, R53, R64, R100, R101)

**Approving a card needs a real click:**

- Only a **real** click on the card approves. The click must be provably real HID input: not tagged as the agent's own synthetic events, `.hidSystemState`, and pid 0.
- It must be the mouse-up being dispatched right now, matching a real mouse-down on the same live card. Valid requests offer **Allow once**, **Allow for this task** where supported, and **Deny** immediately. There is no hover, dwell or scroll-to-unlock requirement (owner-directed simplification, 2026-10-21).
- The keyboard never approves, and voice never approves.
- Moving the pointer, scrolling, or calling an Accessibility action never approves anything. If the card moves or changes during a click, that click is invalidated.
- A warp of the pointer (it moved without a real event) refuses the next click, on the card too, until a real move enters the card or a control from outside (R80/R88b/R98).
- Actions granted by an owner-approved task `scope` skip the card but still write a `computer_guard` audit record (`scope: true`). In research scope, Enter in a page's search field keeps its card, because pages choose their own AX roles.

**What the card shows:**

- Long details remain scrollable without locking the decision buttons. If the payload is incomplete (`what_truncated`), Allow stays disabled: the backend must supply a complete request.
- Shell and credential cards are never shortened.

**Following the agent:** the overlay keeps a larger labelled pointer at the latest
target or tagged input position, including between actions while it plans. A halo and
1.4-second target/click rings make fast actions visible without delaying execution.
The marker yields while paused or taken over, clears at session end, and never receives
clicks. Pointer animation respects Reduce Motion.

**Owner authentication (R100):** for `shell`, `credential`, `purchase`, `delete`, `permission` and `settings`, Allow also requires **Touch ID**, or your login password on Macs without it.

- A fresh authentication context is used per card, with no reuse window.
- Cancelling sends nothing.
- The backend sends `owner_auth: true` on those cards. The app treats the union of that flag and its own list as authoritative.

**The overlay is hidden from Accessibility (R101).** Another process cannot find or `AXPress` the Allow button.

**Owner-away notification (A10).** When a guard card appears and the owner has given no real
input for 30 s (only real input counts; the app is never frontmost while the agent drives
another app), the app posts one macOS notification with a sound: the card's category title, or
only "Approval needed" for credential, shell and secure cards, never the agent's own words. It
has no buttons and never answers the card; clicking it only brings the overlay forward. It is
withdrawn when the card resolves. Notification permission (`[.alert, .sound]`) is requested once,
at the first task approval, fire and forget; if it is denied, the card simply waits without a
banner (`GuardNotifier`, `LiveSessionGlue`).

### 2.4 Shell commands (R55b, R99)

- **The latch.** `run_shell` runs only if `ShellApprovalLatch` holds the **exact** command.
  - The latch is filled only by a real-click (and authenticated) approval of that command's SHELL card.
  - "Once" is consumed by one run. "Task" lasts until session end, Stop or the kill switch clears it.
  - This is defence in depth against a buggy or compromised backend.
- **Disclaimed TCC.** The child is spawned with `responsibility_spawnattrs_setdisclaim`, so it does **not** inherit the app's Accessibility, Screen Recording or Input Monitoring grants. If the symbol is missing or the call fails, `run_shell` is refused.
- **Stopping a command.** The command's process group is killed on timeout, Stop, cancel and the kill switch.
- **The sandboxed engine (S7).** An approved command runs in the computer-use session's own
  `ShellSession` (`ComputerUseShell`), the chat shell's engine: a fresh `bash` under the same
  `sandbox-exec` profile (writes only inside the backend's allowed folders, which the `act`
  carries in `shell`; no network) and the same command checks. Its `cd` and exports carry over
  within the task; the session is terminated (process groups and jobs killed) when the computer-use
  session ends. An act without a valid sandbox runs nothing.
- **Rights on the card (Ruling 75).** The backend classifies each command with the chat shell's
  classifier. Network access, exact write paths outside the allowed folders (including the
  protected `.git` paths) and `open` are shown on the SHELL card and approved with Touch ID for
  that one run, which then runs elevated (fixed base environment, never the carried exports).
  The latch holds the command together with exactly those rights. sudo, interactive and
  app-control commands are refused before any card.
- **Output.** The act result carries the run's model text (`ShellRunResult.modelOutput`, one
  redaction pass). The backend redacts it again with the shell tool's pipeline, caps it at 4000
  characters with a marker and shows it to the model in history as untrusted data. It is never
  audited; a `computer_shell_result` record keeps the exit status or signal, duration, output
  size and a truncated flag (protocol C19).

### 2.5 Screenshots and redaction (R21, R22, R31, R54, R70, R75, R103)

**Only the target app is captured:**

- Screenshots contain only the target app's windows: never other apps, never this app's overlay.
- An image is sent only if every captured window matches a window the AX scan walked. Small floating layers such as menus and popovers are excepted.
- The image is rendered at most 1440 px on its long edge and sent as a JPEG (quality 0.8, `screenshot_mime: "image/jpeg"`, protocol C18). Redaction and the mark annotation are drawn first and the encode is last. The model is told the image's true pixel size and its pixels-per-point ratio (for example 0.98 for a 1440 px image of a 1470 pt screen), not the display's backing scale.

**Secure fields are redacted:**

- A value-free secure-field scan runs on **every** perceive, and every secure field is blacked out.
- If the scan cannot complete (a read error, a frameless secure field, a time budget exceeded), the state carries **no screenshot** at all. The model then works from the element list, and coordinates are refused that turn.
- Secure field values are never read; they are `""` on the wire.

**Chromium-style apps get no image until their AX tree is ready.** This covers Chrome, Electron and Codex-style apps, detected by their bundle *structure*. The rules:

- No image is sent on the first perceive after AX is enabled for them.
- No image is sent for 2 s after the enable.
- No image is sent while any web area is empty or unreadable.

**URLs are scrubbed.** Anywhere a URL appears (address bar, labels, values, titles), userinfo and fragments are removed and credential-like query values are replaced with `REDACTED`.

### 2.6 Real-input provenance (R41, R58, R63, R79, R91, R102, R106)

The two directions use different tests:

- Approving anything requires the strict "provably real hardware" predicate (§2.3).
- Detecting **you** uses the opposite, fail-toward-pause rule: any input event not tagged as the agent's own counts as yours.

**The steer field accepts only what you typed:**

- It is an AppKit text view with a shadow buffer built from real keystrokes only. That includes IME composition, option-key accents and a real ⌘V.
- AX value-setting, context-menu paste, drag-and-drop and undo all **taint** the field. A tainted message is not sent, and the field asks you to retype.

**Push-to-talk:**

- It starts only on provably real input.
- It is force-ended, with nothing sent, when the overlay suspends for an agent action, the panel hides, or you Stop.
- Typed and spoken steers are owner-level messages. They never approve a card.

### 2.7 Take-over (R41, R60, R74)

- **Your input pauses the agent.** Any real mouse or keyboard input of yours outside the overlay takes over: the agent pauses (`taken_over`) until you hand back.
- **Password fields.** When secure keyboard input turns on (you focus a password field), the agent pauses and shows why.
- **The app enforces it too.** While you hold control, the app refuses every perceive and act (`ownerHolds`), independently of the backend.
- **Returning control.** Resume, Hand back and an approved guard wait until the pointer leaves the
  controls and stays still for 350 ms. The bar explains the wait; work remains paused throughout.
  Further clicks, typing or scrolling cancel the handoff and keep you in control. Stop and ⌘⌥Esc
  still stop immediately. Hand back also clears a pause that preceded your takeover.

### 2.8 Kill switch

**⌘⌥Esc** works from any state:

- the app halts locally at once;
- in-flight acts stop between steps;
- the shell latch is cleared;
- push-to-talk is disarmed;
- pending cards are denied;
- `computer.stop` goes to the backend, which stops the session, denies everything pending and shows `stopped`.

While the app's `halted` latch is set it refuses every perceive and act. Only an owner-approved new task clears it (R72/R85/R96).

### 2.9 Limits, timeouts and audit

**Limits.** `SessionPolicy` (`types.py`) sets:

- Unlimited steps by default (`max_steps=None`); a trusted caller can still set an explicit finite step budget;
- Live launchers use 3600 s of **agent time** and 2000 model calls by default. The host can set `AI_AGENT_COMPUTER_ACTIVE_SECONDS` (60–86400) and `AI_AGENT_COMPUTER_MODEL_CALLS` (1–10000); model actions cannot raise them. Direct construction of `SessionPolicy` retains the conservative 600 s default. Time spent waiting for guard cards, questions, step-mode Go, pause and take-over is excluded. The session is also exempt from the chat's prompt timeout;
- 4 identical screens in a row ends the session as *no progress*;
- repeated cycles of 2–8 states and three failures of the same semantic action stop retries; reading successive document chunks counts as progress;
- 5 s per perceive (one retry);
- 90 s per model call;
- an act wait of `max(act_timeout_s, 3 s)` (15 s), or 60 s for a `run_shell` act (`shell_act_timeout_s`, R111). The app kills the command when its act expires.

**Timeouts.** A timed-out act or an `outcome_unknown:` reply blocks further mutations, Undo and successful completion, including after a saved resume. Read-only inspection can continue, but a new owner-approved task is needed to act again after manual inspection. Late replies for expired ops are dropped and audited.

**Owner holds (R110).** A pause or take-over during a perceive (including the pre-check) is an interruption, not a failure: the session waits for the hand-back and looks again. The app's `owner_hold:` replies get the same treatment.

- An act cut off by a hold is an unknown outcome and is never retried.
- A hold during the after-act look records the act as done but unverified.

**Audit.** Every action is written to the encrypted, HMAC-chained audit log **before** it is executed.

- **Record types:**
  - `computer_session`, `computer_action`, `computer_guard`, `computer_ask`, `computer_done`, `computer_session_end`;
  - `computer_late_reply`, `computer_ask_late_answer`.
- **Free text is stored only as a hash and a length.** That covers the task, intents, card text and typed text. Plain text is added only with `AI_AGENT_AUDIT_INCLUDE_PROMPT` on.
- **Typed text is never stored in the audit log.** Opt-in notebook checkpoints can contain owner-approved task text and findings, subject to the exclusions below.
- **Credential and secure-target records are bare** (R71/R83): action, category, `credential: true` and a length or key count only. They carry no hash.
- **Path.** The log lives at `~/.local/share/ai-agent/audit.log`; `AI_AGENT_AUDIT_LOG_PATH` overrides it.

---

## Long tasks, scopes and document work

The tool still requires initial owner approval. Optional `scope` narrows authority:
`research` names exact DNS hosts and permits known-destination navigation, search and reading;
`document_edit` names exact bundle IDs and window titles. Unknown link destinations, other
hosts/windows and high-risk actions are refused inside these narrow scopes. General control
uses `standard` and retains per-action guards. A window title is not a persistent document ID;
identically titled windows require caution until the separate focus-protection design is built.

The full task is retained up to 200000 characters. `set_plan`, `remember`, `recall` and
`complete_step` maintain at most 100 requirements and 200 findings of 4000 characters each.
Existing requirements/findings are never silently evicted. Notes remain untrusted evidence;
completion of a plan step requires currently visible text. In a multi-call reply `complete_step` still checks its evidence on a freshly read screen, and a note the notebook refuses becomes a failed history entry while the other notes and the action proceed. `computer_session_end` reports how many replies held more than one call as `multi_call_replies`.

`done` is accepted only when its evidence is on the fresh final screen **and** every step of a set plan is complete (each step was verified when `complete_step` ran; steps are not re-checked on the final screen, so multi-app tasks can finish). With open steps it is refused: the session goes on and the model is told which steps remain; repeated refusals with no progress, or a budget or refusal limit, end it with `ok=false` and `verified="partial"` (alongside `exact`, `visual`, `none`), and the owner sees `Stopped: <reason>. Done: "<titles>". Not finished: "<titles>"` (step titles are model text: quoted, one line, capped). The audit's `computer_session_end` keeps only ids and counts in `error`; the titles are under `text.error`, hashed like other free text. The final look asks the app for no screenshot (`want_image: false`, protocol C17): the evidence check reads element labels and values, the window title and the URL, never pixels. Only the `visual` fallback (evidence not in the text, but the screen unchanged since `done` was planned, as on a canvas) takes one more, full, perceive, because it requires the final screen to carry a screenshot.

`read_text` reads native nonsecure text in chunks of at most 8000 UTF-16 units, with total
length, `next_offset`, `complete` and a SHA-256 revision. Follow offsets and restart when the
revision changes. `edit_text` needs that revision and one unique exact match; native selection
editing and full-text readback preserve text outside the match. Unsupported editing is refused
without replacing the whole field. A verified edit is **not proof of saving to disk**; verify
Save and reopening through the app. Rich layout, canvas content and arbitrary applications
do not gain universal read/write support from these primitives.

Semantic selectors contain exact bundle, window title, role, label and optional ancestor roles.
They must resolve uniquely on fresh state. `observe` waits up to ten seconds for an explicit
condition without another model call. `sequence` queues 2–5 navigation/read steps, each with a
fresh selector and expectation; owner input, a guard boundary, mismatch or uncertainty discards
the remainder. A queued `type_text` fills one form field per step (mode `insert` or `replace_all`
only, text with no newline, return or tab, and never a secure field); every step still goes
through `Guard.check`, the permission check, the fresh pre-check and audit-before-act.
A step with more steps queued after it is post-checked without a screenshot (only its expectation
and the next step's pre-check read that screen; protocol C17); the last step's post-check is a full
perceive, and a routine that stops early is followed by one full perceive before the model plans.
Neither feature changes the selected model or its thinking level.

`save_progress: true` explicitly requests local encrypted checkpoints in initial approval.
They contain the task notebook, scope and denial identities, but no screenshots, native handles,
raw commands or approval grants. Known credential patterns are refused; this is not universal
secret detection. Resume expires after seven days; expired files are removed on the next store
access (bounded cleanup). `resume_id` requires fresh approval of the same task and scope. An
in-flight/uncertain action prevents automatic resume. Checkpoint IDs are returned with outcomes;
without opt-in, progress remains in memory only. Files use a separate derived encryption key
and atomic writes, and do not modify audit history.

Approval copy describes a **proposed** effect, never a completed purchase. The controls remain
Deny, Allow once and, when permitted, Allow for this task. Touch ID authenticates that approval;
it is not evidence that a purchase happened.

---

## What is not protected

These are known limits. Several are on the on-device checklist.

- **Escaping the process-group kill.** A shell child that calls `setsid`, double-forks, or starts through `open` / `launchctl` leaves the process group and survives Stop and the kill switch.
  - A disclaimed child that itself asks for Accessibility or Apple Events can trigger a macOS permission prompt *in its own name*. Clicking Allow there grants it.
- **Word lists are English.** Guard word rules (Send, Delete, Buy, …) do not recognise other languages. A Send button labelled in another language is unguarded unless another rule catches it, such as Return in a form, a submit role or the intent fallback.
- **Canvas apps.** Apps with no useful AX tree (`tier: "canvas"`) provide insufficient effect information. Activating an unknown target requires an explicit authenticated approval; the system cannot explain or verify every canvas operation.
- **VM and remote-desktop windows.** Inside a VM, Screen Sharing or a remote-desktop window, the whole guest is one opaque element. The guard cannot see what a click inside it does.
- **A password revealed in a plain field.** A password shown in a non-secure field ("show password", or pasted into a note) is an ordinary value. It can appear in the screenshot and the element map sent to the model.
- **Other apps' synthetic input.** Approval needs real hardware input. Take-over, however, counts *any* untagged input as yours, so another process posting events pauses the agent (safe, but noisy).
- **Scan/capture race.** The secure-field scan and the screenshot are not atomic. A secure field that appears between them, inside an already-matched window, can be missed for one frame.
- **Multi-display.** The overlay covers the primary display. A guard target on another display keeps Allow disabled.
- **VoiceOver.** VoiceOver cannot operate the overlay, because it is deliberately hidden from Accessibility.

## Privacy

**Screenshots and the element map go to Google.** Each step sends them to the model you selected:

- an image of the **target app's windows**, with secure fields blacked out;
- the visible element labels and values (values up to 200 characters, secure ones empty);
- the window title and a scrubbed URL.

Anything visible in that app is included. Do not run computer use over content you would not paste into a Gemini prompt. Voice never leaves the Mac; transcription is on device only.

## Required permissions

| Permission | Why | Without it |
|---|---|---|
| Accessibility | read the element map, AX actions, synthetic input | no session |
| Screen Recording | screenshots | the task is denied and the permissions onboarding opens |
| Input Monitoring | take-over keyboard detection | the monitor falls back (key events need Accessibility); the panel shows "degraded" |
| Microphone + Speech Recognition | push-to-talk | type instead |
| Notifications | owner-away banner at a guard card (A10; asked at the first task approval) | the card waits on the overlay without a banner |

Set **System Settings → Keyboard → "Press 🌐 key to: Do Nothing"** so fn/Globe reaches push-to-talk.
TCC grants survive relaunches only with stable code signing; `scripts/start_latest_app.sh` handles
that.

## How to run it

1. Backend and app: `./scripts/start_latest_app.sh` (clean build of both). You can also run `./scripts/run_backend.sh`, then `./scripts/run_frontend.sh`. `.env` needs `GOOGLE_API_KEY`.
2. Grant the permissions above, then select a model in the app.
3. Ask the agent for something that needs the screen, e.g. *"Add 'Dentist 3pm' to my open TextEdit note"*. Approve the task on its approval card.
4. Watch the overlay. Steer, point, pause, take over or undo as needed; ⌘⌥Esc stops everything.
5. Tests:
   - `poetry run pytest tests/unit/test_cu_*.py tests/integration/test_cu_live_e2e.py` is headless (a fake app and a scripted model).
   - The Swift suite is `swift test` in `ui/`. Real-AX tests are opt-in: `AIAGENT_UI_AX_TESTS=1`.
6. Before trusting it on a real machine, work through `docs/computer-use-live-checklist.md`, starting with its **LOAD-BEARING** items.
