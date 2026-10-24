# 04 Plan Review · visual diff (T13-QA)

Variant: 1b "Folders, list and inspector" · Task: T04 · Anatomy: reference/PlanReview.anatomy.md · Copy: reference/PlanReview.copy.md

## How this was compared

- **Prototype**: `proto-<state>.png` are headless-Chrome captures at 1x (1180 × 996, the 1100 × 720 window at 41,91), one per SHOW state, plus `proto-review-dark.png`. The desk, the captions and the IDEA / MOTION / SWIFTUI notes are scenery and were ignored.
- **App**: `app-*.png` come from the T04 render test (`planReviewStaticLayout`, so scroll areas and fields are drawn as plain views). They are **rendered at scale 1.5** (1722 × 1152 px = 1148 × 768 pt, window at 24,24 pt), not scale 1, so every pixel measure was divided by 1.5.
- **Data**: the app uses the 48-change School fixture (CPSC / ECON / ENGL / MATH / PHYS + Trash) with "All Changes" selected. The prototype uses 202 changes with PHYS 210 selected. Counts, names and selection differ by data, so I compared structure, sizes, colours and copy patterns.
- **Code checks**: every suspect size was checked in `PlanReviewStyle.swift` / `PlanReviewView.swift` / `PlanReviewPanes.swift` / `PlanReviewSheets.swift`. These match the anatomy and are not listed: header 52, filter bar 40, column header 30, sidebar 232, inspector 300, rows 42 / 32 / 26, tree indent 16, footer buttons 200 × 34 r9, revise field 34 r9, sheet 400 r14 padding 22 gap 14, thumb 120 r9, field boxes 28 r7, colour tokens.
- **Text-only states**: noMatch, trashFilter, medium, large / largeTree, failed and declined have no SHOW partner. They were checked against the anatomy / copy / deviations.
- **Not counted**:
  - Traffic lights are drawn only in renders (deviation 2).
  - Proposal time and elapsed time depend on the fixture.
  - "Kind" is the system `UTType` description ("Office Open XML word processing document" vs the deck's "Word document"), which is live data.
  - Sidebar / list group order is alphabetical (`PlanReviewPlan.swift:373`); the prototype uses its demo course order, which has no live counterpart.

## State pairs

| Prototype | App render | Notes |
|---|---|---|
| `proto-review.png` | `app-pending.png` (card attached), `app-waiting.png` (before the card, with banner) | Main pair. Inspector grid width (#1), After path (#3), truncation (#4). |
| `proto-review-dark.png` | `app-pending-dark.png`, `app-waiting-dark.png` | Dark tokens match. Same items as light. |
| `proto-with-edits.png` | — | No partner: rename, include toggles and the "Edited" tag need R4 (C18). See #18. |
| `proto-tree-view.png` | `app-tree.png`, `app-tree-dark.png`, `app-largeTree.png` | Tree sizes match. Header subtitle truncated (#5). No "Empty · kept" (#14). |
| `proto-revised-by-agent.png` | `app-differs.png` (closest banner state) | No real partner: revise-in-words / Undo Revision need R4 `prompt.plan_ref` (C18). See #19. |
| `proto-touch-id.png` | `app-auth.png` | Sheet size matches. No blur (#2). Single Cancel (#8). |
| `proto-applying.png` | `app-applying.png` | Indeterminate bar (#9). No blur (#2). |
| `proto-done.png` | `app-done.png` (+ `app-failed.png`, `app-declined-dark.png`) | Facts pitch (#7), result copy (#10). No blur (#2). |

## Differences

| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | review, tree, trashFilter, done-behind | Inspector Before / After and facts grids | `grid-template-columns:52px minmax(0,1fr)` (`reference/PlanReview.anatomy.md:426`) and `70px minmax(0,1fr)` (:448): value columns **210 / 192 pt** wide. Prototype Before = 2 lines, After = 3. | Value column measures about **131 pt**, an even split of 272 − 10. Before wraps to 3 lines and After to 7 ("~/Documents/ \| School/Lab 01 – \| Report.docx"), and "Kind" wraps at about 125 pt. The value `Text`s have no flexible frame (`PlanReviewPanes.swift:554, :561, :583`). | Fixed in 93bce48 | `PlanReviewPanes.swift` value cells `.frame(maxWidth: .infinity)`; Before 2 lines, After 4 (full path, see #3) |
| 2 | touch-id, applying, done, failed, cancelled | Sheet scrim | `color-mix(panel-bg 62%)` **+ `backdrop-filter:blur(3px)`** (:524). The content behind the sheet is unreadable. | 62% tint only (`PlanReviewSheets.swift:18-19`). Row text reads crisply through the 0.88 `input-bg` sheet. | Fixed in 93bce48 | `PlanReviewView.swift`: window content `.blur(radius: 3)` while a sheet is up |
| 3 | review, tree, revised | Inspector After path | `'…/Fall 2026/' + group + sub + name` (copy :168, logic `insp.after`), e.g. "…/Fall 2026/PHYS 210 – Thermal Physics/Lectures/Lecture 01 – Temperature.pdf" | Full display path "~/Documents/School/Fall 2026/CPSC 110 – Computation and Programming/Labs/Lab 01 – Report.docx" (`PlanReviewPanes.swift:547-548`) | Explained | T04 Deviation 18: the full After path is what Approve allows; an elided prefix could hide a destination outside the root |
| 4 | review, tree | Truncation of row name, line 2, destination pill, tree file names, Folder field | `text-overflow:ellipsis`, i.e. tail truncation (:311, :318, :322 hidden, :357, :420). Prototype: "PHYS 210 – Thermal Physics / Lec…", "Academic Calendar …". | `.truncationMode(.middle)` (`PlanReviewPanes.swift:213, :218, :224, :348, :483`): "CPSC 110 – Com…gramming / Labs", "Lecture…gines.pdf" | Explained | T04 Deviation 17: Finder-style middle truncation keeps extensions and leaf folders visible in a review the owner approves |
| 5 | tree-view | Before column header subtitle | `overflow:hidden;text-overflow:ellipsis` (:339). Fits whole: "~/Documents/School · 42 files". | "~/Documents/S…ool · 47 files". The 8 pt HStack spacing before `Spacer(minLength: 0)` leaves about 196 pt for a string about 198 pt wide (`PlanReviewPanes.swift:285-293`). | Fixed in 93bce48 | subtitle `.frame(maxWidth: .infinity)` replaces the trailing Spacer; the whole subtitle fits |
| 6 | all | `line-height:1` labels render at natural height (about +1.5 to 2 pt) | Caps labels `600 10px/1` (sidebar header padding 6/6 = **22 pt**, :99; NAME / FOLDER / WHY :398, :412, :442). Tags `600 10.5px/1` + 3+3 = **16.5 pt** (:233, :274, :315, :361). Thumb label `10.5px/1` + 3+3 (:393). | Sidebar header about **23.6 pt**. NAME label → field about 1.3 pt lower. Tags about **18.5 pt** (`PlanReviewStyle.swift:216`; `PlanReviewPanes.swift:25`, :530). | Fixed in 93bce48 | `planReviewLineBox`: caps labels 10 pt, tags 10.5 + 3 + 3 = 16.5 pt, thumb label 10.5 pt; sidebar header 22 pt |
| 7 | done, review | Single-line rows shorter than their CSS line-height | Sheet facts `12.5px/1.4` + gap 6 = **23.5 pt** pitch (:589). Inspector facts `12px/1.35` + gap 5 = **21.2 pt** (:448). Paths `11.5px/1.45` = **16.7 pt** per line (:426). | Sheet facts **21.3 pt** (`PlanReviewSheets.swift:190-197`). Inspector facts about **19.3 pt** (`PlanReviewPanes.swift:579-587`). Path lines about **15.7 pt** (`lineSpacing(2)`, :567). | Fixed in 93bce48 | `planReviewLineHeight`: sheet facts 12.5/1.4, inspector facts 12/1.35, paths 11.5/1.45 with half-leading |
| 8 | touch-id | Touch ID sheet buttons and helper line | Cancel + "Use Password…", plus "Prototype: click the fingerprint…" (:541-549) | Cancel only. The system prompt offers the password. Decorative fingerprint. | explained | T04 Deviation 8 |
| 9 | applying | Applying sheet | "155 of 202", percentage bar, "Moving Lecture 09 – Recording.m4a", Stop (:550-572) | "48 changes", indeterminate bar, "The agent is applying the changes you approved.", Stop only when `onStop` is passed | explained | T04 Deviation 9 |
| 10 | done | Result sheet | "4.1s" time, Moved / Renamed / Copied / To Trash / Skipped facts, skip sentence, "The receipt lists each one.", Undo All / Open Receipt enabled (copy :174-178) | Backend Applied count; facts only when nothing failed; "Every change finished."; Undo All / Open Receipt disabled; time only when `elapsed` is known | explained | T04 Deviation 10 (R5) |
| 11 | cancelled | Cancelled sheet buttons | Reopen Plan (copy :184) | Reopen Plan + Close | explained | T04 Deviation 11 |
| 12 | review, done | Approve icon tint | Finger icon `ink(danger)` when high risk (logic `approveTone`) | Finger in `fg-1` (no per-item tint in `EqualButtonRow`) | explained | T04 Deviation 12 |
| 13 | review, with-edits | Filter-bar hint | "Drag rows onto a folder · ⏎ renames · Space includes or excludes" (copy :188) | "↑ ↓ moves through the changes" | explained | T04 Deviation 3 (R4) |
| 14 | review, tree | Sidebar foot / tree "Empty · kept" | "Drag changes onto a folder to send them there. Double-click a folder to rename it." (copy :136). "Empty · kept" on moved-out folders (copy :130). | "To change where things go, tell the agent in the chat. It proposes a new plan for you to review." No "Empty · kept" badge. | explained | T04 Deviations 4, 14 |
| 15 | trashFilter | Trash rows | "Trash · <reason>" on line 2 (copy :122) | Name in danger ink, "Trash · from <folder>" | explained | T04 Deviation 5 (R4) |
| 16 | review | "Why" section in the inspector | Shown, e.g. "The title slide reads …" (:439-446) | Hidden live; shown only in the fixture `app-why.png` | explained | T04 Deviation 6 (R4) |
| 17 | medium | Medium-risk text | "… Nothing is deleted, and every change can be undone." (copy :157) | "… Nothing is deleted." | explained | T04 Deviation 7 (R5) |
| 18 | with-edits, all | Checkboxes, Include, revise field, folder buttons, rename | Live controls; with-edits shows a rename + "Edited" tag + "199 of 202" | Drawn disabled (checkbox at 55%, Include label `fg-2`), with help text. Nothing changes locally. No with-edits state. | explained | T04 Deviation 15; CONFLICTS C18 (STUB R4) |
| 19 | revised-by-agent | Revise-in-words result banner (blue `rev` tint, brain icon, Undo Revision) | `banner.kind === 'rev'` (:77-92, logic :460) | Not reachable; revise is a STUB. The app's banners are the muted "Nothing is applied yet…" / "differ from its proposal" banners. | explained | CONFLICTS C18, C27; BACKEND R4 `prompt.plan_ref` |
| 20 | waiting | Approve before the apply card exists | Always enabled | Disabled with banner guidance until the digest-pinned `files apply` card is pending | explained | CONFLICTS C27 |
| 21 | review | Layout primitives | `NavigationSplitView` / `List(selection:)` (SWIFTUI note) | Fixed three-pane `HStack` and `LazyVStack`; sizes match the anatomy | explained | T04 Deviation 1 |
| 22 | review | Window title | "Organize School folder" (:26) | `taskTitle` from T13, else "Review n Changes"; the fixture passes the deck title | explained | T04 Deviation 13 |
| 23 | auth | Touch ID trigger | Trash → Touch ID (design); backend `requires_owner_auth=False` | UI adds owner auth on high risk | explained | CONFLICTS C28, C1 |
| 24 | review | Size / Modified facts | Always present (logic `insp.facts`) | Blank until read from disk; the selection summary adds size once every source is read | explained | T04 Deviation 16 |
| 25 | applying | Plan-step pills during apply | Approve ✓, Apply current | Same | explained | — (match, listed for completeness; not counted) |

## Summary

Explained: 20 · Fixed: 5 (93bce48) · Unexplained: 0 (row 25 is a match and isn't counted)

Fix lane C (93bce48) also routed the literal colours (Q-QA-colour) through tokens: the sheet lift and the List / Tree segment shadow are `ThemeShadow`s, the traffic-light ring is a `ThemeRGBA`, the checkbox glyph is `Theme.onFill`, `PlanReviewColors.info` is `Theme.info`, and every icon weight is `.semibold` or lighter (shared rule 10). Renders regenerated.
