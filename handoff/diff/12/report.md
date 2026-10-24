# 12 First Run · visual diff (T13-QA)

Variant: 1a "Setup window, step by step" · Task: T12 · Anatomy: reference/Onboarding.anatomy.md + reference/SetupRows.anatomy.md · Copy: reference/Onboarding.copy.md (SetupRows.copy.md is empty)

## How this was compared

- **Prototype captures:**
  - Headless Chrome at 1x, clipped to `[id="1a"]`. The window is 720 × 520 at x = 231, y = 162.
  - Only `proto-welcome`, `proto-welcome-dark` and `proto-connect-gemini` show their own step.
  - `proto-folders`, `-mac-permissions`, `-how-it-asks`, `-shortcut` and `-ready` are byte-identical to `proto-welcome` (same md5). The demo switcher couldn't get past the key gate.
- **App renders:**
  - From `OnboardingRenderTests` through `OnboardingView(model:)` with the preview services.
  - The PNGs are **2x**: 1600 × 1200 for an 800 × 600 canvas, with the window at (40, 40). Measurements were halved to pt.
- **Compared by image pair:** welcome, welcome-dark, connect-gemini.
- **Compared against anatomy, copy and code only:** folders, mac-permissions, how-it-asks, shortcut, ready, plus every app-only state (key states, waiting / granted, asks low / high, shortcut tried, dark variants).
- **What matches:**
  - Window 720 × 520; rail 210; brand row (tile 30, ring 4); rail items 30 + 2 gap, 190 wide; 18 pt dots.
  - Column padding 40 / 36; footer top border at 457 pt; Back / Continue 213 × 30, gap 10.
  - Key field 32; permission tile 28; buttons 26; chips 22; keycaps 44 × 40; Change Shortcut… 24; suggestion chips 28, gap 6.
- **Not counted as diffs:** key-row buttons are 1–2 pt narrower than Chrome's (Paste 54 vs 56, Check Key 83 vs 85). Padding is 11 as specified; this is CoreText vs Chrome text metrics. Lucide vs SF Symbol glyphs follow `foundations/icons.md` (brain, key, `lock.shield`, `hand.raised`).

## State pairs

| Prototype | App render | Notes |
|---|---|---|
| proto-welcome.png | app-welcome.png | |
| proto-welcome-dark.png | app-welcome-dark.png | |
| proto-connect-gemini.png | app-gemini-empty.png | Also app-gemini-filled / -checking / -rejected / -unreachable / -connected(-dark), with no proto partner |
| proto-folders.png (= welcome) | app-folders-unavailable / -empty / -loaded.png | Proto capture failed; checked against anatomy |
| proto-mac-permissions.png (= welcome) | app-mac-none / -waiting(-dark) / -granted.png | Proto capture failed |
| proto-how-it-asks.png (= welcome) | app-asks-low / -medium / -high(-dark).png | Proto capture failed |
| proto-shortcut.png (= welcome) | app-shortcut / -shortcut-tried.png | Proto capture failed |
| proto-ready.png (= welcome) | app-done / -done-folders / -done-dark.png | Proto capture failed |

## Differences

| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | all | Traffic lights | Red plus two grey 12 pt dots in a 46 pt band (`Onboarding.anatomy.md:17-24`) | Empty 46 pt band | explained | T12 Deviations › Window, "Traffic lights" |
| 2 | all | Window radius, hairline, shadow | Drawn on the div (`Onboarding.anatomy.md:14`) | From the real window; previews add them | explained | T12 Window, "Glass" |
| 3 | welcome, gemini, dark | Locked rail labels and dots | `fg-3` (`Onboarding.logic.md:139`; `Onboarding.anatomy.md:37-41`). Measured (165,166,168). | (206,206,206), dimmed twice: `fg-3` plus `.disabled` on a `.plain` button (`OnboardingView.swift:355,364-365`) | fixed | Fixed in 9cda6aa: label-only `OnboardingRailButtonStyle`; `.disabled` kept for VoiceOver and clicks. Darkest locked-label pixel 215 → 184 (fg-3 over the rail, antialiased) |
| 4 | all | Kicker / title / body and info-row rhythm | 11/1, 22/1.2, 13/1.5; info rows 12.5/1.25 + 12/1.45 (`Onboarding.anatomy.md:55-63`, `SetupRows.anatomy.md:82-89`) | Title center at 74 pt vs 71; each welcome info row 2–3 pt shorter (third row 6 pt higher) | explained | T12 Shared, "Line heights" |
| 5 | welcome | Third info row | "Every task ends with a receipt / Undo any change, any time…" (`Onboarding.copy.md:25-26`) | "You can stop it any time / Stop stays visible while a task runs, and Esc denies any request." (hand icon) | explained | T12 Welcome / Ready (R5) |
| 6 | gemini | Key field text | Visible mono text (`SetupRows.anatomy.md:19-20`) | `SecureField` dots | explained | T12 Connect Gemini, "Key field" |
| 7 | gemini | Check Key opacity | `checkOp` | 0.45 when empty, disabled while checking | explained | T12, "Check Key opacity" |
| 8 | all | Disabled Back / Continue | Opacity 0.4 (`backOp`, `nextOp`) | 0.45 (`EqualButtonRow`) | explained | T12 Shared, "Disabled buttons" |
| 9 | folders (live) | Body and rows | Body `Onboarding.copy.md:36`; five folder rows | "It reads and changes files only inside the folders it was started with. Commands outside them ask first." plus the T11 unavailable notice | explained | T12 Folders (R10); C10 |
| 10 | folders (loaded) | Rows | Suggested folders with checkboxes (none pre-checked) | Allowed folders only: checked and read-only | explained | T12, "When the store loads (R10)" |
| 11 | mac | Screen Recording copy | "…Only during Computer Use, never stored." (`Onboarding.copy.md:16`) | "…only during Computer Use. Those screenshots go to Gemini." | explained | C32 |
| 12 | folders (loaded) | Mode control placement | flex-wrap: text `flex: 1 1 170px`, so the segments stay on the path line (about 408 of 416.5 pt) (`SetupRows.anatomy.md:33,41,49`) | Segments always on a second line; rows about 80 pt vs about 62. `ViewThatFits` measures the text's one-line ideal width (~287) (`SetupRows.swift:204-213,240`). | fixed | Fixed in 9cda6aa: the text column is measured at its basis (`idealWidth`) and the folder glyph sits in its 14 pt box, so the segments stay on the path line (app-folders-loaded, rows ≈ 60 pt). The basis is 160, not 170: CoreText sets the segment labels ≈ 10 pt wider than Chrome, so 170 still wrapped by 1.5 pt |
| 13 | folders (empty) | Empty notice | Not in the deck | "No folders yet. AI Agent can’t read or change files until you add one." (`OnboardingModel.swift:85`). The step has no way to add one. | fixed | Fixed in 9cda6aa: "…until one is added in Settings › Folders." |
| 14 | how-it-asks | Example card; selected-row border | Three risk rows only | T05 `ApprovalCard` example under "Example. Nothing here runs."; selected row border at full tone, 1 pt | explained | T12 How It Asks |
| 15 | how-it-asks | Risk row icon slot | Icon 14, gap 10, label 58: text at 102 pt on every row (`SetupRows.anatomy.md:92-98`) | Icon unframed (`SetupRows.swift:433`): text at 103 pt (LOW) and 105 pt (MEDIUM / HIGH) | fixed | Fixed in 9cda6aa: icon `.frame(width: 14)`; text at the same x on every row (app-asks-*) |
| 16 | shortcut | Keycaps and prompt | "⌥" 44 pt + "Space" 100 pt / 13 (`SetupRows.anatomy.md:107-112`); "Press ⌥ Space now to try it" (`Onboarding.copy.md:20`) | "⌘" + "K", both 44 pt at 600 17; "Press ⌘K now to try it" | explained | T12 Shortcut, "⌘K, not ⌥ Space" |
| 17 | shortcut | Change Shortcut… | No-op | Opens Settings › General | explained | T12 Shortcut |
| 18 | ready (live) | Body | "Gemini is connected, N folders are allowed and…" (`Onboarding.copy.md:48`) | "Gemini is connected and 1 of 3 Mac permissions are granted…" (with a loaded store, app-done-folders uses the design sentence) | explained | T12 Welcome / Ready (R10) |

## Recapture note (T13-QA, after this report)
The five step captures that came out identical to Welcome were recaptured by driving the demo
through its key gate (Get Started → Paste → Check Key → Continue / Skip for Now). `proto-folders`,
`proto-mac-permissions`, `proto-how-it-asks`, `proto-shortcut` and `proto-ready` now show their own
step. The rows above for those steps were compared against the anatomy, copy and code, not against
these new captures; an image pass on them is a follow-up.

## Summary

Explained: 14 · Fixed: 4 · Unexplained: 0 (fix lane D, 9cda6aa)

## Fix lane D (redesign/fix-d)
Renders regenerated after 9cda6aa and checked by eye; the measurements quoted in the Differences rows
come from those renders (2x, halved to pt). Tests: `Redesign/{T10,T11,T12}/*QAFixTests.swift`.
- **Q-QA-colour:** `OnboardingView` rail dots and `SetupRows` checkbox / permission tile glyphs → `Theme.onFill`;
  both files now have 0 literal colours (baselines 2 / 2; QA-owned test, the orchestrator lowers them).
- **Rule 10:** the rail and folder checkmarks and the Granted chip check are `.semibold`.
- C13 / C32 unchanged (key path and Screen Recording copy untouched).
