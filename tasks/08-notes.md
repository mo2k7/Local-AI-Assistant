# T08 · Notes drawer (08 · 1b List and reader side by side)

| | |
|---|---|
| **Agent** | `notes` (`.claude/agents/notes.md`) |
| **Wave** | 2 |
| **Depends on** | T00, T01, T02 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/Notes/*`<br>`ui/AIAgentUI/Views/NotesPanelView.swift`<br>`ui/AIAgentUI/Views/Components/FlashcardView.swift`<br>`ui/AIAgentUI/Views/Components/NoteMarkdownRenderer.swift`<br>`ui/AIAgentUI/Window/NotesPanelController.swift`<br>`ui/AIAgentUI/Window/NotesPanelController+Stub.swift`<br>`ui/Tests/AIAgentUITests/Redesign/T08/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T08.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/NotesPanel.*` |
| **Branch** | `redesign/08-notes` |

### Decision
> Surface 08 Notes: **1b List and reader side by side** (NotesPanel.dc.html variant "b", data in notes-data.js): 600pt drawer sliding out of the floating panel's side; 228pt list (Pinned + groups by course/project, tag chips, search, drag reorder/regroup) + reader (type chip, Pin, Ask, tags, From: task link, 8 block types incl. flashcards Flip + Quiz).

### Spec
| | |
|---|---|
| **WHAT** | 600pt drawer that slides out of the floating panel’s side. 228pt list (Pinned, then groups by course or project, tag chips, search, drag to reorder or regroup) beside a reader. |
| **READER** | Type chip, Pin, Ask, tags, “From:” link back to the task. 8 block types including flashcards with Flip and Quiz. |
| **DATA** | Sample content in notes-data.js. |
| **MOTION** | Drawer slides from the panel edge (300ms smooth). Flashcards flip on Y (300ms); reduced motion cross-fades. |
| **SWIFTUI** | Child NSPanel attached to the main panel; NavigationSplitView(.balanced) inside; notes stored in SwiftData. |

### From the 08 Notes Panel exploration page (chosen 1b: List and reader side by side)
Notes slide out of the floating panel’s side (⌘⌥N, or the tab on the panel’s edge). All eight types the agent makes are fully designed: summary, key points, study guide, comparison table, timeline, formula sheet, flashcards and cheat sheet. Notes are grouped by course or project with Pinned on top, filtered by tag, reordered by dragging, and every note links back to the task that made it.

- Flashcards, both ways. Flip mode: click or Space flips, ← → move, Shuffle. Quiz mode: reveal, then Missed It (1) or Got It (2) at equal weight; the score screen offers a second pass on the ones you missed.
- Organizing. Drag a note onto another to move it before it, into that group or into Pinned. Pin and Ask sit on every note. The From link opens the receipt of the task that wrote it.
- Readable formats. Formulas and commands are set in SF Mono and selectable. Timelines mark what’s past, what’s next and the key dates. Tables keep a header row and a strong first column.

- **Idea:** A wider 600 pt drawer with the list on the left and the open note on the right, always both. Best for studying, when you jump between the guide, the formula sheet and the flashcards. More tags fit in the filter row. It takes more screen, so it suits the full window or a large display.
- **Motion:** Same slide-out as 1a. Switching notes swaps the reader instantly and resets its scroll; the list selection moves with no animation, as in Mail.Reduced Motion: unchanged apart from the drawer fade.
- **SwiftUI:** `NavigationSplitView(columnVisibility:)` with a fixed 228 pt sidebar inside the drawer window. Reorder via `.onMove` in the sidebar `List`; drop onto a `Section` header changes the group. Reader blocks are one `enum NoteBlock` rendered by a `switch`.


### Exact references (read all before coding)
- `reference/NotesPanel.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/NotesPanel.copy.md` — every string; use verbatim
- `reference/NotesPanel.logic.md` — props, state, timings, full behaviour source
- `design/components/notes-data.js` — exact sample content for previews
- Prototype to run: `design/components/08 Notes Panel.dc.html` (variant 1b). Only the chosen variant is in scope; ignore the others in the same file.

### Acceptance
- Every element in the anatomy for the chosen variant exists with the same size, spacing, radius, font size/weight and color token (±0.5 pt).
- Every state reachable in the prototype (use its demo switcher) is reachable in a SwiftUI Preview with fixture data, in light and dark.
- All motion per spec; Reduce Motion replaces it with 150 ms fades.
- All copy matches `copy.md` exactly.
- Shared rules in `foundations/shared-rules.md` hold (equal buttons, Esc = Deny, risk = color + label + icon, etc.).
- VoiceOver: each row/node/card is one element with a full label.

### Done when
1. Builds with zero warnings on the repo's current Xcode/Swift version.
2. Previews and tests above pass.
3. `handoff/status/T08.md` written: what shipped, deviations from prototype (with reason), open questions.
