# T04 · Plan review (04 · 1b Folders, list and inspector)

| | |
|---|---|
| **Agent** | `plan-review` (`.claude/agents/plan-review.md`) |
| **Wave** | 2 |
| **Depends on** | T00, T01, T05 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/PlanReview/*`<br>`ui/Tests/AIAgentUITests/Redesign/T04/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T04.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/PlanReview.*` |
| **Branch** | `redesign/04-plan-review` |

### Decision
> Surface 04 Plan review: **1b Folders, list and inspector** (PlanReview.dc.html variant "b"): full window, NavigationSplitView-style; sidebar destinations (drop targets, tri checkbox), two-line change list, inspector (preview, name, folder, before/after, why). List/Tree toggle; Trash included → high risk + Touch ID; Cancel/Approve equal; revise in words with undo.

### Spec
| | |
|---|---|
| **WHAT** | Full window for plans with many changes. Sidebar of destination folders (drop targets, tri-state checkbox), two-line change list in the middle, inspector on the right with preview, name, folder, before/after and why. |
| **SCALE** | Built for 200+ changes: List / Tree toggle, filter, select range, drag rows between destinations. |
| **RISK** | If the plan includes Trash it’s high risk: band turns red and Approve needs Touch ID. |
| **REVISE** | Type a change in words (“keep the PDFs in Downloads”); the agent revises the plan in place, with Undo for the revision. |
| **BUTTONS** | Cancel and Approve equal weight, bottom right. |
| **SWIFTUI** | NavigationSplitView(sidebar:content:detail:); rows are Transferable for drag; checkboxes use Toggle(.checkbox) with mixed state. |

### From the 04 Plan Review exploration page (chosen 1b: Folders, list and inspector)
In Plan mode, once the agent has a proposal, the panel opens the full window to review it. The example is a real-sized plan: tidying ~/Documents/School into Fall 2026 course folders, with 202 moves, renames, copies and items sent to Trash. Every option has a List and a Tree view, checkboxes per change and per folder, inline rename, a folder picker on each change, drag between folders, and a field to tell the agent what to change.

- Risk follows your selection. With Trash items included the plan is high risk and Approve needs Touch ID. Exclude them, or ask the agent not to trash anything, and it drops to medium with a single click.
- Equal weight. Cancel Plan and Approve are the same size and style. Return never approves; in the list ⏎ renames, like Finder. Space includes or excludes.
- Revise in words. Click the field at the bottom for two suggestions the prototype understands. The agent marks what it changed, and you can undo the revision.

- **Idea:** A Mail-style three-pane window. The sidebar lists destination folders with a checkbox and an included count; drag changes onto them. The middle is a dense two-line list (new name, then where it came from). The inspector shows the selected change in full: preview, name, folder, the exact before and after paths, and why the agent proposed it.
- **Motion:** The inspector swaps instantly on selection, so arrowing feels immediate. A sidebar folder highlights with a 2 pt inset ring while a drag hovers it. Filter chips crossfade the list over 150 ms.Reduced Motion: no crossfade.
- **SwiftUI:** `NavigationSplitView` (sidebar · content · detail) gives the native three-pane layout and resizing. Sidebar rows: `.dropDestination`. Content: `List(selection:)` with `.draggable` rows. Detail: a `Form` with `TextField`, a folder `Picker` and `QuickLookPreview`. The “why” string comes from the plan’s per-change rationale.


### Exact references (read all before coding)
- `reference/PlanReview.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/PlanReview.copy.md` — every string; use verbatim
- `reference/PlanReview.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/04 Plan Review.dc.html` (variant 1b). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T04.md` written: what shipped, deviations from prototype (with reason), open questions.
