# T06 · Terminal (06 · 1b Command list and output)

| | |
|---|---|
| **Agent** | `terminal` (`.claude/agents/terminal.md`) |
| **Wave** | 2 |
| **Depends on** | T00, T01, T05 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/Shell/*`<br>`ui/Tests/AIAgentUITests/Redesign/T06/*`<br>`ui/Tests/AIAgentUITests/ShellTests/* (view-level tests only)` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T06.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/TerminalPanel.*` |
| **Branch** | `redesign/06-terminal` |

### Decision
> Surface 06 Terminal: **1b Command list and output** (TerminalPanel.dc.html variant "b"): Terminal tab beside Timeline in full window; left list (This Task in order, Earlier collapsed), right pane = selected command block, follows live (Follow Live button when off). Filters Succeeded/Failed/Denied/Stopped, search with highlight, Copy / Re-run (asks again via ApprovalCard bare) / Open in Terminal. Gate shows ApprovalCard 1b inline.

### Spec
| | |
|---|---|
| **WHAT** | Terminal tab beside Timeline in the full window. Left: commands for This Task in order, Earlier collapsed. Right: the selected command block with live output. |
| **FOLLOW** | Follows the running command by default. Scrolling up turns it off and shows Follow Live. |
| **FILTERS** | Succeeded · Failed · Denied · Stopped; search with highlights. |
| **ACTIONS** | Copy · Re-run (asks again through the bare approval card) · Open in Terminal. |
| **MOTION** | Output streams without animation; the running row’s dot breathes; Follow Live slides up 150ms. |
| **SWIFTUI** | HSplitView; output is a TextEditor-backed NSTextView with ANSI styling, monospaced 11.5. |

### From the 06 Terminal Panel exploration page (chosen 1b: Command list and output)
A Terminal tab next to the Timeline in the full window. It shows every command the agent runs, live: the command, streaming output, exit status and duration, with Stop. In the example the agent fixes two failing tests: it reproduces them, asks to delete a stale build folder (high risk, so the 1b approval card appears inline with Touch ID), rebuilds and runs the full suite. Earlier commands are collapsed by default.

- History tools. Filter by result (Succeeded, Failed, Denied, Stopped), search commands and output with highlighted matches, Copy, Re-run and Open in Terminal on every finished command.
- Re-run asks again. Even a read-only command gets a fresh approval card at its own risk level. Running and waiting commands are never hidden by a filter.
- Matches the panel. Same materials and colors as the rest of the app in light and dark. Errors use the danger color; success lines use green; everything else is the label color.

- **Idea:** Mail-style split. The left list shows this task’s commands in order, then Earlier collapsed, each with its result, duration and time. The right pane shows the selected command in full. It follows the live command automatically; pick an older one and a Follow Live Command button appears. Best for jumping between long outputs.
- **Motion:** Selection swaps the right pane instantly. The live row’s spinner becomes its result icon when it finishes. The sidebar never reorders while you look at it; new commands append at the end of This Task.Reduced Motion: unchanged; there is little motion here.
- **SwiftUI:** `NavigationSplitView` inside the Terminal tab, or an `HSplitView` if it sits inside the full window’s own split. `List(selection:)` with a `nil` selection meaning “follow live”. Detail: the same `CommandBlock` as 1a, so both layouts share one component.


### Exact references (read all before coding)
- `reference/TerminalPanel.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/TerminalPanel.copy.md` — every string; use verbatim
- `reference/TerminalPanel.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/06 Terminal Panel.dc.html` (variant 1b). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T06.md` written: what shipped, deviations from prototype (with reason), open questions.
