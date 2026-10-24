# T05 · Approval card (05 · 1b Header band and table)

| | |
|---|---|
| **Agent** | `approval` (`.claude/agents/approval.md`) |
| **Wave** | 1 |
| **Depends on** | T00, T01 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/Approval/*`<br>`ui/Tests/AIAgentUITests/Redesign/T05/*`<br>`ui/Tests/AIAgentUITests/ApprovalTests/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T05.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/ApprovalCard.*` |
| **Branch** | `redesign/05-approval-card` |

### Decision
> Surface 05 Approval cards: **1b Header band and table** (ApprovalCard.dc.html variant "b"): tinted risk band (icon, CAPS label, tool, countdown), verbatim block with line count, ruled table (Target, What happens, Undo/Can't undo tinted, Permission, Why, Asked by), 3 equal buttons. High → Touch ID inline. 2:00 auto-deny. Always Allow = exactly this action, editable in Settings.

### Spec
| | |
|---|---|
| **WHAT** | Inline in the timeline whenever an action needs you. Tinted header band (icon, CAPS risk, tool, countdown), the exact command or action verbatim with a line count, then a ruled table: Target, What happens, Undo / Can’t undo, Permission, Why, Asked by. |
| **BUTTONS** | Deny · Allow Once · Always Allow. Equal width. High risk: Allow Once shows Touch ID inline. |
| **TIMING** | Auto-denies after 2:00 and says so. In the last 20s the countdown turns the risk color. |
| **KEYS** | Esc = Deny. Return does nothing. |
| **REUSE** | bare mode is used inside Terminal re-run, Document viewer edits and Computer Use (floating beside the target). |
| **SWIFTUI** | ApprovalCard(request:) with Grid for the table; LAContext for Touch ID; Timer.publish for the countdown. |

### From the 05 Approval Cards exploration page (chosen 1b: Header band and table)
The safety moments, shown where they appear in the live log: as the node the run is waiting on. Each card states the exact action, its target and what follows, with Deny, Allow Once and Always Allow at equal weight. Risk shows as color, label and icon together: blue low, orange medium, red high. High risk adds the verbatim command with a line count, what can’t be undone, the permission it uses, the agent’s reason in its own words and the step that asked, and Allow needs Touch ID.

- Rules on every card. No default button; Return does nothing. Esc is Deny (hover a card and try it). No styling can collapse or hide a pending card.
- Two-minute limit. An unanswered card denies itself after 2:00 and says so. In the last 20 s the countdown turns the risk color. Use Fast Clock to watch it run out.
- Always Allow saves a rule for exactly this action: same command, folder or amount. Anything different asks again. Rules are listed and revocable in Settings › Tool Permissions. On high risk it still needs Touch ID.

- **Idea:** The risk level becomes a tinted band across the top: icon, label in caps, tool and a compact countdown. Below it, the facts sit in a ruled table, Why included, and the Can’t Undo row gets a faint tint. It reads like a form you check row by row, and the band identifies the level even at a glance from across the screen.
- **Motion:** The band’s countdown ticks with numeric text transitions. In the last 20 s its text takes the risk color; the band itself never flashes or pulses.Reduced Motion: plain text updates.
- **SwiftUI:** Band: an `HStack` on a tinted `Rectangle` clipped by the card’s `RoundedRectangle(12)`. Table: `Grid` with `Divider()` rows via `GridRow`. Countdown: `TimelineView(.periodic(from:by: 1))` reading the deadline sent by the host, which owns default-deny (display only, as the repo’s guard card does).

### Interface notes
Must expose `ApprovalCard(request:, style: .inline | .bare | .floating, onDecide:)`. `.bare` is consumed by Terminal re-run (T06), Document edits (T09), Computer Use (T07). Ship first in wave 1; other wave-2 agents may stub it until merged.

### Exact references (read all before coding)
- `reference/ApprovalCard.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/ApprovalCard.copy.md` — every string; use verbatim
- `reference/ApprovalCard.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/05 Approval Cards.dc.html` (variant 1b). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T05.md` written: what shipped, deviations from prototype (with reason), open questions.
