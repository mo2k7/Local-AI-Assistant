# 01 Main Panel · visual diff (T13-QA)

Variant: 2a "Live log" · Task: T02 (+ F1) · Anatomy: reference/TimelinePanelv2.anatomy.md · Copy: reference/TimelinePanelv2.copy.md

## How this was compared

- **Prototype captures.** `proto-live-{start,command,approval,done,default}.png`. Headless Chrome at 1x, 1400 px window, clipped to `[id="2a"]`. The state was set with the page's JUMP TO switcher; `live-default` is the run that plays automatically after load. Each frame shows the light and dark panels plus IDEA/MOTION/SWIFTUI notes, which are scenery and were ignored.
- **App renders.** `app-*.png` from `T02SnapshotRenderTests` at scale 1 through `\.staticSnapshotRendering`. Panel is 400 × 600; fixtures come from `TimelinePreviews.swift`.
- **Compared as image pairs** (light and dark):
  - start ↔ idle
  - command ↔ running
  - approval ↔ waiting
  - done ↔ done
- **Compared only against the anatomy, logic and copy:** thinking, expanded, failed, stopped, correction, Jump to Live and popover. The JUMP TO switcher doesn't reach these states.
- **Confirmed in code** (`TimelineHeaderView.swift`, `TimelineNodeViews.swift`, `WelcomeView.swift`, `ApprovalCard.swift`):
  - **Header:** height 52, padding 0 10 0 14, gap 10, ring 28, title 600 14, status 500 11.5. Context pill 26 high with padding 0 7 0 8; More button 28 with radius 8.
  - **Thread:** gap 14, padding 16 16 20. Rail is a 22 pt column plus 8 pt gap, with the line at 10.5. Discs are 22 pt at top 4; content starts at top 5.
  - **Bubble:** 84 % max width, padding 9/12, radii 14 14 4 14, 13 % blue fill with an 18 % stroke.
  - **Tool row:** 600 13 verb, 11.5 mono target, 11 mono duration, 11.5 meta.
  - **Expanded card:** radius 10, padding 10/12, 64 pt key column; output 11.5 mono with radius 7.
  - **Error card:** radius 12, padding 11/12, buttons 28 high with radius 7.
  - **Popover:** 292 wide at top 48 / right 10, radius 12, padding 6, 76 pt key column.
  - **Jump to Live pill:** 28 high, top −42, 7 pt dot.
  - All of these match their anatomy lines.
- **Composer.** The composer inside the 2a frame (paperclip, "⌘K All Actions") is the panel prototype's own demo composer. The app uses composer 02 · 1b, which is covered in the 02 report.
- **Render limits, not reported:**
  - The expanded card's output box and the approval card's Exact action box render empty, because `ImageRenderer` can't draw scroll views or AppKit text.
  - Traffic lights aren't drawn in the app.
  - SF Symbols stand in for Lucide icons.
- **Fixture-only content, not reported:**
  - the "Plan" bubble chip next to a Direct composer;
  - "Thinking deeply" with no Deep Think chip;
  - "Starting analysis...";
  - the correction row, which is never built from live state (`TimelineModel.swift:452`, R7).

## State pairs

| Prototype | App render | Notes |
|---|---|---|
| proto-live-start.png | app-idle.png, app-idle-dark.png | Welcome |
| proto-live-command.png | app-running.png, app-running-dark.png | proto c=6.75 (du streaming); app one step later (lsof) |
| proto-live-approval.png | app-waiting.png, app-waiting-dark.png | see #13 |
| proto-live-done.png | app-done.png, app-done-dark.png | no approval-done node, no receipt (explained) |
| proto-live-default.png | app-running.png | earlier tick of the same layout |
| — | app-thinking.png | anatomy :253-267 |
| — | app-expanded.png | anatomy :230-252 |
| — | app-failed.png | anatomy :414-430 |
| — | app-stopped.png | anatomy :407-413 |
| — | app-correction.png | fixture-only (R7) |
| — | app-jumpToLive.png | anatomy :433-443 |
| — | app-popover.png | anatomy :52-122 |

## Differences

| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | all | Traffic lights | three 12 pt dots (`anatomy.md:14-21`) | not drawn; 56 pt spacer (`TimelineHeaderView.swift:118`) | explained | T02 Deviations "Traffic lights"; requests/T02.md Q2 |
| 2 | all | Panel size | 420 × 680 (`anatomy.md:11`) | 400 × 600, so the title and status label truncate earlier and the welcome subtitle wraps | explained | T02 Deviations "Panel 400 × 600" |
| 3 | idle | Welcome suggestions | 4 demo rows (`copy.md:73-76`) | mode suggestions ("Search my documents"…) | explained | T02 Deviations "Welcome" |
| 4 | idle | ⌘K keycap text colour | inherits `--fg-2` (`anatomy.md:154-157`) | `Theme.fg1` (`WelcomeView.swift:65`) | **Fixed in ca2216f** | Q-01-2: keycap text is `Theme.fg2` |
| 5 | running, done | Thinking row | chevron that expands to a "Plan" list (`anatomy.md:261-281`); live text "Reading your request" (`copy.md:45-46`) | no chevron; host status detail | explained | T02 Deviations "Thinking" |
| 6 | running, done | Tool verb / target | "Searched files ~/Downloads", "Moved 38 files → Archive/2026-10" | from the real tool and its arguments ("Applied changes ~/Documents/Archive/2026-10") | explained | T02 Shipped `ToolStepPresentation` |
| 7 | running, done | Tool meta | "exit 0 · 5 lines · read-only" (`anatomy.md:212-214`) | first line of the real result | explained | T02 Deviations "Tool rows" |
| 8 | running | Live view | "Streaming output" + terminal box / progress bar (`anatomy.md:215-229`) | one meta line only | explained | T02 Deviations "Tool rows" |
| 9 | running | Reply placement / dot | text interleaved between steps; dot turns `--fg-3` once that text stops streaming | one reply row per run after the steps; dot stays green while the run's row streams | explained | T02 Deviations "Reply placement" |
| 10 | running | Reply caret | 2 pt blinking caret (`anatomy.md:285`) | not drawn | explained | F1 Deviations "Timeline reply caret" |
| 11 | expanded | Card footer | footer line + action (`anatomy.md:246-252`) | none | explained | T02 Deviations "Tool rows" |
| 12 | waiting | Approval node icon | `move` | `hand.raised` | explained | T02 Deviations "Approval node" |
| 13 | waiting | Approval node drawn twice | one headline row, card directly under it (`anatomy.md:300-310`) | timeline row and node, then T05's `.inline` card adds a second node, a 3-line headline, "Denies itself…", a second rail and a further indent (`TimelineNodeViews.swift:737`; `ApprovalCard.swift:438-470`) | **Fixed in ca2216f** | Q-01-1: the row hosts the card `.bare`; see Fix B below |
| 14 | waiting | Card body | demo card, 3 buttons (`anatomy.md:310-357`) | T05 card; Deny · Allow Once only | explained | T05 owns the card; C17 |
| 15 | done | Approval-done node | "Approved once … after 0:06" (`anatomy.md:358-369`) | built while the answered card is still the live step (Fix B); gone once the step ends, as before | explained | T02 Deviations "Approval node" |
| 16 | done | End card | Done/Evidence/Not verified/Your time, Open Receipt, Undo Move (`anatomy.md:374-406`) | "Finished in 13.8s" only | explained | T02 "End, done"; STUB(T10) `TimelineNodeViews.swift:762-769`; Q5; BACKEND R5 |
| 17 | failed | Error copy / Show Log | deck sentence (`copy.md:63`); Show Log enabled | real error; Show Log disabled | explained | T02 "End, failed"; STUB(T02) :834 |
| 18 | popover | Mode / Context / Model rows | hard-coded "Direct", "~/Downloads · 214 items…", "Gemini 2.5 Pro" (`anatomy.md:63,84-87,117`) | live values | explained | T02 Deviations "Context popover" |
| 19 | all | Composer in the frame | demo composer (`copy.md:94-98`) | composer 02 · 1b | explained | T02 Shipped (Composer); 02 report |

## Summary

Explained: 17 · Fixed: 2 (#4, #13) · Unexplained: 0

## Fix B (after T13-QA)

Renders regenerated with `T02_WRITE_SNAPSHOTS=1 swift test --package-path ui --filter T02SnapshotRenderTests`
(400 × 600 as before, plus the 300 × 400 minimum panel as `app-min-<state>[-dark].png`).

- **#13 / Q-01-1** (Fixed in ca2216f). `TimelineApprovalContent` now draws one row over the shared
  `ApprovalCardModel`: the timeline's own node and "Waiting for your approval" headline (with the
  count-up wait, `anatomy.md:300-307`), then T05's card in its `.bare` style (card only, no second node,
  headline or rail). The card itself is unchanged. `.bare` shows no countdown or stand-in, so the row
  carries C16's "Denies itself if you don’t answer" under the headline while the host sends no deadline
  (`STUB(T02)`, BACKEND R1); with a deadline the card's band shows the countdown. Once the owner answers,
  the row turns into the approval-done row (`anatomy.md:358-369`: ✓ / ✕ node, "Approved once · <action> ·
  after 0:06", the card's result note and, after Always Allow on a shell command, "Edit in Settings ›
  Without Asking"). See `app-waiting.png`, `app-min-waiting.png`.
  Note for the merge with fix lane A: if Q-05-3 makes `.bare` cards print `timer.text` in the band when
  there is no deadline, drop the row's stand-in line (`TimelineApprovalWaitingHeadline`, `hasDeadline`)
  so the copy isn't shown twice.
- **#4 / Q-01-2** (Fixed in ca2216f). ⌘K keycap text is `Theme.fg2`.
- **Q-QA-3** (Fixed in ca2216f). The welcome block no longer pushes the composer out at 300 × 400:
  - live (`MainPanelView` → `MainContentAreaView` → `WelcomeView`): the block is centred with
    `frame(minHeight:)` inside its `ScrollView`, so a block taller than the space scrolls. The old
    `containerRelativeFrame` gave it exactly the container's height, so a taller block was clipped with
    nothing to scroll. The composer sits outside the content area and keeps its full height;
  - static render path: the block is clipped to its space (top-aligned), `app-min-idle*.png`.
  - Test: `T02QAFixTests.welcomeNeverOutgrowsItsSpaceAtTheMinimumPanel` (pixel check that a 100 pt block
    under the welcome stays whole in 300 × 348).
- **Q-QA-colour** (Fixed in ca2216f): Run Again's text is `Theme.onFill`; the document viewer overlay in
  `MainContentAreaView` uses `Theme.scrim` and `themeShadow(.base)` instead of literal black.
- Not routed, seen at 300 pt: the header title truncates to its first letters ("N…", "Clea…") beside the
  context pill (`app-min-*.png`). Same cause as #2 (explained, panel width); left as is.
