# 10 Task Receipt · visual diff (T13-QA)

Variant: 1b "One sentence, details in tabs" · Task: T10 (+ F1) · Anatomy: reference/Receipt.anatomy.md · Copy: reference/Receipt.copy.md

## How this was compared
- **Prototype:** `proto-<place>-<outcome>.png`, headless Chrome at 1x (1312 × 938 crop of `[id="1b"]`), state set with the page's place and outcome switchers. Scenery ignored: the desk gradient, the IDEA / MOTION / SWIFTUI notes, and the mock panel chrome around the end-of-timeline card. `proto-default.png` is the older full-page capture and was not used.
- **App:** `app-*.png` from `ReceiptRenderTests` (`receiptRendersStatically`), regenerated after F1. The PNGs are **2x**:
  - panel: 880 × 1400 px = 440 × 700 pt;
  - notification: 1120 × 920 px = 560 × 460 pt;
  - window: 2200 × 1440 px = 1100 × 720 pt.
  All measurements are converted to pt.
- **Sizes.** Suspect sizes were checked in code (`ReceiptSections.swift` `ReceiptMetrics`, `ReceiptView.swift`, `ReceiptNotificationCard.swift`, `SegmentedPill.swift`) against the anatomy line.
- **Compared as image pairs:**
  - end of timeline × 5 outcomes;
  - notification × 5;
  - window: partly succeeded, undone, failed (app is dark only).
- **Compared against the anatomy / copy text and code only:**
  - window succeeded and stopped by you (no app window render; the same `ReceiptWindowDetail` and sections as the paired windows);
  - the details tabs (Changes / Commands / Approvals / Created / Usage), the Undo All confirm and live "Can't undo" (`app-panel-details-*`, `app-panel-undo-confirm`, `app-panel-live-cant-undo`). The prototype captures are all collapsed or window-default.
  - dark (`*-dark`; no dark prototype).
- **Render limits, not counted:**
  - **Materials and backdrop blur aren't drawn by `ImageRenderer`.** Cards and window bodies read greyer than the prototype's frosted white over the render's grey stand-in.
  - **File rows in the window and panel-details renders are squashed to 34 pt.** Under the flattened render's height pressure, `.frame(minHeight: 34)` (`ReceiptSections.swift:393`) reports the proposed height, so the name and note overflow the 6 pt padding. In a ScrollView (live) the proposal is unbounded and rows take their ≈ 41 pt ideal height. Note for T13: this would show live only if the card were ever placed in a fixed-height container that doesn't scroll.
  - Text-engine line breaks: CoreText doesn't break "Invoice-0917.pdf" at the hyphen the way Chrome does.
  - SF Symbols vs Lucide shapes follow the `icons.md` map (`fail` → `xmark.octagon`, `undo` → `arrow.uturn.backward`, `win` → `macwindow`).

## State pairs
| Prototype | App render | Notes |
|---|---|---|
| proto-end-succeeded.png | app-panel-succeeded.png (+ -dark) | The app renders the card only (T10 Dev "Panel placement"). |
| proto-end-partly-succeeded.png | app-panel-partlySucceeded.png | |
| proto-end-failed.png | app-panel-failed.png | |
| proto-end-stopped-by-you.png | app-panel-stoppedByYou.png | |
| proto-end-undone.png | app-panel-undone.png | |
| proto-notification-{succeeded, partly-succeeded, failed, stopped-by-you, undone}.png | app-notification-{succeeded, partlySucceeded, failed, stoppedByYou, undone}.png | |
| proto-window-partly-succeeded.png | app-window-partlySucceeded.png | |
| proto-window-undone.png | app-window-undone.png | |
| proto-window-failed.png | app-window-failed-dark.png | Light vs dark: layout only. |
| proto-window-succeeded.png, proto-window-stopped-by-you.png | — | No app window render. Covered by the shared views and the panel renders. |
| — | app-panel-details-{changes, commands, approvals, created, usage}, app-panel-undo-confirm, app-panel-live-cant-undo, app-window-empty-production | No prototype capture. Checked against anatomy, copy, logic and C9. |

