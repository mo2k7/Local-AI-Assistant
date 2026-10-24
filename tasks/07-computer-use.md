# T07 · Computer use (07 · 1b Bar with correction field)

| | |
|---|---|
| **Agent** | `computer-use` (`.claude/agents/computer-use.md`) |
| **Wave** | 2 |
| **Depends on** | T00, T01, T05 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/ComputerUse/Live/*`<br>`ui/Tests/AIAgentUITests/Redesign/T07/*`<br>`ui/Tests/AIAgentUITests/ComputerUseTests/* (view-level tests only)` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T07.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/ComputerUse.*` |
| **Branch** | `redesign/07-computer-use` |

### Decision
> Surface 07 Computer use: **1b Bar with correction field** (ComputerUse.dc.html variant "b"): bottom-center two-row bar (segmented progress strip, action + step, Pause/Take Over/Stop equal, always-visible correction field + hold fn). Agent cursor = blue ring + label (orange waiting, grey paused). Checklist card top-right with "You:" notes. Any owner input → instant pause + "You're in control" banner + Hand Back. Approval = ApprovalCard 1b floating beside target.

### Spec
| | |
|---|---|
| **WHAT** | Overlay while the agent uses another app. Bottom-center two-row bar: segmented progress strip, current action + step, Pause · Take Over · Stop, and an always-visible correction field (hold fn to talk). |
| **CURSOR** | The agent’s cursor is a blue ring with a label. Orange while waiting on you, grey when paused. |
| **CHECKLIST** | Card top-right lists steps; your corrections appear as “You:” notes. |
| **TAKEOVER** | Any key or mouse move from you pauses instantly, shows “You’re in control” and a Hand Back button. |
| **APPROVAL** | Approval card 1b floats beside the target element. |
| **SWIFTUI** | Borderless NSPanel at .screenSaver level, ignoresMouseEvents except the bar; CGEventTap watches for user input. |

### From the 07 Computer Use exploration page (chosen 1b: Bar with correction field)
The agent fills the October sheet in Numbers from six receipts, checks the total, then asks before emailing it to Sam. Its cursor is a blue ring with a label, never an arrow, so it can’t be confused with yours. A control bar at the bottom center shows the current action and holds Pause, Take Over and Stop. The task checklist is a small card at the top right. The approval card (1b, medium risk) floats beside it, joined to the exact Send button it would click.

- You always win. Move the mouse over an app window, click the desktop or press a key while hovering, and the agent stops mid-action. A banner says you’re in control; nothing moves until you press Hand Back.
- Corrections. Type into the bar (✎ in 1a and 1c, always open in 1b). Your words appear under the step they apply to in the checklist. Try “Uniqlo is a gift” while it types row 4.
- Calm by default. Neutral glass, one blue accent, orange only while it waits for you, grey while paused. ⌘⌥Esc stops everything from anywhere.

- **Idea:** A two-row bar: a segmented progress strip along the top, the action and controls in the middle, and a correction field that is always there (“Tell the agent what to change…”, or hold fn to talk). Steering is one click away, never hidden. It’s the most direct version of “you can always step in”.
- **Motion:** Progress segments fill as steps finish and turn orange while waiting. Sending a correction clears the field, shows a confirmation for 2 s, and adds a “You:” line under the step in the checklist.Reduced Motion: unchanged; the field doesn’t animate.
- **SwiftUI:** The field is a `TextField` whose submit sends a `steer` message (SteerInputView today). Push-to-talk reuses the TalkButton gesture plus the fn key monitor. The bar must take key focus only when the field is clicked, so keystrokes elsewhere still count as owner input.

### Interface notes
Evolve the existing files (ControlBarView.swift, GuardCardView.swift, AgentCursorView.swift, TaskPanelView.swift); keep their public names.

### Exact references (read all before coding)
- `reference/ComputerUse.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/ComputerUse.copy.md` — every string; use verbatim
- `reference/ComputerUse.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/07 Computer Use.dc.html` (variant 1b). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T07.md` written: what shipped, deviations from prototype (with reason), open questions.
