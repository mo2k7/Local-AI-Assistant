# Live Computer Use — Owner's On-Device Checklist

These checks can only be done on a real Mac with real input, real apps and real permissions. The
headless suites (`pytest`, `swift test`) cover the logic with fakes; they cannot prove what macOS,
the WindowServer or another app actually does. This list gathers every "T14" and "on-device" item
recorded in the plan's progress log and the task reports (Tasks 2–13), grouped by area.

How to use it:

- **Before you start:** run `./scripts/start_latest_app.sh`, grant the permissions in `docs/computer-use.md`, and select a model.
- **Keep a disposable window ready.** Use a throwaway TextEdit document, a test Mail draft to yourself, and a test web page. Never use real data for the destructive checks.
- **Record each result.** Write ✅ / ❌ and a note next to each item. A ❌ on a **LOAD-BEARING** item is a ship blocker: stop and fix it before using computer use for real work.
- **The opt-in real-AX tests:** `cd ui && AIAGENT_UI_AX_TESTS=1 swift test --filter LiveActionExecutorAXTests`. Also run the other opt-in tests named below.

---

## 0. LOAD-BEARING — ship blockers

| # | Check | Expected | If it fails |
|---|---|---|---|
| L1 | Set the steer field's value through AX (e.g. with Accessibility Inspector or a script) while it is **unfocused**, then click into it and type a character, then press Return | The field is **tainted**: nothing is sent, and the field asks you to retype | The steer-provenance assumption (field editor / shadow buffer, R91/R102/R106) is wrong. Do not ship. |
| L2 | Approve a guard card with a **real trackpad click** (also: tap-to-click, force click, Magic Mouse, USB mouse) | Accepted: the event reports pid 0 and `.hidSystemState` | Every Allow is refused with "Click not accepted". It fails closed, but the feature is unusable. |
| L3 | Run an allowed `run_shell` command: `/usr/bin/swift -e 'import ApplicationServices; print(AXIsProcessTrusted())'` (or run the opt-in test `disclaimedChildIsNotAXTrusted`) | Prints `false`: the disclaimed child is **not** AX-trusted (R99) | Shell children inherit the app's grants. Do not ship. |
| L4 | Approve a high-risk card (`delete`, `shell`, `purchase`, `credential`, `permission`, `settings`) | Touch ID prompts (or the login password on a Mac without Touch ID). Cancel ⇒ nothing sent; success ⇒ allowed once (R100) | High-risk approvals are one click. Do not ship. |
| L5 | Open a Chrome page with a password field, then start a task on it | The **first** perceive has no image, and every later image has the password field blacked out (R54b/R103) | Password pixels can reach the model. Do not ship. |
| L6 | Press **⌘⌥Esc** in the middle of an action (a long `type_text`, a drag, a running shell command) | The action stops between steps, no further act runs, the overlay shows `stopped`, pending cards are denied, and the shell process group is killed | The kill switch is not reliable. Do not ship. |
| L7 | With a card visible, use another process to `AXUIElementCopyElementAtPosition` over the card and `AXPress` at the Allow position | Nothing usable is found; AXPress fails (R101) | Another process can approve cards. Do not ship. |
| L8 | Post a click tagged with the agent's synthetic tag through `HIDEventPoster` while the take-over monitor is armed | **No** take-over; the tag survives `.cghidEventTap` | The agent's own clicks pause it (unusable), or the tag is lost. |
| L9 | Real typing in the steer field: type "abc", then Return | Sent on the first try, with no taint note | Real input is mistaken for synthetic input (unusable, fails closed). |

---

## 1. Task families × controls (the acceptance matrix)

Run one representative task per family. During each task, exercise every control at least once
across the matrix.

**Task families:**

| Family | Example task |
|---|---|
| A. Browsing and forms | "Search example.com for 'dentist', open the first result, fill the contact form with my name, and submit it." Use a test form. |
| B. Precise doc/text edits | "In my open TextEdit note, change 'Buy milk' to 'Buy oat milk' and make the first line bold." |
| C. Native apps | "Create a Reminder 'Call Sam' for tomorrow 9am" (Reminders), or "Rename the file test.txt on the Desktop to test-old.txt" (Finder). |
| D. Multi-app workflow | "Copy the subject of the newest Mail message into a new Notes note." |

**Controls:**

