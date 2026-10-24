# T10 · Task receipt (10 · 1b One sentence, details in tabs)

| | |
|---|---|
| **Agent** | `receipt` (`.claude/agents/receipt.md`) |
| **Wave** | 1 |
| **Depends on** | T00, T01 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/Receipt/*`<br>`ui/AIAgentUI/Views/History/*`<br>`ui/Tests/AIAgentUITests/Redesign/T10/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T10.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/Receipt.*` |
| **Branch** | `redesign/10-receipt` |

### Decision
> Surface 10 Task receipt: **1b One sentence, details in tabs** (Receipt.dc.html variant "b"): same receipt in 3 places (end of timeline in panel with Show Details, notification card, window with Task History sidebar). Journal-built sentence (not model-written), problems first with way forward (Retry / Resume / Run Again), tabs Changes / Commands / Approvals / Created / Usage. Undo per file, per folder, Undo All (confirm); no expiry while file is where task left it, else "Can't undo". 5 outcomes: Succeeded, Partly Succeeded, Failed, Stopped by You, Undone. Share and Export menu. Notification hides after 8s if all OK, stays if problems.

### Spec
| | |
|---|---|
| **WHAT** | Shown when a task ends, in three places: at the end of the timeline (with Show Details), as a notification when the panel is hidden, and in a window with Task History beside it. |
| **SENTENCE** | One sentence built from the journal’s counts, not written by the model. Problems come right after it, each with a way forward: Retry, Resume, Run Again. |
| **TABS** | Changes · Commands · Approvals · Created · Usage (model, tokens, time, steps, mode). |
| **UNDO** | Per file, per folder, Undo All with confirm. No expiry while the file is still where the task left it; otherwise “Can’t undo” and why. |
| **OUTCOMES** | Succeeded · Partly Succeeded · Failed · Stopped by You · Undone. Band tint and icon follow the outcome. |
| **NOTIFY** | Hides after 8s if everything succeeded; stays until dismissed if there are problems. |
| **SWIFTUI** | ReceiptView(task:) with Picker(.segmented); journal of FileOperation(source, dest, inode, mtime); UNUserNotificationCenter for the card. |

### From the 10 Task Receipt exploration page (chosen 1b: One sentence, details in tabs)
What you get when a task ends. The same receipt shows up in three places: at the end of the timeline in the panel, as a notification when the panel is hidden, and in its own window with the Task History list beside it. It lists every change with Undo, the commands that ran, the approvals you gave or denied, problems and skipped steps, anything created, and the model, tokens and time. The example is “Tidy Downloads”, 48 files across 6 steps.

- Try it. Switch the outcome and place below. Undo one file, a whole folder, or Undo All. In the panel, use Show Details or the window button. Share and Export copies or saves the receipt.
- Undo has no time limit. It stays available while each file is still where the task left it. If you’ve moved a file since, its row says so and Undo All skips it.
- Problems come first. Skipped files, denied approvals, failures and stops sit above the details with a way forward: Retry, Resume, or Run Again.

- **Idea:** Leads with one sentence that says what happened. It’s built from the journal’s counts, not written by the model, so it can’t overstate the result. Details sit behind tabs (Changes, Commands, Approvals, Created, Usage), which keeps the panel card short.
- **Motion:** Tabs switch with a 150ms cross-fade and the selection moves with `.snappy`. When you undo, the sentence rewrites in place and the band tint cross-fades (300ms).
- **SwiftUI:** `Picker(.segmented)` for tabs inside the card; in the window it moves into the toolbar. The sentence comes from a `ReceiptSummary` formatter that reads only journal counts and uses `ListFormatter` for the joins.

### Interface notes
Three placements share one `ReceiptView(receipt:, placement: .timelineEnd | .notification | .window)`. Window placement includes the Task History sidebar (250pt).

### Exact references (read all before coding)
- `reference/Receipt.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/Receipt.copy.md` — every string; use verbatim
- `reference/Receipt.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/10 Task Receipt.dc.html` (variant 1b). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T10.md` written: what shipped, deviations from prototype (with reason), open questions.
