# T09 · Document viewer (09 · 1a Page links)

| | |
|---|---|
| **Agent** | `documents` (`.claude/agents/documents.md`) |
| **Wave** | 2 |
| **Depends on** | T00, T01, T05 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/DocumentViewer/*`<br>`ui/Tests/AIAgentUITests/Redesign/T09/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T09.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/DocViewer.*` |
| **Branch** | `redesign/09-document-viewer` |

### Decision
> Surface 09 Document viewer: **1a Page links** (DocViewer.dc.html variant "a"): full window, page thumbnails left, PDF center, chat right; answers carry page links that scroll + highlight the passage. Chat reads only this file, says which pages it read, says when the answer isn't there. Select text → Ask About This. Proposed edits dashed + marked Proposed; Allow saves a copy next to the original, Deny discards.

### Spec
| | |
|---|---|
| **WHAT** | Full window: page thumbnails left, PDF center, chat right. Answers carry page links; clicking one scrolls to the passage and highlights it. |
| **SCOPE** | Chat reads only this file, says which pages it read, and says when the answer isn’t in the document. |
| **SELECT** | Select text → Ask About This, or Make a Note. |
| **EDITS** | Proposed edits show dashed and marked Proposed. Allow saves a copy next to the original; Deny discards. Original is never changed. |
| **MOTION** | Link click: smooth scroll, then the passage flashes a blue ring (300ms) and keeps a soft highlight. |
| **SWIFTUI** | PDFView (PDFKit) in NSViewRepresentable; PDFSelection for passages; highlights as PDFAnnotation(.highlight). |

### From the 09 Document Viewer exploration page (chosen 1a: Page links)
A full window with the PDF on the left and a chat about it on the right. The example is the six-page PHYS 210 syllabus. Every answer says which pages it read and links each claim to its page; clicking a link scrolls there and highlights the passage. Select any text to ask about it or save it as a note. The agent can propose changes, here highlighting the graded deadlines, but they go into a copy and need your approval through the 1b card (low risk).

- Try it. Click a suggested question, then a page link in the answer. Select a sentence on page 5 and choose Ask About This. Ask it to highlight the deadlines, compare Before and After, then allow or deny.
- Scoped and honest. The chat reads only this file, says which pages it read, and says so when the answer isn’t in the document instead of guessing.
- Edits never touch the original. Proposed changes show dashed and marked Proposed on the page. Allowing saves a copy next to the original; Deny discards them.

- **Idea:** Closest to Preview: page thumbnails on the left, the pages in the middle, the chat on the right. Answers carry small page links inline (p. 4) right after the claim they support. Click one and the page scrolls there and the passage gets a blue outline. The thumbnails also show where the proposed highlights are.
- **Motion:** Clicking a page link scrolls the PDF smoothly to the passage and flashes a 2 pt blue ring that settles over 600 ms. Answers stream in after a short Reading pages… line. Proposed highlights appear dashed and become solid once saved.Reduced Motion: instant scroll, no flash; answers appear whole.
- **SwiftUI:** `PDFView` (PDFKit) in an `NSViewRepresentable` with `PDFThumbnailView` beside it. A link holds a `PDFSelection` from the host’s page and character range; tapping calls `go(to:)` and sets `highlightedSelections`. Proposed edits are `PDFAnnotation`s on an in-memory copy, written with `write(to:)` only after approval.


### Exact references (read all before coding)
- `reference/DocViewer.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/DocViewer.copy.md` — every string; use verbatim
- `reference/DocViewer.logic.md` — props, state, timings, full behaviour source
- `design/components/doc-data.js` — exact sample content for previews
- Prototype to run: `design/components/09 Document Viewer.dc.html` (variant 1a). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T09.md` written: what shipped, deviations from prototype (with reason), open questions.