## Differences
| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | end of timeline (all) | Panel chrome | 48 pt header with outcome pill and Plan chip, user bubble, last timeline node, composer (anatomy:123-141, 178-191, 758-775) | Receipt card only | explained | T10 Dev "Panel placement" (owned by T02) |
| 2 | all places | Vertical rhythm | CSS line heights: band title `14/1.15`, caps `10.5/1`; notification title `13.5/1.25`, sentence `12.5/1.4` (anatomy:41, 47, 202, 205). Card band ≈ 50 pt, notification card ≈ 149 pt. | `lineSpacing` approximation: card band ≈ 53 pt, window band ≈ 67 vs 66 pt, notification card ≈ 145.5 pt | explained | T10 Dev "Line heights" |
| 3 | panel details, window | Tab pill | `flex: 1 0 auto`, 26 pt tabs, radius 6 / 8, badge 500 `fg-2` (anatomy:453-460) | F1 `.tall` + `badge` + `fillsWidth` (`ReceiptSections.swift:205-208`). Segments share the extra width roughly evenly instead of natural width plus an equal share. | explained | F1 Deviations "fillsWidth" (T10 Dev "Tabs", resolved by F1) |
| 4 | window | Title-bar Timeline / Terminal / Receipt switch | 24 pt segments, padding 0 11 (anatomy:113-121) | `SegmentedPill` 22 pt | explained | T10 Dev "Window title bar" |
| 5 | window | Traffic lights | Drawn dots (anatomy:99-106) | Reserved space. Renders draw stand-ins. | explained | T10 Dev "Window title bar" |
| 6 | panel details › Usage | Started value | "Today 10:40 from the panel" (copy.md:110) | "Today 10:40" | explained | T10 Dev "Usage Started" |
| 7 | notification (all) | "now", tile glyph | Live time / `#fff` glyph (anatomy:20, 27) | Static "now"; glyph through `Theme.onFill` (white, since 9cda6aa) | explained | T10 Dev "Notification" |
| 8 | live (app-panel-live-cant-undo) | Row trailing + reason | Undo buttons, no expiry wording | "Can't undo" per row, plus "Can't undo: {reason}" above the groups. Undo All disabled with the reason. No no-expiry promise. | explained | C9 · T10 Dev "Live undo" |
| 9 | window, end, notification | Decision-row button widths | Prototype action bar is uneven: the Share wrapper is 22 pt narrower than the buttons (CSS content-box `flex-basis: 0` adds the buttons' padding), e.g. Run Again 382 vs Share and Export 359 pt | Equal widths (`EqualRowButtonStyle`) | explained | shared-rules.md:23 (equal width `flex: 1 1 0`) · T10 "How the rules are met" |
| 10 | notification (all) | Sentence colour and line height | `font: 500 12.5px/1.4`, `color: var(--fg-2)` (anatomy:47) | `fg-1` at line-height 1.45. `ReceiptSentence` sets `.foregroundStyle(Theme.fg1)` internally (`ReceiptSections.swift:149-150`), so the card's own `.foregroundStyle(Theme.fg2)` has no effect (`ReceiptNotificationCard.swift:98-99`). The sentence reads as dark as the title. | fixed | Fixed in 9cda6aa: `ReceiptSentence` takes `color` / `lineHeight`; the notification passes `fg-2` at 1.4 |
| 11 | window (all; most visible in failed) | Action bar position and width | `position: sticky; bottom: 0; padding: 12px 0 16px; margin: 4px 0 0` inside the column (anatomy:711), whose padding is `22px 28px 0` (anatomy:177, logic `colPad`). When the content is short, the bar follows it (failed: buttons just below the Invoices group). Its background spans only the content width. | Always pinned to the window bottom (`ReceiptView.swift:163-186`). Failed shows ≈ 110 pt of empty space above the bar. The material background spans the full column, 28 pt past the content on each side, and reads as a separate band. | fixed | Fixed in 9cda6aa: `ViewThatFits(in: .vertical)` follows short content and pins when the column scrolls; the bar's background sits inside the 28 pt padding (app-window-failed-dark, app-window-partlySucceeded) |
| 12 | end of timeline, notification | Icon weight | SF Symbols medium or semibold only (shared-rules.md:14). Stroke 2.4 → `.semibold` (icons.md:3): `expChev` 12/2.4, `xS` 10/2.4 (logic :334, :343). | `.bold` at `ReceiptView.swift:114` (Show / Hide Details chevron) and `ReceiptNotificationCard.swift:77` (close X) | fixed | Fixed in 9cda6aa: `.semibold` |

## Summary
Explained: 9 · Fixed: 3 · Unexplained: 0 (fix lane D, 9cda6aa)

## Fix lane D (redesign/fix-d)
Renders regenerated after 9cda6aa and checked by eye; the measurements quoted in the Differences rows
come from those renders (2x, halved to pt). Tests: `Redesign/{T10,T11,T12}/*QAFixTests.swift`.
- **Q-QA-colour:** `ReceiptNotificationCard` app-tile glyph `Color.white` → `Theme.onFill`. The file now has 0
  literal colours (baseline 1 in `QASourceRulesTests`; that test is QA-owned, so the orchestrator lowers it).
- **Rule 10:** the Show / Hide Details chevron and the notification close X are `.semibold`.
- C9 unchanged: no "no expiry" wording; live rows still read "Can't undo" with the reason.
