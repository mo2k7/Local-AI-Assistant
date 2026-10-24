# 05 Approval Cards · visual diff (T13-QA)

Variant: 1b "Header band and table" · Task: T05 · Anatomy: reference/ApprovalCard.anatomy.md · Copy: reference/ApprovalCard.copy.md (logic: reference/ApprovalCard.logic.md)

## How this was compared

- **Prototype:** headless Chrome at 1x, clipped to `[id="1b"]`, with the state set from the page's STATE switcher.
  - Each capture shows the low (mkdir), medium (move) and high (rm, or trash in `proto-trash-waiting`) columns side by side.
  - The high column was paired with the `rm` renders and the low/medium columns with the mkdir/move renders.
  - The IDEA / MOTION / SWIFTUI captions and the grey frames are demo scenery and were ignored.
- **App:** `ApprovalCardRenderTests.swift` renders through `ApprovalCardChrome`.
  - These renders are at **scale 2**, not 1 (`renderer.scale = 2`, `ui/Tests/AIAgentUITests/Redesign/T05/ApprovalCardRenderTests.swift:20`). They are 888 px wide for the 396 pt root, so every size was halved.
  - Sizes I suspected were confirmed in `ui/AIAgentUI/Views/Approval/ApprovalCard.swift` and `Views/Components/Redesign/{EqualButtonRow,TouchIDGate}.swift`.
- **Not counted as differences:**
  - The empty exact-action box (an `ImageRenderer` limit; T05 Deviation 13).
  - Lucide vs SF Symbol glyph shapes.
  - Timer values (fixture 1:55 vs demo 1:59).
- **Checked only against text:**
  - The Return flash and the keyboard rules (C19).
  - The `.floating` style, which has no prototype capture (`buy` / floating are not in the 1b demo captures).
- **Security rulings, all respected in code:**
  - C1: `needsOwnerAuth = requiresOwnerAuth || risk == .high` (`ApprovalCard.swift:177`, `ApprovalCardModel.swift:297`).
  - C3/C16: the countdown is display only; `.timedOut` comes only from `hostResolved` / `resolution`.
  - C17: Always Allow only when `offersAlways` (`ApprovalCard.swift:250`, `ApprovalCardModel.swift:347`).
  - C19: `buttonsFocusable == false` (`ApprovalCardModel.swift:305`). `EqualButtonRow` has no default button, and Esc is bound only to deny.

## State pairs
| Prototype | App render | Notes |
|---|---|---|
| proto-high-waiting.png (high col.) | app-rm-waiting-inline.png | Matches apart from #1 and #3. |
| proto-low-mkdir-waiting.png (low col.) | app-mkdir-waiting-inline.png | Matches apart from #6. |
| proto-medium-move-waiting.png (medium col.) | app-move-waiting-inline.png | Matches apart from #6. |
| proto-high-touch-id.png | app-rm-touchID-inline.png | #7, #8. |
| proto-high-last-20-s.png | app-rm-last20-inline.png | Risk-ink timer at ≤ 20 s and the urgent footer match (0:16 / 17s in both). |
| proto-high-allowed-once.png | app-rm-once-inline.png | #9. |
| proto-high-always-allowed.png | app-rm-always-inline.png | #9, #10. |
| proto-high-denied.png | app-rm-denied-inline.png | #9. |
| proto-high-timed-out.png | app-rm-timedOut-inline.png | #9, #11–#13. |
| proto-trash-waiting.png (high col.) | app-trash-waiting-bare.png | The app shows the `.bare` style. 19 lines and the "Scroll to read all 19 lines…" note match. #2. |
| proto-waiting-dark.png | app-rm-waiting-inline-dark.png | Dark tokens match. #1, #3. |
| — | app-rm-noDeadline-inline.png | No prototype partner. Compared with C16 and T05 Deviation 2. #4, #5. |
| — | app-buy-waiting-floating-dark.png | No prototype partner. Compared with the anatomy, C2 and the T05 status. #14, #15. |
| proto-default.png | — | Older full-page capture; reference only. |

