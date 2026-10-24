# 07 Computer Use · visual diff (T13-QA)

Variant: 1b "Bar with correction field" · Task: T07 · Anatomy: reference/ComputerUse.anatomy.md · Copy: reference/ComputerUse.copy.md

## How this was compared

- **Prototype**: `proto-<state>.png`, headless Chrome at 1x, a 1280 px clip of `[id="1b"]`, with the demo state set from the page's own switcher. The mock Numbers / Mail / Receipts windows, menu bar, desk and the IDEA / MOTION / SWIFTUI notes are scenery and were ignored. Only the bar, the checklist card, the agent cursor and its label, the "You’re in control" banner, the toast and the guard card were compared.
- **App**: `app-<state>.png` from `ComputerUseRenderTests` (fixtures in `LiveOverlayPreviews.swift`), drawn off-screen with `cacheDisplay`, so the AppKit field and scroll views draw too.
  - These files are **2560×1600, which is 2x** of the 1280×800 overlay (not 1x as the brief expected). All app measurements below are divided by 2.
- **Size checks**: sizes were measured on the images. Anything that looked off was confirmed in code: `ControlBarView.swift`, `SteerInputView.swift`, `AgentCursorView.swift`, `GuardCardView.swift`, `LiveOverlayModel.swift` and `LiveOverlayController.swift`.
  - Bar: 640 wide, radius 16, row 52, 30 pt ring, 3 pt segments with gap 3.
  - Field: 32 pt, radius 8, `fg-1` 5%.
  - Cursor: 34 pt ring, label at +30/+30, 20 high, 600 11.
  - Checklist: 200 wide.
  - Banner: top 40, padding 10/10/10/14.
  - Toast: 30 high, 14 above the bar.
  - All of these match the anatomy.
