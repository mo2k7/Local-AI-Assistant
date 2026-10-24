# 08 Notes Panel · visual diff (T13-QA)

Variant: 1b "List and reader side by side" · Task: T08 · Anatomy: reference/NotesPanel.anatomy.md · Copy: reference/NotesPanel.copy.md

## How this was compared

- **Prototype**: `proto-<state>.png`, headless Chrome at 1x, a 1080 px clip of `[id="1b"]`, with the state set from the page's demo switcher. The floating chat panel on the right, the desk and the IDEA / MOTION / SWIFTUI notes are scenery and were ignored.
- **App**: `app-<state>.png` from `T08SnapshotRenderTests` at 1x. The drawer is 648×704 with margins; the closed tab is 502×728.
- **Size checks**: sizes were measured on the images (1 px = 1 pt). Suspect sizes were confirmed in `NotesDrawerView.swift`, `NoteBlockViews.swift`, `NotesDrawerStyle.swift` and `FlashcardView.swift`.
  - Drawer: 600 × 656, radius 16.
  - Header: 48 high, search 200 wide.
  - Columns: list 228, reader padding 12/18/20.
  - Rows: tile 26, padding 7/8, gap 1.
  - Flashcard: 156 high.
  - Formula rows: about 55.
  - Timeline rows: 34.
  - Handle: 34 × about 100.
  - All of these match.
- **Copy**: every visible string was checked against `NotesPanel.copy.md` and the labels in `NotesPanel.logic.md`: Flip / Quiz / Previous / Shuffle / Next / Pin / Pinned / Ask / Question / Answer.
- **Treated as rendering, not differences**:
  - The panel and card backgrounds read greyer in the app. `panel-bg` and `card-bg` are translucent, and the render draws no backdrop blur behind them.
  - Hairlines look faint. They are present in code: the list divider at `NotesDrawerView.swift:95` and the reader rule.
  - Line wraps differ slightly ("git push -u / origin HEAD"). That is Apple's orphan-avoiding line breaking, and the column widths measure equal.
  - The loading spinner shows as the yellow placeholder because ImageRenderer can't draw ProgressView.
- **App-only states with no prototype capture**, checked against copy only: summary, points, flashAnswer, quizAnswer, quizDone, quizAllRight, search, noResults, empty, loading, large, and the dark renders.

## State pairs
| Prototype | App render | Notes |
|---|---|---|
| proto-list | app-study | The prototype's default "list" state opens the study guide, the same as `app-study`. |
| proto-study-guide | app-study (+ app-study-dark) | |
| proto-flashcards | app-flash (+ app-flash-dark, app-flashAnswer) | |
| proto-quiz | app-quiz (+ app-quizAnswer, app-quizDone, app-quizAllRight) | The app fixture is on card 2 ("Card 2 of 8 · 1 right"). The chrome matches. |
| proto-formula-sheet | app-formula | |
| proto-comparison | app-table | |
| proto-timeline | app-timeline (+ dark) | |
| proto-cheat-sheet | app-cheat | |
| proto-tag-midterm | app-tag | |
| proto-closed | app-closed (+ dark) | The tab on the panel edge. |

## Differences
| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | all open | Header More button | Search · Close only (anatomy:34-43) | Adds a More (`ellipsis`) button before Close | explained | T08 Deviations, "Features the design has no place for" |
| 2 | all with a reader | Reader More button | Pin · Ask (anatomy:115-120) | Adds a More button (Edit, Version History, Delete) | explained | same |
| 3 | all | Type tile icons | Lucide: stacked cards, Σ, timeline glyph, `>_` terminal, note | `bolt.fill`, `function`, `list.bullet.below.rectangle`, `doc.text.magnifyingglass`, note.text | explained | T08 Deviations, "Flashcards icon"; foundations/icons.md:21,45,48,103 |
| 4 | timeline | "In N days" tags | "In 8 days" / "In 13 days" (copy:17-18) | "In 7 days" / "In 12 days" (computed from the render date) | explained | T08 Deviations, "Visual details" |
| 5 | flashcards | Flip motion | `npFlip` 200 ms scale-fade | 300 ms Y flip (scale-fade only when the card changes) | explained | T08 Deviations, "Flip motion" |
| 6 | closed / header | Tooltips | "Notes ⌘⌥N" / "Close ⌘⌥N" (anatomy:13, 41) | "Notes" / "Close" | explained | T08 Deviations; requests/T08.md Q1 |
| 7 | reader | Ask toast | "Ask about “…” in the panel" (copy:22-23) | No toast. Ask fills the composer instead | explained | C29; T08 Deviations |
| 8 | list | Drag reorder and drop mark | `draggable`, a 2 pt blue drop mark, the "Moved to" toast (anatomy:69-73) | Not draggable | explained | T08 Deviations; BACKEND R11; requests/T08.md Q4 |
| 9 | list / reader (live data) | Groups and the "From:" link | Course / project groups and a From link (anatomy:61, 137-142) | Present in the previews. On live notes there is one "Notes" group and no From link | explained | T08 Stubs; BACKEND R11 |
| 10 | tag row | Third-line sliver | The 62 px max height clips a sliver of a third line | Only whole lines show | explained | T08 Deviations, "Visual details" |
| 11 | comparison | `Theme.info` tint | `--info` | Local `NotesDrawerStyle.info` (system indigo) | Fixed in 9201fc7 | T13-wire made `NotesDrawerStyle.info` = `Theme.info` and dropped the stub; no literal colour is left |
| 12 | study-guide, tag-midterm, cheat-sheet, comparison, flashcards, list rows | **Line height at block edges** | CSS line-height adds half-leading above and below every line, so each block is `lh × size × lines` tall (anatomy:82, 89, 93 rows; 150 heading 13.5/1.3; 154 paragraph 13/1.55; 158 callout 12.5/1.45; 169 bullets 13/1.5; 232, 235 key/value 12/1.4; 261 card 16/1.4) | `notesLineHeight` only adds `lineSpacing((lh−1.2)×size)` between lines, so each block loses that amount (`NotesDrawerStyle.swift:89-91`). Measured: bullet items 46 → 43, single-line key/value rows 29 → 27, the callout 71 → 69, the heading-to-paragraph gap 33 → 28, list rows 49 → 47 | Fixed in 93bce48 | `notesLineHeight` adds `extra / 2` above and below each block (CSS half-leading) |
| 13 | empty, loading (app-only) | **Copy not in the deck** | The deck has only "No notes match. Clear the search or tag." (anatomy:98) | "No notes yet", "The session pad will appear here and the agent will keep writing into it.", "Loading notes…" (`NotesDrawerView.swift:269, 276, 279`). Not in the deck and not listed as a deviation | Explained | T08 Deviations, "Copy, keys and features": app-only empty / loading states the deck has no copy for |

## Summary
Explained: 12 · Fixed: 2 (9201fc7, 93bce48) · Unexplained: 0

Renders regenerated in 93bce48; check icons are `.semibold` (shared rule 10).
