# T13-QA · requests (routed bugs)

From the visual diff (`handoff/diff/<NN>/report.md`, item ids are `<NN>-#<row>`), the QA matrix
renders (`handoff/diff/QA/`) and the shared-rule tests (`ui/Tests/AIAgentUITests/Redesign/QA/`).
Line numbers are against `redesign/main` at cf8b15c. T13-QA edited no app code; the orchestrator
routes each item to the owning lane. Every item below is **unexplained**: no status-file deviation,
CONFLICTS ruling or open request covers it. Severity: security · behaviour · visual · copy.

Nothing here weakens a security rule. The two closest to one are Q-05-3 (C16 copy missing from bare
cards) and Q-07-7 (C7 denied state missing in computer use).

## Shared / cross-surface (QA matrix and rule tests)

### Q-QA-1 · Approval card breaks at the 300 × 400 minimum panel · visual (owner T05)
Render: `handoff/diff/QA/app-min-approval-rm.png` (inline card at 268 pt, the 300 pt panel less margins)
and `app-min-panel-waiting-light.png`.
- The headline "Waiting for your approval" collapses to "V": the timer text (or the no-deadline stand-in
  "Denies itself if you don’t answer") is `.fixedSize()` and takes the whole row
  (`ui/AIAgentUI/Views/Approval/ApprovalCard.swift:444-452`). Same root cause as 05-#5 at 396 pt.
- The footer's left text wraps one or two characters per line ("Allow / need / s / Touc / h ID…")
  because the key hint "Esc = Deny · ⏎ does nothing" is `.fixedSize()` beside it
  (`ApprovalCard.swift:634-650`).
- Allow Once / Always Allow truncate to "Allow…" / "Always A…" (equal widths hold; labels lose copy).
- Breaks `foundations/shared-rules.md` (panel 300 × 400 min), `reference/ApprovalCard.anatomy.md:27-33`.
```diff
 // ApprovalCard.swift:634 footer
-        return HStack(alignment: .firstTextBaseline, spacing: 8) {
-            Text(foot.text) …
-            if !foot.keys.isEmpty { Text(foot.keys) … .fixedSize() }
-        }
+        return ViewThatFits(in: .horizontal) {
+            HStack(alignment: .firstTextBaseline, spacing: 8) { footText(foot); footKeys(foot) }
+            VStack(alignment: .leading, spacing: 2) { footText(foot); footKeys(foot) }   // narrow: keys below
+        }
 // ApprovalCard.swift:444 headline: give the title priority, let the timer shrink to its short form
                 Text(presentation.headline)
+                    .lineLimit(1)
+                    .layoutPriority(1)
```
For the buttons, `EqualButtonRow` could take `.minimumScaleFactor(0.85)` on titles (T00), or the card
can drop the Allow Once icon below ~280 pt. Both keep equal width and style.

### Q-QA-2 · Composer pills truncate at the minimum panel · visual/copy (owner T02)
`handoff/diff/QA/app-min-composer-*-light.png`: at 300 pt the mode pill reads "Dir…" and Deep Think
"Deep…". The mode name is the only on-screen statement of the mode (Composer 1b IDEA: "the mode is still
always visible"). Proposal (`ui/AIAgentUI/Views/Composer/ComposerView.swift:242`, `ComposerDeepThinkPill`
at :780): below ~340 pt show the Deep Think pill icon-only (with its accessibility label and help), so the
mode pill keeps its full name.

### Q-QA-3 · Idle panel at 300 × 400 clips the composer controls · visual (owner T13-wire / T02)
`handoff/diff/QA/app-min-panel-idle-{light,dark}.png`: the welcome content pushes the composer's control
row below the panel edge (only the field shows). Seen in `TimelinePreviewPanel`; the wired `MainPanelView`
should be checked at 300 × 400: the welcome block must scroll or compress so the composer stays whole
(shared rule 5, Stop must stay visible; composer controls must stay reachable).

### Q-QA-colour · literal colours in redesign views · visual (owners T00 + each surface)
`QASourceRulesTests.noNewLiteralColoursOutsideTheme` ratchets these (38 occurrences in 15 files). Fix
once and lower the baseline in the test:
1. **T00:** add `Theme.onFill` (white glyph/text on a filled accent or state colour) and route
   `Color.white` / `.white` through it in `ComposerView.swift:825,907`, `SteerInputView.swift:66,86`,
   `PalettePreviewCard.swift:407`, `PlanReviewStyle.swift:165`, `ReceiptNotificationCard.swift:64`,
   `TimelineNodeViews.swift:826`, `DocumentChatOverlay.swift:208,523`, `DocumentViewerModal.swift:453`,
   `OnboardingView.swift:342,345`, `SetupRows.swift:227,283`.