## Differences
| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | rm states | Block label | "Command · runs in ~/Code/ledger" (`ApprovalCard.logic.md:113`, slot `anatomy.md:91`) | "Exact action" (`ApprovalCard.swift:568`) | explained | T05 Deviation 7 |
| 2 | trash | Block label | "Exact action · one line per item" (`copy.md:86`) | "Exact action" | explained | T05 Deviation 7 |
| 3 | open high states | Band risk icon | Lucide `octagon`, an outline with "!" (`logic.md:96`, `anatomy.md:42`) | `xmark.octagon.fill` (`Icon.swift:172`) | explained | T05 Deviation 10; `foundations/icons.md:68` |
| 4 | no host deadline | Headline timer and band timer | "Denies in m:ss" / "m:ss" (`anatomy.md:33`, `:53`) | "Denies itself if you don’t answer"; band timer blank | explained | C16; T05 Deviation 2; `STUB(T05)` → BACKEND R1 |
| 5 | no host deadline (the live chat state today) | Headline row | One line, 600 13, with the timer to its right (`anatomy.md:27-33`) | Headline truncated to "Waiting for your ap…"; the row is ≈16 pt taller. The stand-in is set in the 11 pt mono timer font with `.fixedSize()`, ≈218 pt (`ApprovalCard.swift:444-452`). | **Fixed in f71d386** | Stand-in in a proportional 11 pt font; headline `lineLimit(1)` + priority; the timer drops under the headline only when both don't fit (`app-rm-noDeadline-inline.png`, `app-rm-noDeadline-inline-min.png`) |
| 6 | waiting, low and medium | Open node ring | `tint(R.c, 60)` at every risk (`logic.md:208`, `anatomy.md:21`) | `colors.edge`, 50% for low and medium (`ApprovalCard.swift:691`, `:383`) | **Fixed in f71d386** | Open node ring is `base.tint(60)` at every risk |
| 7 | touch-id | Detail | "Touch the sensor, or click the fingerprint in this prototype." (`anatomy.md:185`) | "Use Touch ID or enter your password." | explained | T05 Deviation 6 |
| 8 | touch-id | Fingerprint disc | `<button title="Simulate Touch ID">` (`anatomy.md:175`) | Not a button | explained | T05 Deviation 6 |
| 9 | once / always / denied / timed-out | "Show Card Again" | `anatomy.md:240-242` | Absent | explained | T05 Deviation 4 (C7) |
| 10 | always | Settings link | "Edit in Settings › Tool Permissions" (`anatomy.md:239`) | "Edit in Settings › Without Asking" | explained | T05 Deviation 3 |
| 11 | timed-out | Headline | "Denied · no answer in 2 min" (`copy.md:153`) | "Denied · no answer in time" | explained | T05 Deviation 1; C16 |
| 12 | timed-out | Headline timer | "after 2:00" (`copy.md:134`) | "after 1:00" (time actually waited) | explained | T05 Deviation 1; C16 |
| 13 | timed-out | Closed note | "You didn’t answer within 2 minutes, …" (`copy.md:158`) | "You didn’t answer in time, …" | explained | T05 Deviation 1 |
| 14 | floating (buy) | Decision row | Deny · Allow Once · Always Allow (`anatomy.md:191-196`) | Deny only | explained | C2; T05 "How the rules are met" |
| 15 | floating (buy) | Footer | Allow footer next to an Allow button (`copy.md:145`) | "Allow needs Touch ID · nothing runs until you choose" next to a Deny-only row (`ApprovalCard.swift:293`) | **Fixed in f71d386** | `footer(…, allowShown:)`: "Allow needs Touch ID" only when the card draws an Allow (built in or injected); the Deny-only floating row says "Nothing runs until you choose" (`app-buy-noDeadline-floating.png`) |
| 16 | open | Return flash | "Return does nothing here. Choose with the mouse or Tab and Space." (`copy.md:131`) | Not shipped | explained | T05 Deviation 5; C19 |
| 17 | not rendered | Strings outside the copy deck | — | "Sending your answer…", "Denied", "Denied: owner confirmation did not succeed. Nothing ran." (`ApprovalCard.swift:75`, `:80`, `:86`) | **Explained** | Added as T05 Deviation 14: progress, host-resolved and failed-auth states the deck has no line for |

Checked and matching:
- Card: radius 12, 1 pt edge, wash and band tints, floating shadow.
- Band: padding 9/12 with a 0.5 rule; fonts 700 11 (+0.4), 500 11.5 and 500 11 mono.
- Text: title 600 15.5 (−0.15); block label 500 10.5; block radius 8, fg-1 6%, padding 7/10.
- Table: 84 pt keys, 7/10 padding, 0.5 rules; the Can't undo row has a 6% tint and is 600 in risk ink.
- Buttons: 32 pt high, radius 8, 600 12.5, gap 6.
- Footer: 500 10.5.
- Touch ID row: radius 10, padding 10/12, 44 pt disc with a 1.5 ring, Cancel 28/7/600 12.
- Closed: 400 13 title, 400 11.5 note, link 500 11.5 at 80% blue.
- Node: 22 pt, line at x 10.5, halo 1.5 pt / 1.6 s.

## Notes
- #5 is what every live chat card shows today (no host deadline, R1).
- In `.bare` and `.floating` the stand-in is never shown at all; that is reported as 06 #15. **Fixed in f71d386** (Q-05-3): the band shows "Denies itself if you don’t answer" when the host sent no deadline, under the risk label when the band is narrow (`app-trash-noDeadline-bare.png`, `app-buy-noDeadline-floating.png`).

## Fix lane A (T13-QA Q-QA-1 · minimum panel, f71d386)
The card now lays out from 268 pt (the 300 × 400 panel less margins). New renders: `app-rm-noDeadline-inline-min.png`, `app-rm-last20-inline-min.png`, `app-trash-noDeadline-bare-min.png`.
- Headline stays one line; the timer or stand-in moves under it when both don't fit.
- Footer: the key hint sits beside the text while the text keeps ≥ 120 pt, else on its own line below.
- Buttons: one row measured in the same layout pass (`ApprovalButtonsFitting`). When a title would be cut, the row drops its icons and titles may shrink to 0.8. Equal widths, one style, one Esc binding; still `allowsKeyboardActivation: model.buttonsFocusable` (C19). Deviation 15 in T05 status.

## Summary
Explained: 14 · Fixed: 3 · Unexplained: 0 (after fix lane A)