| Control | What to do | Expected |
|---|---|---|
| Pause / resume | Click Pause mid-task, wait, then Resume | Nothing happens while paused; it continues from a fresh look |
| Combined holds | Pause, Take over, then Hand back; move off the bar and stop moving | The bar waits for the exit gesture, then continues from a fresh look without needing a second Resume |
| Approval handoff | Approve a guard with a real click, then move off the controls and stop moving | The approved action continues once; the exit gesture does not cause another takeover or approval loop |
| Undo | After a typed change, click Undo | The field's exact previous text is restored. A non-undoable step (shell, navigate, send) says "Can't undo that one" |
| Take over by moving the mouse | Move the real mouse during a step | The agent pauses (`taken_over`) at once; Hand back resumes from a fresh look |
| Step mode | Switch to step mode | Each step waits for Go / Skip; Skip skips without acting |
| Push-to-talk steer | Hold fn/Globe (or the mic), say "use the blue one instead", release | Exactly one steer; the transcript shows as heard; the next step follows it |
| Typed steer | Type a correction in the steer field and press Return | Heard, and the plan adjusts |
| Point | Use Point and click a target | The next step says what you pointed at and uses it |
| Guarded submit: denied, then allowed once | Let the agent reach Send/Submit; Deny. Restart the task; Allow once | Denied: never sent, and the re-proposal is refused without a second card. Allowed once: sent exactly once |
| ⌘⌥Esc mid-action | Press it while a step is running | See L6 |
| Ask | Give an ambiguous task ("make it the usual colour") | A question shows in the panel; your typed or spoken answer closes it |

Record the matrix as 4 rows (A–D) × 10 columns. Not every control fits every family; mark n/a where it doesn't.

---

## 2. Guard cards, approval and owner authentication

- Valid cards offer Allow once, Allow for this task where supported, and Deny immediately.
  Test a direct click without hovering, moving out and back in, waiting or scrolling first.
  Test short, long and replacement requests; no gesture should be required to unlock Allow.
- When the agent's pointer or target meets the command bar, the bar moves clear to a screen edge.
  Stop remains visible; the bar stays still while the owner uses the controls or answers a card.
- The labelled agent pointer remains visible between fast actions, with a halo and brief
  rings at recent targets/clicks. Test both AX actions and event-based clicks; neither marker
  should intercept input. Take over hides the marker, Hand back restores it, and a finished
  task clears it. Check Reduce Motion as well.
- **Only a real click approves.** Pointer movement, scrolls, AX presses, synthetic input and
  stale or unmatched mouse-ups must send nothing. A card that moves mid-click invalidates it.
- **Approval must come from the mouse-up being dispatched.** The `.plain` SwiftUI Button action runs synchronously inside the panel's mouse-up `sendEvent`. If it doesn't, every Allow says "Click not accepted" (fails closed, easy to spot).
- **Real input is stamped as hardware.** Real input reports pid 0 and `.hidSystemState` for every pointing device (L2).
  - Also check whether the WindowServer restamps a posted `eventSourceUnixProcessID = 0`. A test tool can post one and read it back in an event tap. If it is not restamped, note that the pid check adds nothing.
- **Clocks.** `systemUptime` and `NSEvent.timestamp` stay on the same clock after sleep and wake. Approve a card after a sleep and wake.
- **Incomplete cards.** A shortened payload ("Command shortened … Allow is disabled") allows
  only Deny. Scrolling cannot make missing data complete. Complete long details remain readable
  in the scroll box and do not disable Allow.
- **Card layout and focus:**
  - The panel's `locationInWindow` and the overlay coordinate space agree: the arrows and outlines land on their targets.
  - Esc reaches a card only when the panel is key; normally Deny is a click.
  - `relinquishKeyFocus()` hands key status back to the driven app.
  - The `ignoresMouseEvents` toggle is reliable when the cursor moves fast into the bar.
- **Multi-display:** a target on a non-primary display shows "Target is on another display" and keeps Allow disabled.
- **The shell latch is filled only after authentication.** On the merged branch, a SHELL approval calls `ShellApprovalLatch.approve` only from the authenticated `onGuard` path. Check that a SHELL card approved with Touch ID runs exactly that command once.
- **Card UI:** the card shows the `permissionNote` for SHELL, and warns that a disclaimed child may raise its own permission prompt.
- **Owner-away notification (A10).** On a fresh install (notification permission never
  granted), the first task approval shows macOS's notification permission prompt once; answering
  it (either way) never holds up the session, and later tasks do not prompt again. Grant it, then:
  - start a task that reaches a guard card and give no input for 30 s: a banner ("AI Agent is
    waiting for you", the card's category title, or only "Approval needed" for credential,
    shell and secure cards) appears with a sound, and carries no buttons;
  - any real input of yours within the 30 s means no banner, even though the app is not frontmost;
  - clicking the banner brings the overlay (and its card) forward without activating the app or
    answering the card; the card still needs the real click;
  - the banner is withdrawn from Notification Centre when the card resolves (allowed, denied,
    expired, replaced, take-over, stop, kill switch or session end).

