# 06 Terminal Panel · visual diff (T13-QA)

Variant: 1b "Command list and output" · Task: T06 · Anatomy: reference/TerminalPanel.anatomy.md · Copy: reference/TerminalPanel.copy.md

## How this was compared

- **Prototype:** headless Chrome at 1x, clipped to `[id="1b"]`, with the state set from the SHOW switcher. The desk background and the captions are scenery.
  - `proto-start` was captured with the demo clock already running, so it shows the first command at 0.8 s. It is paired with the app's true start (no commands yet).
- **App:** `TerminalPanelRenderTests` at scale 1 (1148×768 = the 1100×720 panel plus padding), through `TerminalPanelContent` with the static scroll stand-in.
  - Sizes were confirmed in `ui/AIAgentUI/Views/Shell/{TerminalPanelView,TerminalCommandBlock,TerminalPanelModel}.swift` (`TerminalPanelMetrics`).
- **Not counted as differences:**
  - Fixture clock times (16:01 vs 09:58 / "Mon 14:03").
  - 0.5 pt hairlines that don't resolve at 1x (they are present in code).
  - The empty exact-action box in the hosted card (T05 Deviation 13).
  - Lucide vs SF Symbol glyphs.
- **Checked only against text:**
  - The toasts, Open in Terminal help and behaviour (C23), and Re-run (C8), against the status file and code.
  - `app-pickedOlder` (Follow Live Command, `anatomy.md:123-130`) and the dark approval/done renders have no prototype partner.
- **Security rulings checked in code:**
  - C8: Re-run is disabled, with `STUB(T06)`.
  - C19: one decision path, `ApprovalCardHost(style: .bare)`.
  - C23: `openApplication(at:)` only, `cd -- '…'` copied, probe on click only.
  - C24: the Denied filter counts refused runs only.

## State pairs
| Prototype | App render | Notes |
|---|---|---|
| proto-start.png | app-start.png | The prototype clock had already started the first command; the app is at "no commands yet". Copy matches `copy.md:146`, `:157-158`. #5, #21. |
| proto-streaming.png | app-streaming.png | #5, #7, #8, #9. |
| proto-needs-approval.png | app-approval.png | Card max width 540, inset 0/12/12/40. #7, #15, #16. |
| proto-rebuilding.png | app-rebuilding.png | #7, #9. |
| proto-done.png | app-done.png | #7, #8, #10, #14. |
| proto-stopped.png | app-stopped.png | #12, #13. |
| proto-denied.png | — | No partner: a denied card never becomes a row. #18. |
| proto-failed-filter.png | app-failedFilter.png | #17. |
| proto-search-failed.png | app-searchFailed.png | "5 matches in 2 commands" and the clear button match. #17. |
| proto-streaming-dark.png | app-streaming-dark.png | Dark tokens match. |
| — | app-pickedOlder.png, app-approval-dark.png, app-done-dark.png | Compared against the anatomy only. |
| proto-default.png | — | Older full-page capture. |

