# T13-QA · Integration QA — status

Branch `redesign/13-qa` (from `redesign/main` at cf8b15c). Runs alongside T13-wire; edits no app code.
Bugs are routed in `handoff/requests/T13-QA.md`.

## Shipped

| Area | Where |
|---|---|
| Visual diff reports 01–12 | `handoff/diff/<NN>/report.md` |
| Prototype captures (new) | `handoff/diff/<NN>/proto-<state>.png` (108 + 8 recaptures) |
| App renders (regenerated) | `handoff/diff/<NN>/app-*.png` from each task's render test |
| QA matrix renders | `handoff/diff/QA/app-*.png` (300 × 400 panel, light/dark/Reduce Motion, 200+ lists) |
| Shared-rule tests | `ui/Tests/AIAgentUITests/Redesign/QA/` (49 tests in 3 files) |
| Routed bugs | `handoff/requests/T13-QA.md` |

## 1. Visual diff

### How it was done
- **App side.** Every render regenerated today with the documented switches, F1-affected 01/02/10 included:
  ```
  D="$PWD/handoff/diff"; T02_WRITE_SNAPSHOTS=1 T03_WRITE_SNAPSHOTS=1 T08_WRITE_SNAPSHOTS=1 AIAGENT_UI_RENDER_DIFF=1 \
  T04_RENDER_DIR="$D/04" T05_RENDER_DIR="$D/05" T06_RENDER_DIR="$D/06" T07_RENDER_DIR="$D/07" \
  T09_RENDER_DIR="$D/09" T10_RENDER_DIR="$D/10" swift test --package-path ui --filter \
  "T02SnapshotRender|T03SnapshotRender|PlanReviewRender|ApprovalCardRender|TerminalPanelRender|ComputerUseRender|T08SnapshotRender|DocViewerRender|ReceiptRender|renderSettingsForReview|OnboardingRender"
  ```
  (13 render tests, all pass.) Scales differ by task: 1× (T02, T03, T06, T08), 1.5× (T04), 2× (T05, T07,
  T09, T10, T11, T12). The reports convert to pt.
- **Prototype side.** Headless Chrome worked in this sandbox. `python3 -m http.server 8791 --directory
  design/components` plus a small CDP driver (Node 22's built-in WebSocket; scripts kept in the session
  scratchpad, not the repo): 1400 px window, device scale 1, clip to the chosen variant's `[id="<variant>"]`,
  each state set by clicking the page's own demo switcher in a fresh browser.
  - 01 JUMP TO (start/command/approval/done + autoplay), 03/04/06/07/08/09 SHOW, 05 STATE + risk scenarios,
    10 OUTCOME × PLACE (15), 11 panes + "From an Approval Card" + dark, 12 all 7 steps (driven through the
    key gate: Get Started → Paste → Check Key → Continue / Skip for Now) + dark.
  - **02:** the page's frames are empty in any browser: `02 Input Area.dc.html` imports `InputArea`, which
    isn't in the package. Captured the standalone `Composer.dc.html` instead (typed, long text, `/`, `@`, `+`,
    mode menu, Plan + Deep Think). No dark or "working" capture is possible there.
  - Not reachable: 05's medium/low scenario switches don't change the 1b frame (it already shows all
    three risks); 08 "List" equals "Study Guide"; 02 dark.
