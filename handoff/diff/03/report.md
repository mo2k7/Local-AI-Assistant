# 03 Command Palette · visual diff (T13-QA)

Variant: 1b "Preview beside the panel" · Task: T03 · Anatomy: reference/Palette.anatomy.md · Copy: reference/Palette.copy.md

## How this was compared

- **Prototype**: `proto-<state>.png` are headless-Chrome captures at 1x (1700 × 956, light and dark side by side). Each state was set with the page's own SHOW switcher. `proto-1b-default.png` is the task agent's older full-page capture. The desk background, the blurred mock panel, the IDEA / MOTION / SWIFTUI notes and the traffic lights are scenery and were ignored.
- **App**: `app-<state>.png` are 798 × 728 renders at scale 1 from `T03SnapshotRenderTests`, through the static snapshot path (`\.staticSnapshotRendering`). The preview card is drawn inline, 12 pt from the 420 pt stand-in panel. `app-<state>.png` use the prototype's fixture catalog (`PaletteFixtures`). `app-live-*.png` use the live catalog with test input.
- **Measuring**: pairs were measured in pixels, with list and card origins aligned. Every size that looked off was then checked in `PaletteOverlay.swift` / `PalettePreviewCard.swift` against the anatomy line.
- **Copy**: every visible string in the fixture renders was checked against `Palette.copy.md` (all verbatim). The strings in the live renders were checked against the T03 deviations.
- **Text-only states**: running (Current Task group), the toast, the edge flip and Reduce Motion have no prototype capture in the SHOW switcher. They were checked against the anatomy / copy text only.
- **Not compared (render limits, not counted)**:
  - **Default footer**: in `app-default*.png` and `app-edge-flip*.png`, the static path lays the rows out unscrolled (`PaletteOverlay.swift:254-258`, `.frame(maxHeight: .infinity)` with no `minHeight`). Ten rows are taller than the space left, so the 32 pt footer is pushed out and clipped. The live path uses a `ScrollView` and keeps the footer. Every state whose rows fit shows the footer, and it matches.
  - **Mono block**: in `app-default-running.png` the mono block (the Stop Task preview) is an empty box. It sits in a horizontal `ScrollView`, which `ImageRenderer` can't draw.
  - **Line breaking**: AppKit text avoids a one-word last line, and Chrome doesn't. So "Safari · Swift Concurrency | Apple Developer" breaks after "|" in the app and before "Developer" in Chrome. The URL fact (`overflow-wrap:anywhere`, anatomy :173) breaks at "/" in the app, which takes 3 lines instead of 2. These are text-engine differences.
  - **Test-input dates**: `app-live-*` show "Dec 31, 1969 at 7:00 PM" under Recent Tasks. The test input uses `updatedAt = 0`. The format is `TimelineFormat.messageTime`.
  - **Panel stand-in**: `app-closed*.png` and `app-toast*.png` show a stand-in panel. The palette is closed there, so the only things to compare are the toast (copy and 118 pt offset, both correct) and the absence of the palette.

## State pairs