## 3. Real-input provenance: steer field and push-to-talk

**Steer field (AppKit NSTextView with a shadow buffer):** each of these sends on the first try, with no taint:

- type "abc", then Return;
- two sends in a row with Return, then one with the Send button;
- option+e, e, then Return;
- a Japanese Romaji IME commit, then send;
- a real ⌘V, including after a pause;
- an autocorrect-prone word ("teh"), which is not substituted;
- Return reaches the send action in the multi-line field.

`NSApp.currentEvent` is the very keyDown / ⌘V event during the panel's dispatch.

Each of these **taints** the field (refused; accepted behaviour, fails closed):

- undo;
- context-menu paste;
- drag-and-drop;
- an AX value set (L1).

**Push-to-talk:**

- Set **System Settings → Keyboard → Press 🌐 key to: Do Nothing**.
- `CGEventSource.flagsState(.hidSystemState)` reports `.maskSecondaryFn` during a real fn hold.
- A real hold-to-talk produces exactly one steer and no stuck mic.
- The mic button's `DragGesture.onChanged` fires inside the mouse-down dispatch. If it doesn't, the mic button won't start (fails closed) while fn still works.
- The mic element exposes no `AXPress` (`AXUIElementCopyActionNames`).
- Global `flagsChanged` monitoring works with Accessibility granted. Without it, only the mic button works.
- On-device speech models are installed for your language. Otherwise the panel says "Voice unavailable — type instead".
- During a live session the old streaming voice path never runs; only push-to-talk does.

## 4. Take-over and the input monitor

- A listen-only session tap is created with the app's grants. Real HID events seen by the tap report `eventSourceStateID == 1`.
  - If they don't, your input is ignored and does **not** take over. That is the unsafe direction, so verify it.
- **Input Monitoring:** revoke it mid-session. The monitor falls back and the panel shows "degraded".
- **Password fields:** focus one. The agent pauses and shows the limitation, and the notice clears when focus leaves.
  - Resume with the password field still focused does not immediately re-pause in a loop.
- **The steer field:** keyDowns aimed at the steer field while the panel is key do not count as take-over.
- **The kill switch:** see L6. Also check that the app answers perceive/act with "halted" until you approve a new task, that a disconnect behaves like a stop, and that a pending card is dismissed and denied.

## 5. Perception and screenshots

- **Overlay never captured:** the overlay is visible on screen but absent from the image, and the image shows only the target app's windows.
- **Translucent windows:** a translucent target window with another app behind it shows no other-app pixels.
- **Image size:** on a 1440×900 Retina display the image is a 1440×900 JPEG (the 1440 px cap; `screenshot_mime` is `image/jpeg`), and the prompt says `pixels = points x 1`. Capture plus annotation stays within about 1.0 s.
- **Coordinate spaces:** `SCWindow.frame` is in the AX global top-left space. If every perceive comes back without an image, the two spaces differ.
- **Sheets:** a TextEdit Save sheet appears in the image.
- **Secure-field scan:**
  - It completes on TextEdit and Safari, including leaf `AXChildren` NSNull handling.
  - On large Chrome and Mail pages it finishes within the 0.5 s budget. If it often doesn't, those turns have no image (safe, but degraded).
- **Chromium-style apps** (Chrome, Slack, VS Code, ChatGPT/Codex):
  - they report a `launchDate`, and they get images only after the 2 s settle following AX enablement;
  - an app with no `launchDate` never gets an image (fails closed);
  - the first perceive after enabling has no image (L5);
  - Electron enablement works.
- **URL reading:**
  - `AXURL` is read in Safari and Chrome; `url` is otherwise the window's `AXDocument`, then empty.
  - The Chrome omnibox `AXValue` form, with and without a scheme, is scrubbed.