- **Comparison.** Six helper agents compared each pair with the anatomy/copy/status files and confirmed every
  suspect size in code (a 1× image can't resolve 0.5 pt on its own). 12's steps 3–7 and the new 02 captures
  arrived after those comparisons, so those states were compared against the anatomy/copy/code, and an image
  pass on them is a follow-up (noted in both reports).

### Result per surface
| Surface | Explained | Unexplained | Notes |
|---|---|---|---|
| 01 Main Panel | 17 | 2 | approval node drawn twice (Q-01-1) |
| 02 Input Area | 14 | 5 | text-only comparison (see above) |
| 03 Command Palette | 14 | 3 | line-height and spacer |
| 04 Plan Review | 18 | 7 | inspector column width is live too |
| 05 Approval Cards | 13 | 4 | headline truncation on every live card |
| 06 Terminal Panel | 15 | 3 | bare card lacks C16 copy (routed as Q-05-3) |
| 07 Computer Use | 22 | 8 | no denied state (C7, Q-07-7) |
| 08 Notes Panel | 11 | 2 | |
| 09 Document Viewer | 14 | 5 | |
| 10 Task Receipt | 9 | 3 | |
| 11 Settings | 24 | 5 | |
| 12 First Run | 14 | 4 | |
| **Total** | **185** | **51** | |

Plus cross-surface findings from the QA matrix and the rule tests: Q-QA-1 (approval card at the 300 pt
minimum), Q-QA-2 (composer pills truncate at 300 pt), Q-QA-3 (idle composer clipped at 300 × 400),
Q-QA-colour (38 literal colours in 15 redesign files), Q-QA-stub (stubs without an R-item).

## 2. Shared-rule tests (`ui/Tests/AIAgentUITests/Redesign/QA/`)

All pass on `redesign/main`'s code. Behaviour tests unless marked *source*.

| Rule (foundations/shared-rules.md, adapted per CONFLICTS) | Test |
|---|---|
| Allow/Deny equal width and style | `QAEqualWeightTests`: renders the approval, plan and setup rows (light/dark, 396 and 268 pt) and measures each button's pixel width (±0.5 pt) and fill colour |
| No default button | `QAKeyRuleTests.onlyDenyIsBoundAndOnlyToEsc` (every risk × style × offersAlways) + *source* `noDefaultButtonOrReturnShortcut`, `onlyNonDecisionRowsOptIntoKeyboardActivation`, `computerUseGuardButtonsAreNotFocusable`, `approvalCardModelKeepsButtonsUnfocusableAtEveryRisk` |
| Return does nothing | same: the only binding any row has is `.cancelAction` on Deny |
| Esc = Deny | `onlyDenyIsBoundAndOnlyToEsc`, `escSendsDenyWithoutOwnerAuthEvenAtHighRisk` |
| Risk = colour + CAPS label + icon | `QARiskTests` (three distinct colours/labels/icons; unknown → high; settings badges) |
| Countdown in risk colour for the last 20 s | `countdownTakesTheRiskColourForTheLast20Seconds` (20 urgent, 20.5 not) + *source* `urgentTimerUsesTheRiskInk` |
| Auto-deny is host-owned (C3/C16) | `noUITimerDecidesEvenPastTheHostDeadline` (past deadline → nothing sent, still pending), `timedOutComesOnlyFromTheHostAndNeverAnswers`, `noHostDeadlineMeansNoCountdownNumbers` |
| High-risk Allow → owner auth (union with host, C1/C28) | `ownerAuthIsHighRiskOrHostRequired` (risk × host flag × once/always), `failedOwnerAuthDeniesAndNeverAllows`, `allowButtonAdvertisesTouchIDWheneverAuthIsNeeded` |
| High-risk setting never Allow | `highRiskIsNeverAllowEvenWithOwnerAuth` (model, store and backend calls) |
| Loosening needs Touch ID; tightening instant | `tighteningIsInstantAndLooseningNeedsTouchID`, `failedTouchIDLeavesTheLevelAlone`, `foldersLoosenWithAuthAndTightenWithout` |
| Receipt notification 8 s / hover / problems | `hidesAfter8SecondsOnlyWhenAllOK` + *source* `hideTimerPausesOnHover` (hover can't be driven in a unit test) |
| Computer-use takeover on any owner input (C5) | `QATakeoverTests` (key/click/scroll fire at once; a 6 pt move fires, far below 24; agent input never counts) |
| Always Allow exact, only when offered (C17) | `alwaysAllowAppearsOnlyWhenTheHostOffersIt` (incl. floating = Deny only), `notOfferedAlwaysCanNotBeSentByTheModel`, `everyRuleNamesAnExactActionAndAnExactPlace` |
| Blocked paths shown | `settingsListsTheThreeBlockedPlaces`, `blockedPathsAreRecognisedAsEarlyFeedback` |
| Panel min 300 × 400 | `panelIsIdeal400x600AndMin300x400` + *source* `floatingPanelAppliesTheMinimum…` + render `panelRendersAtTheMinimumSize` |
| No emoji in UI strings | *source* `noEmojiInUIStrings` |
| SF Symbols only | `everyIconKeyIsARealSFSymbol`, *source* `literalSymbolNamesAreRealSFSymbols`, `noAssetOrBitmapIcons` |
| No literal colours outside Theme | *source* `noNewLiteralColoursOutsideTheme`: a ratchet over today's 38 occurrences (routed as Q-QA-colour); fails on any new one |
| Reduce Motion | `loopsStopAndTransitionsBecomeFades` + renders in Reduce Motion |

Not covered by a test (and why): "Pending cards can't be collapsed" is T05's existing test; the 2:00 limit and
24 px threshold are superseded by C16/C5; Undo per file/folder/all is backend IPC (C9) and T10's tests;
"Corrections are first-class" needs R7.

### QA matrix (offline)
`QAMatrixRenderTests` (writes PNGs with `T13QA_RENDER_DIR="$PWD/handoff/diff/QA"`):
- **Light / Dark / Reduce Motion:** timeline, composer, receipt, notes, terminal render in all three; dark is
  measurably darker (mean luminance −0.15 or more), Reduce Motion keeps the colours.
- **300 × 400:** timeline states, composer and the approval card render at the minimum; findings Q-QA-1..3.
- **200+ lists:** Terminal with 250 commands (snapshot < 1 s, counts 250/200/50, Earlier open lists all 249),
  Notes with 220 notes, Plan with 220 changes (window at full width). All render.
- Not covered offline: VoiceOver labels and keyboard-only (Tab, ⌘., ⌘K, ⌥ Space) need the running app.

## 3. Definition of done (ORCHESTRATION §6)

- **Status files:** T00–T12, F1 and CONFLICTS present. `T13.md` is T13-wire's (not present at cf8b15c);
  this file is T13-QA's.
- **`STUB(` inventory:** 72 lines in `ui/AIAgentUI` (T01 10, T02 12, T03 6, T04 15, T05 2, T06 8, T07 1,
  T08 8, T09 4, T10 9, T11 9, T12 9 across `ui/`; 5 more are test assertions). `grep -r "STUB(" ui/` is not
  empty, so §6 is **not met** yet; most are honest "unavailable" states waiting on BACKEND R1–R12.
  Stubs that name **no** BACKEND R-item:
  - `Views/Notes/NotesDrawerStyle.swift:49` (stale, Theme.info exists)
  - `Views/Components/WelcomeView.swift:62` (stale, T03 landed; T13-wire)
  - `Views/Timeline/TimelineHeaderView.swift:118` (T13-wire)
  - `Views/Onboarding/OnboardingServices.swift:122` (T13-wire, requests/T12.md Q2)
  - `Views/Notes/NotesComposerFocus.swift:10` (app-side, requests/T08.md Q5)
  - `Views/ComputerUse/Live/GuardCardView.swift:25` (app-side, requests/T07.md Q1)
  - `Views/Composer/ComposerModel.swift:266` and `:269` (Finder selection, Read My Screen: no R-item)
  - `Views/Timeline/TimelineNodeViews.swift:834` (Show Log: no R-item)
  (`TimelineNodeViews.swift:769` continues the R5 stub at :762.)
- **Visual diff:** 51 unexplained deviations across 01–12, so §6 is **not met**; all are routed.
- **Shared rules covered by tests:** every interaction constant, as in the table above.

## Deviations
- Prototype 02 was captured from `Composer.dc.html` (package bug above).
- The six comparison agents couldn't write files (harness rule), so T13-QA saved their reports verbatim and
  added the recapture notes in 02 and 12.

## Build / test
- `swift build --package-path ui`: clean, no warnings in `Redesign/QA`.
- `swift test --package-path ui`: 1503 tests, 9 issues, none in QA (all 49 QA tests pass):
  - the 8 known `AXElementMapTests` (`axWindow() → nil`);
  - `TerminalOpenInTerminalTests.aSlowProbeTimesOutToTheGenericWarning` (2.1 s vs a 0.35 s bound under full-suite
    load); it passes when re-run alone (`--filter TerminalOpenInTerminal`: 9/9). A timing flake to note for T06.
- Never launched the app.