- **Copy**: every visible string was checked against `ComputerUse.copy.md` and `ComputerUse.logic.md:207-238`.
- **Compared only against the anatomy, copy and logic**:
  - the "correcting" moment with typed text in the field (the app fixture has none);
  - the denied state (the app has no render or state for it, see #29).
- **App-only renders with no prototype partner**:
  - `app-shellApproval`: the prototype has no shell card. It was checked against C1 and C26 only.
  - `app-paused`: the prototype's Pause and Take Over lead to the same state. It is paired with `proto-you-took-over`.
  - `app-approval-dark`, `app-takeover-dark`: no dark prototype for those states. Checked for token use only.

## State pairs
| Prototype | App render | Notes |
|---|---|---|
| proto-start | app-running | Prototype step 1 ("Reading receipt 6 of 6"). The app fixture is at step 3; only the chrome is compared. |
| proto-typing | app-running | Main pair. |
| proto-typing-dark | app-running-dark | Dark tokens match. Nothing beyond the light-mode items. |
| proto-correcting | app-correction | The prototype shows typed text in the field. The app shows the moment after Send (toast plus a "You:" line). Field metrics are checked from code. |
| proto-you-took-over | app-takeover, app-paused | The banner and bar match `app-takeover`. `app-paused` is the app's separate "paused" state (#24). |
| proto-approval | app-approval (+ app-approval-dark) | The guard card is the T05 chrome rebuilt (C26). |
| proto-done | app-done | |
| proto-stopped | app-stopped | |
| proto-denied | app-denied (+ app-denied-dark, app-deniedContinuing) | Since fix lane A (f71d386): the denied state (#29). `app-deniedContinuing` is the live case where the agent carries on another way. |
| — | app-shellApproval | App only: the HIGH-risk shell card, with the fingerprint on Allow once (C1) and the rights inside the measured box. |

## Differences
| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | running, approval, stopped, paused | Step totals | "Step 3 of 6 · 8.8s", "Waiting for you · step 5 of 6", "Paused · step 3 of 6", "Stopped at step 3 of 6" (logic:210-212, 252) | "Step 3", "Waiting for you · step 5", "Paused · step 3", "Stopped at step 4" (`LiveOverlayModel.swift:800-872`) | explained | T07 Deviation 4 |
| 2 | running | Checklist current step | "Enter the 6 receipts · 3 of 6 done" (copy:57, logic:236) | "Enter the 6 receipts" | explained | T07 Deviation 4 |
| 3 | running, approval | Bar subtitle | "Step 3 of 6 · Enter the 6 receipts" (copy:38) | "Step 3 · Enter the 6 receipts" | explained | T07 Deviation 4 |
| 4 | all running states | Bar buttons | Intrinsic widths, padding 0 11 (anatomy:284) | Equal 96 pt each (`ControlBarView.swift:23`) | explained | T07 Deviation 6 |
| 5 | running, approval, paused | Checklist footer | Only the "Move your mouse…" line (anatomy:237-239) | Adds an Auto / Step-by-step chip row, Undo and "Guard: strict" | explained | T07 Deviation 6 |
| 6 | all with the field | Correction field | pencil · input · "hold fn to talk" · send (anatomy:288-299) | Adds the hold-to-talk mic and point-to-steer buttons (24 pt circles) | explained | T07 Deviation 7 |
| 7 | you-took-over | Agent cursor | Grey ring with the label "AI Agent · Paused · you’re in control" (logic:196-203) | No cursor while taken over or paused | explained | T07 Deviation 8 |
| 8 | stopped | Agent cursor | Faded to 45% opacity (logic:199) | Hidden (`showsAgentCursor`, `LiveOverlayModel.swift:758`) | explained | T07 Deviations 5 and 8 (the marker yields when the agent isn't acting; the overlay hides 2.5 s after the end) |
| 9 | approval | Guard title | "Send “October budget” to Sam" (copy:61) | "Send or submit?" (category title) | explained | T07 Deviation 2 |
| 10 | approval | Guard table | Target / What happens / Can’t undo / Permission / Why / step rows (copy:63-72) | Why only (Permission is added for shell) | explained | T07 Deviation 2 |
| 11 | approval | Guard band tool | "· Computer Use · Mail" (copy:60) | "· Computer Use" | explained | T07 Deviation 2 (the host sends no target) |
| 12 | approval | Guard buttons | "Allow Once" / "Always Allow" (ApprovalCard 1b) | "Allow once" / "Allow for this task", with no Always Allow | explained | T07 Deviation 2, C17 |
| 13 | approval | Guard countdown | 1:58 (prototype 2:00 timer) | 1:00 (host `timeout_s`) | explained | C3, C16 |
| 14 | approval | Guard placement | Fixed at left 852 with a 16 × 1.5 connector line (anatomy:242-245) | Beside, below or above the target, frozen per card, with no connector | explained | T07 Deviation 3, C2 |
| 15 | approval, shellApproval | Guard chrome | `dc-import ApprovalCard variant=b` (anatomy:243) | Rebuilt from T05 parts (the inner card's edge stroke and risk wash come from `ApprovalRiskColors`) | explained | T07 Deviation 1, C26, requests/T07.md Q1 |
| 16 | approval | Exact-action box | Max height 180 in the old card | Capped at 132 pt | explained | T07 Deviation 2 |
| 17 | done | Bar headline | "Done · 6 steps · 18.2s" (copy:29) | "Done · 6 steps" | explained | T07 Deviation 4 |
| 18 | done, stopped | Bar buttons | Open Receipt · Dismiss (logic:225-226) | None | explained | T07 Deviation 5 |
| 19 | done | Checklist | Six checked steps only | Adds a green "Done" note with the summary | explained | T07 Deviation 9 |
| 20 | stopped | Bar subtitle | "Nothing after this point ran. Rows already typed stay in the sheet." (copy:34) | "Nothing after this point ran." | explained | T07 Deviation 5 |
| 21 | all | Screen frame and pill | Variant c only (anatomy:172-177) | None | explained | T07 Deviation 10 (variant b has none) |
| 22 | all | VoiceOver labels on the overlay | Design asks for them | AX-hidden | explained | C25 |
| 23 | running, correction, approval | **Bar headline** | The current action: "Typing Apple Store · $129.00 in row 5", "Reading receipt 6 of 6" (anatomy:268 `now.title`, logic:215) | A generic phase line: "Agent working" here; live also "Planning next step", "Checking the next step", "Performing the next step", "Waiting for the model · Ns" (`LiveOverlayModel.swift:677-707`). None of these strings is in the copy deck, and several use em dashes ("Next step ready — Go or Skip", "Editing correction — agent is paused") | **Explained** (dashes fixed in f71d386) | C33, from the security review: agent or host text never takes the title slot, so a model can't narrate "Paused" or "You’re in control" while it acts. The title is overlay status only ("Working", the phase lines, "Waiting for your approval", …). The step's text sits in the subtitle as marked agent text: brain glyph, quoted, italic, `fg-2`, cleaned and capped at 120. Status look-alikes read "Agent says “…”" (`app-running.png`). Em dashes are now " · " everywhere. T07 Deviation 12 also proposes a BACKEND narration event, which would show as marked agent text too |
| 24 | paused (app-paused vs proto-you-took-over) | **Paused state** | Pause leads to the single paused state: "Paused · you’re in control", the subtitle "The agent stopped at step N and won’t touch anything until you hand back.", Hand Back · Stop, and the banner (logic:211, 227, 250) | "Paused" / "Step 3 · Enter the 6 receipts", **"Resume"** · Take Over · Stop, and no banner (`LiveOverlayModel.swift:679, 722, 782`). "Resume" is not in the copy deck | **Fixed in f71d386** | "Paused · you’re in control" + the in-control subtitle, the banner with Hand Back, and the bar's Hand Back (`app-paused.png`). The backend action stays `resume` and still needs a real click. Take Over stays in the row (T07 Deviation 13) |
| 25 | approval | **Bar buttons while waiting** | Pause · Take Over · Stop (logic:228; `ctrls` changes only for done, ended and paused) | Take Over · Stop. Pause is dropped whenever a guard card is up (`LiveOverlayModel.swift:716, 726`) | **Explained** | T07 Deviation 14: the agent is already waiting; protocol C9 makes a pause abandon the card (`cancelled`), and Deny / Take Over / Stop cover it |
| 26 | approval | **Cursor label hidden by the card** | "AI Agent · Waiting for you" stays readable beside the target (logic:203) | The label (at +13/+13 from the target, 20 high) sits under the placed card. The card is placed clear of `card.frame` only, not the cursor label (`LiveOverlayController.swift:772-774`) | **Fixed in f71d386** | The cursor label's rect (`LiveOverlayGeometry.agentCursorLabelRect`) is added to the placement's avoid list; the card is still placed once and frozen (C2) (`app-approval.png`) |
| 27 | approval, shellApproval | **Guard footer copy** | "Nothing runs until you choose" · "Esc = Deny · ⏎ does nothing" (reference/ApprovalCard.copy.md:146-147) | "Esc = Deny · ⌘⌥Esc stops everything". The other footers use em dashes: "Sent — waiting for the agent…", "Time ran out — the agent will not do this." (`GuardCardView.swift:341-351`) | **Fixed in f71d386** | "Nothing runs until you choose" · "Esc = Deny · ⏎ does nothing", the hint only while Esc really denies (not while the steer field takes Esc) and not beside a refusal note; "Sent · waiting for the agent…", "Time ran out · the agent will not do this.". ⌘⌥Esc stays in Stop's tooltip |
| 28 | stopped | **Step marks on stop** | The step that was running stays an open circle in `fg-3`, and only the steps **after** it are struck with "–"; its segment is the empty track (logic:218, 233-235) | The running step is struck with a minus-circle, its segment turns `fg-3`, and the later steps stay plain circles (`LiveOverlayModel.swift:839`; the later ones are fixture `pending`, Deviation 11) | **Fixed in f71d386** | On Stop the step that was running stays an open circle (empty segment); only later steps are struck. After a denial the denied step is struck too, as the prototype's denied state (`app-stopped.png`, `app-denied.png`) |
| 29 | denied | **No denied state** | "Stopped · you didn’t allow sending" / "The email is still a draft in Mail. Nothing was sent." (copy:31-32). C7: "UI shows a denied state" | After Deny the card just disappears. `applyGuardResolved` ignores `decision` and nothing tells the owner that the action was refused and won't be retried (`LiveOverlayModel.swift:1184-1188`) | **Fixed in f71d386** | `guard_resolved` `deny` / `timeout` records a display-only `LiveDenial`: bar notice "You didn’t allow sending · Nothing ran. The agent won’t ask for this again.", a checklist line under its step, and "Stopped · you didn’t allow sending" when the task stops. No button anywhere; nothing re-asks (sticky denials stay in the backend); `cancelled` and approvals show nothing (`app-denied.png`, `app-denied-dark.png`, `app-deniedContinuing.png`) |
| 30 | running, approval | **Extra target rings** | Only the 34 pt cursor and its 1.6 s pulse (logic:199-203) | A 48 pt white-and-tone ring (`AgentPointerHighlightView`, `AgentCursorView.swift:147-158`) is drawn on every `arrow_to` for 1.4 s. In `app-approval` a leftover orange ring with no dot sits at the old point (540, 330) next to the live cursor | **Fixed in f71d386** (rest explained) | No ring on the point the cursor is on. A target the cursor has left keeps its 1.4 s ring, and clicks keep theirs: the existing short-lived history marker ("stays behind when the next action moves immediately"), T07 Deviation 15. A frozen render still shows a left-behind ring because time doesn't pass (`app-deniedContinuing.png`) |

## Summary
Explained: 24 · Fixed: 6 · Unexplained: 0 (after fix lane A and C33)
