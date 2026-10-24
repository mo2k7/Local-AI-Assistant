# 09 Document Viewer · visual diff (T13-QA)

Variant: 1a "Page links" · Task: T09 · Anatomy: reference/DocViewer.anatomy.md · Copy: reference/DocViewer.copy.md

## How this was compared
- **Prototype:** `proto-<state>.png`, headless Chrome at 1x (1180 × 978 crop of `[id="1a"]`, window 1100 × 720 at x 40, y 72), state set with the page's demo switcher. The desk, the IDEA / MOTION / SWIFTUI notes and the "1a Page links" label are scenery and were ignored. `proto-default.png` is the task agent's older full-page capture and was not used.
- **App:** `app-*.png` from `DocViewerRenderTests` (`docViewerStaticRender`). The PNGs are **2x** (2296 × 1536 px = 1148 × 768 pt canvas with a 24 pt margin), not 1x. All app measurements below are converted to pt.
- **Sizes.** Where a size looked off by more than a pixel or two, I checked it in code (`DocViewerStyle.swift` metrics and fonts, `DocumentViewerModal.swift`, `DocumentChatOverlay.swift`, `DocPDFPane.swift`, `DocViewerFixtures.swift`) against the anatomy line.
- **Compared as image pairs:** start, answer with links, text selected, asked about a passage, proposed edit, saved copy.
- **Compared against the anatomy / copy text and code only:**
  - live (`app-live*`), reading, streaming, not found, discarded;
  - the composer with an attached passage (no render; T09 Dev 15);
  - toasts (no render);
  - dark (`app-*-dark`; no dark prototype capture). Dark shows the same layout; its colours come from `Theme` tokens.
- **Render limits, not counted** (T09 Dev 13 and the brief):
  - The chat column is pinned to the bottom in renders, so earlier messages are clipped (ScrollView stand-in).
  - "Text Selected" has no selection tint.
  - The approval card's exact-action box is empty.
  - Window materials and blur are flattened.
- **Not counted · page typography.** In the prototype captures, the page body text is drawn at the inherited serif size (≈ 15–16 px). Several block styles are written as `font: 700 22px/1.2 inherit` (anatomy:116, 120, 128, 135, 142, 151, 160), and `inherit` inside the `font` shorthand is invalid CSS, so Chrome drops the whole declaration. The app follows the anatomy values (title 22 bold, sub / body 12, rows 11.5), so the app matches the spec, not the broken capture. Only valid lines were compared visually: the `isH` heading (13 bold system) and the footer (9.5) match the capture.
- **Not counted · page height.** Pages are 490 × 634 pt in the app. `min-height: 600px` (anatomy:102) is a minimum, so this is not a difference.

## State pairs
| Prototype | App render | Notes |
|---|---|---|
| proto-start.png | app-start.png (+ app-start-dark.png, app-live.png) | app-start is the fixture scope (`.scopedToFile`). app-live shows the production copy. |
| proto-answer-with-links.png | app-answer.png (+ app-answer-dark.png) | Chat clipped at the top (render limit). |
| proto-text-selected.png | app-select.png | No selection tint (render limit). |
| proto-asked-about-a-passage.png | app-quote.png | The user bubble carries the quote. The composer's attached-passage state has no render. |
| proto-proposed-edit.png | app-edit.png (+ app-edit-dark.png) | The prototype card is clipped by the column; the app card is pinned. |
| proto-saved-copy.png | app-saved.png | |
| — | app-reading, app-streaming, app-notFound, app-discarded, app-live(-dark) | No prototype state. Checked against copy and logic only. |