## Differences
| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | all | Window chrome (traffic lights, 1100×720, radius 12, glass) | `anatomy.md:11-23` | The panel fills its tab | explained | T06 Deviation 1 |
| 2 | all | Timeline \| Terminal tabs in the header | `anatomy.md:36-44` | Not in the renders (`tabs` slot nil); `TerminalWindowTabs` ships for T13 | explained | requests/T06.md §1 |
| 3 | all | Footer shell | "zsh · ~/Code/ledger" (`anatomy.md:327`) | "bash" / "bash · ~/Code/ledger" | explained | T06 Deviation 3 |
| 4 | all | Footer "Allowed folders …" and "Network asks first" | `anatomy.md:329-331` | Absent | explained | T06 Deviation 4 (R10) |
| 5 | start, streaming | Header subtitle folder | "Direct · ~/Code/ledger · …" (`copy.md:164`) | "Direct · …" with no folder until a run has finished (`TerminalPanelView.swift:225-231`) | explained | T06 Deviations 3/5; requests/T06.md §7 |
| 6 | — | (number unused) | | | | |
| 7 | block states | Meta line | "~/Code/ledger · Step 1 · Reproduce the failures · 09:58:10" (`logic.md:235`) | "16:01:44" (running) / "~/Code/ledger · 16:01:45" | explained | T06 Deviation 5 (R7, requests §7) |
| 8 | streaming, rebuilding, done, stopped | Output line colours | Only `+` / `!` lines are coloured (`copy.md:22`, `:42`, `:55`) | Success-looking lines are also green ("Build complete! …", "Executed 55 tests, with 0 failures …") | explained | T06 Deviation 9 (`TerminalLineTone`) |
| 9 | every right-pane state | Detail top gap | `mainPad` 14 (`logic.md:316`, `anatomy.md:133`) | 24: padding 14 + 10 `LazyVStack` spacing after the zero-height top anchor (`TerminalPanelView.swift:384-385`, `:398`) | Fixed in 93bce48 | `LazyVStack(spacing: 0)`; the block starts 14 pt below the filter bar |
| 10 | done, stopped, filter, search | Re-run… | Enabled (`anatomy.md:252`) | Disabled, with help text | explained | T06 Deviation 13; C8 (R8) |
| 11 | ended blocks | Open button help | "Open in Terminal.app at this folder" (`anatomy.md:255`) | "Open Terminal and copy a cd command … Entering a folder can run files the agent left there." | explained | T06 Deviation 14; C23 |
| 12 | stopped | Note row | "Stopped by you after 2.9s. Nothing after it ran." (`copy.md:114`) | Absent | explained | T06 Deviation 8 |
| 13 | stopped | Header status and This Task note | "Stopped by you", grey dot (`copy.md:141`, `logic.md:259`) | "Done · 1 command · 3.4s", green success dot (`TerminalPanelModel.swift:614-617`) | Fixed in 93bce48 | `headerStatus`: last run stopped → "Stopped", idle dot (header and This Task note); test `aStoppedTaskReadsStoppedWithTheIdleDot` |
| 14 | done | Header span | "Done · 5 commands · 20.4s" (`copy.md:145`) | "… · 6.0s" (computed span; the fixture runs share one clock) | explained | T06 Deviation 16 |
| 15 | needs-approval | Bare card timer / deny notice | Band countdown "1:58" (`ApprovalCard.anatomy.md:51-53`) | No countdown, and no "Denies itself if you don’t answer" anywhere on the bare card (that text lives only in the inline headline, `ApprovalCard.swift:546`) | Explained (not T06's code) | The band text lives in T05's `ApprovalCard.swift`; routed as Q-05-3 to the T05 lane. T06 hosts the shared card unchanged (C19) |
| 16 | needs-approval | Card block label | "Command · runs in ~/Code/ledger" | "Exact action" | explained | T05 Deviation 7 |
| 17 | failed-filter, search | Default selection | The last task command stays open, unselected ("swift test", exit 0) | The last command the list still shows ("swift test --filter …", exit 1), selected | explained | T06 Deviation 12 |
| 18 | denied | Denied row, gate notes and header "Stopped · rm -rf build/ was denied" | `copy.md:59`, `:108`, `:131`, `:142` | Not shipped; the Denied chip counts refused runs only | explained | C24; T06 Deviation 6 |
| 21 | start | Earlier toggle | "Earlier · 11 commands" | Hidden (no earlier runs in the fixture) | explained | T06 Deviation 15 |

Checked and matching:
- Layout: header 52, filter bar 38, sidebar 296, footer 28, search field 220×28 radius 7.
- Chips: 24 high, padding 8/9, 600 12, count 500 11 mono, on state blue 12% / 40% ring; zero-count chips hidden.
- Side rows: padding 7/8, radius 7, selection at 13% blue; section 600 10 (+0.5); Earlier toggle 30 high.
- Block: radius 10; head padding 9/12/9/10; command 500 13 mono; meta 400 11.5; pill 600 10.5 with 4/7 padding.
- Duration: 400 11 mono, min width 38.
- Stop: 24 high, padding 0/9, radius 6, 600 11.5, ⌃C. Actions: 24 pt, 500 11.5.
- Output: padding 8/12/10/40, fg-1 3%, 400 12 mono.
- Status edges and pill tints follow `logic.md:225-230`.
- Follow Live: 28 high with a purple dot. Copy strings match `copy.md`.

## Notes
- `handoff/status/T06.md` lines 24 and 76 described a "Paste it in Terminal." toast for "nothing found". The code always shows the "Careful: …" warning. Status file corrected in fix lane C (93bce48 follow-up docs commit).
- The fix for #15 lives in T05's file (`ApprovalCard.swift` band timer).

## Summary
Explained: 16 · Fixed: 2 (93bce48) · Unexplained: 0

Also in 93bce48: `TerminalOpenInTerminalTests.aSlowProbeTimesOutToTheGenericWarning` (flaky under full-suite load, 3.2 s against 0.35 s) now uses a gated probe that cannot answer until the test lets it go, so `.notChecked` with the gate still shut proves the limit decided; the wall limit is only a 15 s backstop under the probe's 30 s fail-safe. Status-dot and chip icons are `.semibold` (shared rule 10). Renders regenerated.
