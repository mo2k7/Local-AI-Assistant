# T03 · Command palette (03 · 1b Preview beside the panel)

| | |
|---|---|
| **Agent** | `palette` (`.claude/agents/palette.md`) |
| **Wave** | 2 |
| **Depends on** | T00, T01, T02 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/Palette/*`<br>`ui/Tests/AIAgentUITests/Redesign/T03/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T03.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/Palette.*` |
| **Branch** | `redesign/03-palette` |

### Decision
> Surface 03 Palette: **1b Preview beside the panel** (Palette.dc.html variant "b"): full-width list in panel, preview as a separate card on the panel's side (flips with snapped edge). Grouped results, sentence → Ask the Agent on top (correction while running), drill-in sub-lists with back chip.

### Spec
| | |
|---|---|
| **WHAT** | ⌘K inside the panel. The full-width list stays in the panel; the preview of the selected item opens as a separate card beside it, on whichever side has room (it flips with the snapped edge). |
| **GROUPS** | Current Task, Actions, Pinned, For What’s on Screen, Settings, Tools, Recent Tasks, Recent Files. Typing a sentence puts “Ask the Agent” on top; while a task runs that becomes a correction. |
| **DRILL-IN** | Items like Model or Thinking Level open a sub-list with a back chip. ⌫ on empty query goes back. |
| **KEYS** | ↑↓ select · ⏎ run · ⌘⏎ run in background · → drill in · Esc close. |
| **MOTION** | Palette fades and drops 6pt (200ms). The preview card slides 8pt from the panel edge (250ms). Selection moves instantly; no animation on arrow keys. |
| **SWIFTUI** | Overlay in MainPanelView; preview is a child NSPanel positioned from the panel frame and NSScreen.visibleFrame. |

### From the 03 Command Palette exploration page (chosen 1b: Preview beside the panel)
⌘K opens over the live log panel. Before you type it shows what's on screen, pinned commands, recent tasks and recent files, plus Stop and Pause while a task runs. Typing searches every action, tool and setting, grouped by type. Typing a sentence puts Ask the Agent at the top. A preview on the right describes the selected item before you act. The three options differ in where that preview fits next to a 420 pt panel.

- Keyboard. Hover a panel and press ⌘K (or Ctrl+K) to open or close it. ↑↓ moves, ⏎ runs, ⌘⏎ runs the second action, Esc goes back a level, then clears the search, then closes.
- Depth. Mode, Model, Thinking Level and Appearance open a sub-list in place with a back chip. Everything else is one step away.
- Honest previews. Tasks show their real steps and what wasn't verified. Stop says what has changed so far. Tools show what they ask for before acting.

- **Idea:** The list stays inside the panel at full width, with subtitles, shortcuts and status chips. The preview is its own floating card attached to the panel’s side. When the panel is snapped to the right edge of the screen the card flips to the left. The panel keeps its size and the list never gets cramped.
- **Motion:** List and card open together; the card slides 6 pt from the panel’s edge over 180 ms. If the panel sits flush against the screen edge, the card appears on the other side with the same motion mirrored.Reduced Motion: both fade in.
- **SwiftUI:** List: a SwiftUI overlay inside the panel’s root `ZStack`. Preview: a second child `NSPanel` positioned from the parent frame, using the existing `EdgeSnapping.swift` snapped-edge state to choose the side. The selection lives in one `@Observable PaletteModel` shared by both windows.


### Exact references (read all before coding)
- `reference/Palette.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/Palette.copy.md` — every string; use verbatim
- `reference/Palette.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/03 Command Palette.dc.html` (variant 1b). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T03.md` written: what shipped, deviations from prototype (with reason), open questions.