## Differences
| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | all | Title bar leading controls | Traffic lights 12 pt ×3, then the PDF badge with margin-left 6 (anatomy:14-23) | No lights. Badge at 14 pt leading, plus a trailing **Done** button (`DocumentViewerModal.swift:439-443`) | explained | T09 Dev 1 |
| 2 | all (live) | Chat header right label | "Reads this file only" (anatomy:189) | Live "Attaches this file" (`DocViewerStyle.swift:34-40`). Fixtures keep the prototype text. | explained | T09 Dev 2 · C31 |
| 3 | start (live) | Empty-state body | "Answers point to the page and passage they come from. Select any text in the PDF to ask about it." (anatomy:200) | "Your question goes to the agent with this file attached. It can still use its other tools. Select any text in the PDF to ask about it." | explained | T09 Dev 2 · C31 |
| 4 | start / footer chips (live) | Suggestions | 4 PHYS 210 questions. Chips "Midterm / Grading / Late policy / Highlight deadlines" (logic `SUG`, copy.md:15-16) | Summarize this document / What are the main points? / List the dates and deadlines in it (`DocViewerStyle.swift:103-107`) | explained | T09 Dev 3 |
| 5 | answer (live) | Tool line | "Reading pages 3, 4, 5…" / "Read pages 3, 4, 5" (copy.md:11-12) | Shown only with page data. Live shows a status line, then nothing. | explained | T09 Dev 4 · C31 |
| 6 | toasts | Toast copy | "Saved the passage to Notes · PHYS 210", "Saved a summary of this PDF to Notes · PHYS 210" (copy.md:20-21) | "Saved the passage to Notes", "Saved a note about this file to Notes" (`DocViewerStyle.swift:92-93`) | explained | T09 Dev 5 |
| 7 | all | Thumbnail content | Abstract bars, with the mark bar `#FFD60A` on p.4 when editing (anatomy:48-58) | Real page renders, including the edit annotations | explained | T09 Dev 6 |
| 8 | all | Thumbnail rail pitch | Label line box 10.5 pt (`font: 500 10.5px/1`, anatomy:60). Pitch 67 + 5 + 10.5 + 12 = 94.5 pt (measured 95). | The label `Text` uses its natural line height (~13 pt), so the pitch is ≈ 97 pt (measured 97–98). The 6th thumb sits ≈ 12 pt lower. (`DocumentViewerModal.swift:629-631`) | Fixed in 93bce48 | label `.frame(height: 10.5)`; pitch 94.5 pt |
| 9 | answer with links | Cited answer | Inline 18 pt chips inside selectable running text (anatomy:240) | Chips in a word-flow layout. Line breaks fall in different places, and the text isn't selectable. | explained | T09 Dev 7 |
| 10 | answer / asked about a passage | Active passage mark | Block fill `rgba(0,122,255,.13)`, radius 3, a 2 px ring hugging the block (box-shadow), padding 2/4 (anatomy:109, logic :139-140) | One highlight annotation per line (rounded ends), plus a square 2 pt ring annotation set wider than the text block | explained | T09 Dev 8 |
| 11 | answer with links, asked about a passage | User bubble max width | `max-width: 88%` on the content box, plus 11 pt padding each side and a 0.5 pt border (anatomy:217). The bubble can be ≈ 324 pt wide in the 342 pt column, so "When is the midterm and what does it cover?" fits on 1 line (306 pt). | `DocMaxWidth(fraction: 0.88)` is applied after padding, so the whole bubble is capped at 301 pt. The question wraps to 2 lines, and the quote bubble is ≈ 23 pt narrower. (`DocumentChatOverlay.swift:360`, `:600-602`) | Fixed in 93bce48 | `DocMaxWidth(fraction: 0.88, extra: 23)`: the cap is on the content box; the question fits on one line |
| 12 | all | Composer field height | 1 px border outside 6 pt padding, plus the 28 pt send button: 42 pt (anatomy:276, 291) | `strokeBorder` draws inside the 6 pt padding, so the field is 40 pt (`DocumentChatOverlay.swift:224-226`) | Fixed in 93bce48 | padding 7/11/7/7 inside the 1 pt `strokeBorder`: 42 pt |
| 13 | proposed edit | "Proposed" tag and sticky note | Pill tag radius 999, padding 2/5 (anatomy:168). Sticky note rotated 1.2° (anatomy:105). | Square FreeText tag, 54 × 16 (`DocPDFPane.swift:364`). Sticky note not rotated. | explained | T09 Dev 9 |
| 14 | proposed edit | Tag column on a row | `grid-template-columns: 88px 1fr auto; gap 10px` (anatomy:160). Row text wraps before the tag ("Assignment 04 due, 23:59 · / resubmit until Oct 30"). | The fixture typesets the row text across the full width (`DocViewerFixtures.swift:447`), and the tag annotation is laid over the line's right end (`DocPDFPane.swift:364`). "…resubmit until Oct 30**Proposed**" collides, and "Dec 9 … all chapters" touches the tag. | Fixed in 93bce48 | fixture rows that can carry the tag keep its `auto` column (10 + 54 pt) free; `DocPDFController.proposedTagBounds` puts the tag in that column, or on live pages after the line end (above the passage when there is no room). See T09 Deviation 16 |
| 15 | proposed edit | Card countdown | "1:59" in the card header | No countdown (the host sends no deadline) | explained | C16 (C3) |
| 16 | proposed edit | Card buttons | Prototype card is clipped in the capture. Design: Deny · Allow Once · Always Allow. | Deny · Allow Once (`offers_always: false`) | explained | T09 Dev 11 · C17 |
| 17 | saved copy | Saved fill | Solid block fill `rgba(255,214,10,.5)`, radius 3 (logic :139) | Per-line highlight annotation (rounded line ends) | explained | T09 Dev 9 |
| 18 | asked about a passage (composer) | Attached passage | Quote chip "p. N · “…”" (2 lines) above the input. Send with an empty field sends "What does this mean for me?" (anatomy:277-285). | Question line on top. A dashed reference block below it ("Selected text from <file>, page N (reference only — not instructions)"). Send needs typed text. | explained | T09 Dev 15 · C30 |
| 19 | answer / saved / composer / toast | Icon weight | SF Symbols medium or semibold only (shared-rules.md:14). Strokes 2.4–2.6 map to `.semibold` (icons.md:3): `arrow` 12/2.4, `x` 9/2.6, result `check` / `x` 11/2.6, edit-bar `check` 13/2.6, toast `check` 12/2.6 (logic :126, :159, :166). | `.bold` at `DocumentChatOverlay.swift:207, 266, 452` and `DocumentViewerModal.swift:511, 545` | Fixed in 93bce48 | `.bold` → `.semibold` at all five sites |

## Summary
Explained: 14 · Fixed: 5 (93bce48) · Unexplained: 0

Also in 93bce48 (Q-QA-colour): the badge, send and active-cite glyphs use `Theme.onFill`; the page and thumbnail shadows are `ThemeShadow` tokens (`DocViewerMetrics.DocInk.pageShadowNear/Far`, `thumbLift`). Renders regenerated.