| Prototype | App render | Notes |
|---|---|---|
| `proto-default.png` (+ `proto-1b-default.png`) | `app-default.png`, `app-default-dark.png` | Footer clipped in the static render (render limit). Card text breaks differently (text engine). |
| `proto-typing-a-command.png` | `app-command.png` | Good pair. Card buttons sit 12 pt high (#1). |
| `proto-typing-a-sentence.png` | `app-sentence.png` | Good pair. Quote block 4 pt short (#3). |
| `proto-sub-list.png` | `app-drill.png`, `app-drill-dark.png` | Good pair. |
| `proto-task-preview.png` | `app-task.png`, `app-task-dark.png` | Good pair. Steps list and facts are shorter (#3). |
| `proto-file-preview.png` | `app-file.png` | Good pair. |
| `proto-closed.png` | `app-closed.png` | Nothing to compare: the palette is closed (T02 panel stand-in). |
| — | `app-*-running.png`, `app-toast*.png`, `app-edge-flip*.png` | No SHOW state. Checked against anatomy / copy. |
| — | `app-live-idle.png`, `app-live-running-dark.png`, `app-live-running-correction.png` | Live catalog. Checked against the T03 data deviations. |

## Differences

| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | all card states | Gap above the card's buttons | The `flex:1` spacer div (`reference/Palette.anatomy.md:206-207`) is a flex item in a `gap:12px` column (:116), so the buttons sit **24 pt** below the last block. Measured: command, Also row bottom → Turn On = 24 to 25 pt; default, note bottom → Ask = 24 pt. | No spacer, so the gap is **12 pt** (`PalettePreviewCard.swift:150-151`). Measured 12 to 13 pt in `app-command`, `app-default` and `app-sentence`. Each card is 12 pt shorter. | **Fixed in ca2216f** | Q-03-1: zero-height spacer item, 24 pt |
| 2 | all | `line-height:1` text renders at its natural height (about 1.2 em), so these boxes are about 2 pt taller | Group header `600 10px/1` with padding 10/4 = **24.5 pt** (:53). esc cap `500 11px/1` + 4+4 = **19 pt** (:42). Row chip `600 10.5px/1` + 3+3 = **16.5 pt** (:81). Card chip `600 11px/1` + 4+4 = **19 pt** (:134). Thumb label `10.5px/1` + 3+3 = **16.5 pt** (:140). | Header about **27 pt** (each group sits 2 to 2.5 pt lower; `PaletteOverlay.swift:338`). esc cap **21 pt** (:210). Row chip about **18.5 pt** (:376). Card chip about **21 pt** (`PalettePreviewCard.swift:124`). Thumb label about **18.5 pt** (:190). | **Fixed in ca2216f** | Q-03-2: boxes sized `size + 2 × padding` (`PaletteText.box`) |
| 3 | command, sentence, task, file, default | Single-line text whose CSS line-height is above natural loses its half-leading. `lineSpacing` only adds space between lines. | Facts `12px/1.4` + row gap 6 = **22.8 pt** pitch (:167). List rows `12px/1.35` + 3+3 + gap 2 = **24.2 pt** (:177, :183). Quote `13px/1.45` + 9+9 = **36.9 pt** (:144). Card subtitle `12px/1.35` (:128). Mono `11.5px/1.6` = 18.4 pt/line (:195). | Facts pitch **21 pt** (`PalettePreviewCard.swift:234-248`). Steps pitch **23.2 pt** (:262-278). Quote **33 pt** (:129-135). Header title→sub pitch 19 vs 20 (:168-172). Mono line about 16.5 pt (`lineSpacing(11.5*0.6-4)`, :288; code only, the block is a render limit). | **Fixed in ca2216f** | Q-03-3: `paletteLineHeight` (extra leading between lines + half above and below) |
| 4 | all | Root / panel size | Root 420 × 680, list `height:560px` (:11, logic `g`) | The panel is the app's 400 × 600 (resizable). The list keeps top 52 / sides 10 / max 560. | explained | T03 Deviations · Layout "Root 420 × 680" |
| 5 | all | Scrim blur | `backdrop-filter: blur(3px)` (:14) | 55% `panel-bg` tint only | explained | T03 Deviations · Layout "Scrim" |
| 6 | all | List / card glass | `blur(24px) saturate(180%)` (:26, logic `pg.bf`) | `.regularMaterial` under `input-bg` | explained | T03 Deviations · Layout "blur(24px) saturate(180%)" |
| 7 | all | Card shadow / position | `left:432px` (22 pt from the list), CSS two-layer shadow (logic `pg`) | 12 pt from the panel edge on the snapped side. In the app it's the child window's shadow; renders draw the CSS shadow inline. | explained | T03 Deviations · Layout "Card shadow", "Card left:432px" |
| 8 | all | Open / close / toast motion | `plIn 180ms`, `plFade 150ms`, `plToast 2.3s` (:9) | 200 ms drop, 250 ms card slide, 150 ms close, 4 pt rise toast | explained | T03 Deviations · Motion |
| 9 | live-idle, live-running | "For What's on Screen" group (Summarize This Page, Attach Finder Selection, Read My Screen) | Present (copy :6, :51-80) | Left out of the live catalog | explained | T03 Deviations · Data "For What's on Screen" |
| 10 | live (search) | Recent Files group | Present (copy :8) | Left out | explained | T03 Deviations · Data "Recent Files" (R10) |
| 11 | live-idle, live-running | Recent Tasks rows | Outcome tile (✓ / ✕), "Direct · Today 9:41", Done / Failed chip, Run Again (copy :112-144) | History icon, neutral tile, last-activity date, no chip, no ⌘⏎ | explained | T03 Deviations · Data "Recent Tasks are sessions" (R5) |
| 12 | live-running | Stop Task subtitle / toast | "Cancels du -sh · nothing on disk has changed", "Stop sent · the current step is cancelled" (copy :29, :31) | "Cancels du -sh"; toast "Stop sent" | explained | T03 Deviations · Data "Current Task" |
| 13 | live-running, live-running-correction | Pause After This Step, Send a Correction…, Ask the Agent while running | Runnable (copy :37-50, :244-254) | 50% rows reading "Not available yet" / "Corrections while it runs aren't available yet". Card buttons disabled. Footer drops the ⏎ hint. No "Queue as New Task". | explained | T03 Deviations · Data "Pause… / Send a Correction… / Ask the Agent while running" and "Unavailable rows" (R7) |
| 14 | live-idle | New Note from Reply when there is no reply | Enabled, "Saves the last answer to Notes" | 50% row, "No reply to save yet" | explained | T03 Deviations · "Unavailable rows" |
| 15 | live-idle | Open Terminal Panel subtitle | "12 commands today · last exit 0" (copy :106) | "12 commands · last exit 0" | explained | T03 Deviations · Data "Open Terminal Panel subtitle" |
| 16 | live-idle, live-running | Shortcut hints | ⌘⇧N, ⌘J, ⌘⇧F, ⌘⇧S … on rows | Only bound shortcuts (⌘., ⌘1–3, ⌘⇧D) | explained | T03 Deviations · Data "Shortcut hints" |
| 17 | live (Thinking Level) | Sub-list options | Low / Standard / High (copy :18-22) | Standard / High mapped onto Deep Think (the fixture render still shows Low) | explained | T03 Deviations · Settings "Thinking Level" |

## Summary

Explained: 14 · Fixed: 3 (#1–#3) · Unexplained: 0

## Fix B (after T13-QA)

Renders regenerated with `T03_WRITE_SNAPSHOTS=1 swift test --package-path ui --filter T03SnapshotRenderTests`.

- **#1 / Q-03-1** (Fixed in ca2216f). The card column has the anatomy's `flex:1` item before the buttons as a
  zero-height view, so it adds one more 12 pt gap (the card is content-sized, `h:auto`): 24 pt above the
  buttons. `app-command.png`: title top → Turn On top is 198 pt (prototype 201; was 186).
- **#2 / Q-03-2** (Fixed in ca2216f). `line-height:1` boxes are sized from the font size: esc cap and card chip
  19 pt, row chip and thumb label 16.5 pt, group header 24 pt (24.5 with its note). `PaletteText.box`.
- **#3 / Q-03-3** (Fixed in ca2216f). `paletteLineHeight(_:size:)` gives a text its CSS line height: the extra
  leading over SwiftUI's natural line (ascender and descender rounded up, measured) between lines, and half
  of it above and below. Applied to the header title (1.25) and subtitle (1.35), quote (1.45), description
  (1.5), facts (1.4), list rows (1.35), mono block (1.6) and note (1.45). `app-command.png` facts pitch is
  22.5 pt (prototype 23, anatomy 22.8; was 21).
- **Q-QA-colour** (Fixed in ca2216f): the primary card button's text is `Theme.onFill`
  (`Palette/PalettePreviewCard.swift` drops from 1 literal colour to 0).
- Tests: `T03QAFixTests` (spacer gap, box heights, measured single-line heights within 1 pt, no negative
  leading, `Theme.onFill`).