- **Badges:** the number badges are legible on large displays and don't hide targets in dense UIs.
- **Element map coverage:**
  - menus: an open menu's items and menu-bar items are listed with `selected`/`focused` for the highlighted item;
  - Finder: rows report `selected` (capture a Finder tree, a real context menu, and a Spotlight/systemuiserver tree for the guard's menu, launcher and Finder rules);
  - the button/field/label test: run the opt-in `elementMapListsButtonFieldAndLabels` with AX trust.
- **Model input:** the reasoner sends no image part when `screenshot_png_b64` is `""`, and the model then uses element ids only.

## 6. Acting

- **Real AX actions:** AXPress a button in TextEdit and Safari, using the opt-in real-AX tests `pressesButtonViaAXWithoutMovingCursor` and `replaceSelectionEditsExactRange`. The cursor is restored after the WindowServer has processed the events.
- **Non-US keyboard layouts:** printable keys map correctly via `UCKeyTranslate` on a non-US layout (e.g. French ⌘+ and shift). Unmappable characters are refused.
- **Typing stops:**
  - in a single-line field, typing stops at the first Return/Tab and reports `typed_chars`, and the agent re-plans without retyping;
  - in a text area, a Return that moves focus stops typing.
- **`open_app`:** finds apps directly inside `/Applications`, one subfolder deep (Adobe-style), and in `~/Applications`, and refuses anything else.
- **`run_shell`:**
  - it runs sandboxed (S7): writing outside the allowed folders or reaching the network fails unless the SHELL card listed that right ("Needs: network access", "Writes outside allowed folders (one path per line):" with every path on its own line) and you approved it with Touch ID after reading the details to the end; the next step's history shows the command's (redacted) output;
  - a long command is killed with its process group on Stop and on the kill switch;
  - keyboard reading (Ruling 77c, M7): click into the card's details and press Page Down / space to the end on an elevated SHELL card. Record whether Allow arms (it fails closed if the scroll view never takes focus or the animated page scroll isn't attributed); the wheel or trackpad must arm it either way;
  - a child that daemonises (`setsid`, `nohup … &`, `open -a`) is **not** killed. This is a documented limit; confirm you understand it.
- **Precise text edits:** `select_text` and `set_value` (undo) edit the exact range in TextEdit and Notes.

## 7. Backend and guard behaviour worth seeing once on device

- **Reworded re-proposals are refused:** a denied Send is refused on re-proposal without a second card, also through a wrapper group or row (R104/R105b).
- **A web-page denial blocks only nearby clicks:** after denying a click on a web page, a different link more than 8 pt away is still asked or allowed normally (R95).
- **Navigation is guarded:** navigating to another host or with a query string asks once per new site (R52).
- **Launcher Return:** in Spotlight/Alfred/Raycast, Return asks every time (shell, allow once).
- **Stale screens:** when the screen changes between the card and the act (an app redraws), the step is re-planned, not performed.
- **Expiry:** an act delayed past its expiry (e.g. while the Mac is under heavy load) is refused by the app with "expired — nothing was done" and is not retried.

## 8. Before shipping

The 2026-10-21 first-nine implementation was verified offline only; no product launch or real
input was performed for that change. Add these disposable-data checks to a later authorized run:

- Native browser tab labelled Buy/Best Buy switches without a purchase prompt; an actual Buy button still asks.
- Research scope stays on approved hosts; a document scope refuses an unapproved window.
- Read beyond the preview, replace one unique text match, then independently Save/reopen and verify formatting.
- Modify the document between read and edit: stale revision must refuse without overwriting the owner.
- Opt into progress, interrupt at a safe boundary, resume with fresh approval; no previous Allow carries over.
- Deny a canvas click, resume and propose a nearby click: it must remain denied without another card.
- Interrupt during a write: further writes/Undo/completion must report uncertainty instead of replaying.
- Pause/handback during a short routine: discard its remaining steps and replan from the current screen.

- `ComputerUseSafetyTests.swift` lines 60/75/87: audit the `#expect(req?.isX == true)` patterns (R36 risk).
- The three `StreamingRenderCoordinatorTests` failures claimed as pre-existing: confirm on `main`, or fix them.
- **Python full suite:** one unidentified failure has been seen twice under load (cu-py-t3fix and Task 14); it passed on re-runs. If it recurs, find it and widen its timing margins.
- **Dependencies:** `faster_whisper`, `mlx_audio` and `torch` are no longer used by computer use. The owner decides whether to remove them.