2. Ad-hoc shadows → `ThemeShadow` / depth tokens: `PlanReviewSheets.swift:38`, `PlanReviewView.swift:116,172`,
   `DocumentViewerModal.swift:732-733`, `AgentCursorView.swift:115,135,155` (cursor ring white at :114,119,131,152
   can use `Theme.onFill`).
3. **T08:** `NotesDrawerStyle.swift:49-56` still carries `STUB(T08)` and `Color(nsColor: .systemIndigo)`;
   `Theme.info` exists since F1. Replace with `Theme.info` and drop the stub (also 08-#11).
4. `GeneralSettingsPane.swift:334-455`: iOS-only remote-Mac block still uses BlueTheme
   `.primaryBlue` / `.textSecondary` / `.textPrimary` and a `.borderedProminent` Connect button. Migrate to
   `Theme` or move the block out of the redesign file.

### Q-QA-stub · stubs that name no BACKEND R-item (ORCHESTRATION §6) · process
| File:line | Stub | Proposed route |
|---|---|---|
| `Views/Notes/NotesDrawerStyle.swift:49` | STUB(T08) Theme.info | stale: remove (Q-QA-colour 3) |
| `Views/Components/WelcomeView.swift:62` | STUB(T03) ⌘K opens the palette "once T03 lands" | stale: T03 landed; T13-wire wires it, then remove (also 01-#4) |
| `Views/Timeline/TimelineHeaderView.swift:118` | STUB(T02) traffic lights | T13-wire (requests/T02.md Q2) |
| `Views/Onboarding/OnboardingServices.swift:122` | STUB(T12) ⌘K notification | T13-wire (requests/T12.md Q2, `App/AppDelegate.swift`) |
| `Views/Notes/NotesComposerFocus.swift:10` | STUB(T08) composer focus | app-side: requests/T08.md Q5 (ChatState focus request) |
| `Views/ComputerUse/Live/GuardCardView.swift:25` | STUB(T07) injected exact-action block | app-side: requests/T07.md Q1 (T05 init) |
| `Views/Composer/ComposerModel.swift:266` | STUB(T02) Attach Finder Selection | needs a new BACKEND item or a T02 deviation (no R-item today) |
| `Views/Composer/ComposerModel.swift:269` | STUB(T02) Read My Screen | same |
| `Views/Timeline/TimelineNodeViews.swift:834` | STUB(T02) Show Log | same (no log viewer IPC) |

## Per surface

### 01 Main Panel (owner T02)
- **Q-01-1 (01-#13) · approval node drawn twice · visual/behaviour.** `TimelineApprovalContent` draws its
  own node + "Waiting for your approval" row, then hosts `ApprovalCardHost` with the default `.inline`
  style, which draws a second node, headline, "Denies itself…" and rail. Breaks
  `TimelinePanelv2.anatomy.md:300-310`.
  ```diff
  // ui/AIAgentUI/Views/Timeline/TimelineNodeViews.swift:737
  -                ApprovalCardHost(request: request, responder: responder)
  +                ApprovalCardHost(request: request, responder: responder, style: .bare)
  ```
  If the timeline keeps its own row, it must then carry the C16 "Denies itself if you don’t answer"
  stand-in (see Q-05-3); `.bare` doesn't.
- **Q-01-2 (01-#4) · ⌘K keycap text uses `fg1`, anatomy `fg-2` · visual.** `Views/Components/WelcomeView.swift:65`
  `.foregroundStyle(Theme.fg1)` → `Theme.fg2` (`TimelinePanelv2.anatomy.md:154-157`).

### 02 Input Area (owner T02)
- **Q-02-1 (02-#8) · "Repeat Last Task" age copy · copy.** Deck "2 h ago" (`Composer.copy.md:33`); live
  `RelativeDateTimeFormatter()` gives "2 hours ago" (`Views/MainInputAreaView.swift:85`). Use
  `unitsStyle = .narrow` (verify the output) or format by hand.
- **Q-02-2 (02-#9) · talking timer wraps "0:0 / 3" · visual.** `ComposerView.swift:820-821` add
  `.lineLimit(1).fixedSize()`; give the Deep Think label `.lineLimit(1)` so it yields first
  (`Composer.anatomy.md:113-115`).
- **Q-02-3 (02-#10) · mic padding while talking 8/9 vs 8/10 · visual.** `ComposerView.swift:826-827`:
  `.padding(.leading, talking ? 8 : 0).padding(.trailing, talking ? 10 : 0)` (`Composer.logic.md:286`).
- **Q-02-4 (02-#11) · chip names truncate in the middle, anatomy tail · visual.** `ComposerView.swift:933`
  `.truncationMode(.tail)`, or log a T02 deviation (keeps extensions visible).
- **Q-02-5 (02-#12) · listening caret is a "▏" glyph, anatomy a 2 × 17 bar · visual.** `ComposerView.swift:198`.
  Log as a T02 deviation (same reason as F1's reply caret) or draw a bar.

### 03 Command Palette (owner T03)
- **Q-03-1 (03-#1) · card buttons 12 pt too high · visual.** Missing `flex:1` spacer
  (`Palette.anatomy.md:206-207`): `Views/Palette/PalettePreviewCard.swift:150` add `Spacer(minLength: 0)`
  before `buttons`.
- **Q-03-2 (03-#2) · `line-height:1` boxes ≈ 2 pt tall · visual.** Group header, esc cap, row chip, card
  chip, thumb label (`Palette.anatomy.md:53,42,81,134,140`): drop 1 pt of vertical padding at
  `PaletteOverlay.swift:338,210,376`, `PalettePreviewCard.swift:124,190`.
- **Q-03-3 (03-#3) · single-line rows lose CSS half-leading · visual.** Facts 21 vs 22.8, steps 23.2 vs
  24.2, quote 33 vs 36.9 (`Palette.anatomy.md:167,183,144`): add half-leading padding at
  `PalettePreviewCard.swift:237-246,278,135`; mono `lineSpacing` at :288.

### 04 Plan Review (owner T04)
- **Q-04-1 (04-#1) · inspector value column ≈ 131 pt instead of 210/192 · visual (live too).** Before/After
  wrap to 3 and 7 lines. `Views/PlanReview/PlanReviewPanes.swift:554,561,583`: add
  `.frame(maxWidth: .infinity, alignment: .leading)` to the value `Text`s (`PlanReview.anatomy.md:426,448`).
- **Q-04-2 (04-#2) · sheet scrim lacks `blur(3px)` · visual.** `PlanReviewView.swift:37-60`:
  `.blur(radius: model.sheet == nil ? 0 : 3)` on the window content (`PlanReview.anatomy.md:524`).
- **Q-04-3 (04-#3) · After path not elided to "…/Fall 2026/…" · copy.** `PlanReviewPanes.swift:547-548`
  (`PlanReview.copy.md:168`). The full path is arguably more honest: fix or log a deviation.
- **Q-04-4 (04-#4) · middle truncation vs tail · visual.** `PlanReviewPanes.swift:213,218,224,348,483`
  (`PlanReview.anatomy.md:311,318,322,357,420`). Fix or log a deviation (Finder-style).
- **Q-04-5 (04-#5) · tree Before header subtitle truncates by 2 pt · visual.** `PlanReviewPanes.swift:287-292`:
  replace the trailing `Spacer` with `.frame(maxWidth: .infinity, alignment: .leading)` on the subtitle.
- **Q-04-6 (04-#6) · `line-height:1` labels and tags ≈ 1.5-2 pt tall · visual.** `PlanReviewPanes.swift:25,530`,
  `PlanReviewStyle.swift:216`: 1 pt less vertical padding.
- **Q-04-7 (04-#7) · single-line rows lose half-leading · visual.** `PlanReviewSheets.swift:191-197`,
  `PlanReviewPanes.swift:567,582-583` (`PlanReview.anatomy.md:589,448,426`).

### 05 Approval Cards (owner T05)
- **Q-05-1 (05-#5) · live headline truncated "Waiting for your ap…" · visual.** No-deadline stand-in set in
  the 11 pt mono timer font with `.fixedSize()` (`ApprovalCard.swift:444-452`). Use a proportional 11 pt
  font for the stand-in and give the headline `.lineLimit(1).layoutPriority(1)`. Every live card hits this
  today (R1). See also Q-QA-1.
- **Q-05-2 (05-#6) · open node ring 50 % on low/medium, logic says 60 % at every risk · visual.**
  `ApprovalCard.swift:691` `colors.edge` → `colors.base.tint(60)` (`ApprovalCard.logic.md:208`).
- **Q-05-3 (06-#15) · bare and floating cards never say they deny themselves · copy, C16.** The stand-in
  lives only in the inline headline; the Terminal's bare card and the Doc viewer's bare card show neither a
  countdown nor the copy. `ApprovalCard.swift:546-548`: when `timer.short` is empty and the card is open and
  not `.inline`, show `timer.text` in the band (`Theme.Fonts.bandDetail`).
- **Q-05-4 (05-#15) · floating footer says "Allow needs Touch ID" beside a Deny-only row · copy.**
  `ApprovalCard.swift:293`: use `footAuth` only when an Allow is drawn (built-in or injected).
- **Q-05-5 (05-#17) · strings outside the copy deck · copy (docs).** "Sending your answer…", "Denied",
  "Denied: owner confirmation did not succeed. Nothing ran." (`ApprovalCard.swift:75,80,86`): add to the T05
  Deviations.

### 06 Terminal Panel (owner T06)
- **Q-06-1 (06-#9) · detail pane starts 10 pt low · visual.** `Views/Shell/TerminalPanelView.swift:384`
  `LazyVStack(spacing: 10)` → `spacing: 0` (the zero-height anchor adds the gap; `TerminalPanel.logic.md:316`).
- **Q-06-2 (06-#13) · a stopped task reads "Done" with a green dot · copy/behaviour.**
  `Views/Shell/TerminalPanelModel.swift:614-617`: when the last run is `.stopped`, return ("Stopped", `.idle`)
  (`TerminalPanel.copy.md:141`; T06 Deviation 8 drops only "by you").
- Docs: `handoff/status/T06.md` lines 24 and 76 still describe the old "Paste it in Terminal." toast; the code
  (after cf8b15c) always shows the safer "Careful: …" warning. Update the status file.

### 07 Computer Use (owner T07)
- **Q-07-1 (07-#23) · bar headline shows a phase ("Agent working", "Performing the next step"), not the
  action · copy.** `LiveOverlayModel.swift:677-707`; none of the strings are in the deck and several use em
  dashes ("Next step ready — Go or Skip"). Needs action narration from the host (new BACKEND item) or use the
  cursor label meanwhile; log as a deviation either way and fix the dashes to " · ".
- **Q-07-2 (07-#24) · "paused" state uses "Resume" and no banner · copy.** `LiveOverlayModel.swift:722,782,813`:
  "Hand Back" and the "Paused · you’re in control" headline/banner (`ComputerUse.logic.md:211,227,250`).
- **Q-07-3 (07-#25) · Pause disappears while a guard card is up · behaviour/visual.** `LiveOverlayModel.swift:716,726`
  (`ComputerUse.logic.md:228`). Add it back or log a deviation (pausing while the agent already waits).
- **Q-07-4 (07-#26) · guard card covers the cursor label · visual.** `LiveOverlayController.swift:772-774`:
  add the cursor label rect to the placement's avoid rects.
- **Q-07-5 (07-#27) · guard footer copy and em dashes · copy.** `GuardCardView.swift:341-351`
  (`ApprovalCard.copy.md:146-147`).
- **Q-07-6 (07-#28) · wrong steps struck through on Stop · visual.** `LiveOverlayModel.swift:839`: keep the
  running step open; strike only later steps (`ComputerUse.logic.md:218,233-235`).
- **Q-07-7 (07-#29) · no denied state after Deny · behaviour, C7.** `LiveOverlayModel.swift:1184-1188`
  `applyGuardResolved` ignores `decision`; the card just vanishes. Show a denied note with no retry
  (C7 forbids a re-ask path; the note must not offer one). Copy: `ComputerUse.copy.md:31-32`.
- **Q-07-8 (07-#30) · extra 48 pt target ring on every `arrow_to` · visual.** `LiveOverlayModel.swift:1019`
  `highlightAgentPoint`: highlight clicks only, or log a deviation.

### 08 Notes Panel (owner T08)
- **Q-08-1 (08-#12) · text blocks lose CSS half-leading · visual.** `Views/Notes/NotesDrawerStyle.swift:89-91`
  `notesLineHeight`: add `.padding(.vertical, extra / 2)` (`NotesPanel.anatomy.md:82,89,93,150,154,158,169,232,235,261`).
- **Q-08-2 (08-#13) · empty/loading copy not in the deck · copy (docs).** `NotesDrawerView.swift:269,276,279`:
  add to the T08 Deviations.
- Also Q-QA-colour 3 (`Theme.info`).

### 09 Document Viewer (owner T09)
- **Q-09-1 (09-#8) · thumbnail number label line box 13 vs 10.5 pt · visual.** `DocumentViewerModal.swift:629-631`
  `.frame(height: 10.5)` (`DocViewer.anatomy.md:60`).
- **Q-09-2 (09-#11) · user bubble 88 % cap includes padding · visual.** `DocumentChatOverlay.swift:360,592-602`
  (`DocViewer.anatomy.md:217`).
- **Q-09-3 (09-#12) · composer field 40 vs 42 pt · visual.** `DocumentChatOverlay.swift:224`: padding 7/11/7/7
  (`DocViewer.anatomy.md:276`).
- **Q-09-4 (09-#14) · "Proposed" tag overlaps the row text · visual.** `DocViewerFixtures.swift:447` and
  live `DocPDFPane.swift:364` (place the tag after the line end or above it) (`DocViewer.anatomy.md:160`).
- **Q-09-5 (09-#19) · `.bold` icons where the rule allows medium/semibold · visual, shared rule 10.**
  `DocumentChatOverlay.swift:207,266,452`, `DocumentViewerModal.swift:511,545` → `.semibold`.

### 10 Task Receipt (owner T10)
- **Q-10-1 (10-#10) · notification sentence is `fg1` at 1.45, anatomy `fg-2` at 1.4 · colour.**
  `ReceiptSections.swift:141-150` sets `fg1` inside `ReceiptSentence`, so `ReceiptNotificationCard.swift:98-99`
  can't override it. Add `color` / `lineHeight` parameters (`Receipt.anatomy.md:47`).
- **Q-10-2 (10-#11) · window action bar always pinned and full width · visual.** `ReceiptView.swift:163-186`:
  sticky behaviour via `ViewThatFits(in: .vertical)`; background inside the 28 pt column padding
  (`Receipt.anatomy.md:177,711`).
- **Q-10-3 (10-#12) · `.bold` icons · visual, shared rule 10.** `ReceiptView.swift:114`,
  `ReceiptNotificationCard.swift:77` → `.semibold`.
- Note (not counted): file rows squash to 34 pt in the flattened render (`ReceiptSections.swift:393`
  `minHeight: 34`). Live rows scroll, but a fixed-height, non-scrolling host would show it.

### 11 Settings (owner T11)
- **Q-11-1 (11-#2) · every pane's content ≈ 18 pt low · visual.** `Views/Settings/SettingsWindowView.swift:390`
  `VStack(spacing: 18)` → `spacing: 0` around the scroll anchor (`Settings.anatomy.md:65`).
- **Q-11-2 (11-#3) · title-bar chevrons 18 vs 15 pt; title 6 pt right · visual.** `SettingsWindowView.swift:444`
  (`Settings.logic.md:290`).
- **Q-11-3 (11-#4) · two-line rows 2.5-3 pt short · visual.** `SettingsChrome.swift:272-289` half-leading
  padding (`Settings.anatomy.md:140,150,162,197`).
- **Q-11-4 (11-#5) · row icon slot 16 vs 14 pt · visual.** `SettingsChrome.swift:267` (`Settings.logic.md:173,180,184`).
- **Q-11-5 (11-#12) · "Launch at login" vs the row name "Open at login" · copy.** `GeneralSettingsPane.swift:299,523`
  (`Settings.copy.md:133`).

### 12 First Run (owner T12)
- **Q-12-1 (12-#3) · locked rail steps dimmed twice · visual.** `Views/Onboarding/OnboardingView.swift:355,364-365`
  `.disabled` on a `.plain` button over an `fg-3` label: use a label-only button style
  (`Onboarding.logic.md:139`). `select()` already guards `canVisit`.
- **Q-12-2 (12-#12) · Folders mode control always wraps to a second line · visual.** `SetupRows.swift:240`
  `idealWidth: 170` so `ViewThatFits` measures like CSS `flex: 1 1 170px` (`SetupRows.anatomy.md:33,41,49`).
- **Q-12-3 (12-#13) · empty Folders notice says "until you add one", but the step can't add · copy.**
  `OnboardingModel.swift:85` → "…until one is added in Settings › Folders."
- **Q-12-4 (12-#15) · risk-row icons unframed; text shifts 1-3 pt per row · visual.** `SetupRows.swift:433`
  `.frame(width: 14)` (`SetupRows.anatomy.md:92-98`).

## Notes for the orchestrator (no code change)
- **Prototype package bug:** `design/components/02 Input Area.dc.html` mounts the composer with
  `<dc-import name="InputArea">`, and there is no `InputArea.dc.html`, so the 1b/1a/1c frames are empty in
  any browser. T13-QA captured `Composer.dc.html` instead.
- **Render scales differ from the brief's "1 px = 1 pt":** T04 renders at 1.5×; T05, T07, T09, T10, T11
  and T12 at 2×; T02, T03, T06, T08 at 1×. The diff reports convert to pt.
