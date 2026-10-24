# 02 Input Area · visual diff (T13-QA)

Variant: 1b "Controls under the text" · Task: T02 (+ F1) · Anatomy: reference/Composer.anatomy.md · Copy: reference/Composer.copy.md

## How this was compared

- **Prototype captures can't be used.** All 11 `proto-*.png` files are byte-identical (md5 2f8065811f41960e564ad6104b5154db) and show an empty `[id="1b"]` frame: the composer didn't mount in headless Chrome. No image pair was possible, and they should be captured again.
- **App renders.** `app-*.png` from `T02SnapshotRenderTests` (static path, 400 pt panel), checked state by state against the anatomy, logic and copy, and against `ComposerView.swift` / `ComposerModel.swift`.
- **Confirmed in code, all matching:**
  - **Container:** padding 8 12 10, gap 7, hairline top.
  - **Field:** radius 12, `input-bg`, 1 pt stroke, padding 6 6 6 7, gap 4. Focus ring is 1 pt at 52 %; talking ring is 3 pt at 14 % with a 60 % stroke.
  - **Text:** 14 pt on a 20 pt line, padding 4 4 2 4, 26 → 180 pt high.
  - **Controls:** + is 26 pt with a 12 pt icon (9 % fill when its menu is open). Mode pill: 26 high, padding 0 7 0 8, 600 12, 12 % / 22 % / ink. Deep Think: padding 0 9 0 8, `Theme.info` 12 % / 30 %. Send/Stop: 28 pt.
  - **Hint line:** 10.5 pt `fg-2`, padding 0 4.
  - **Menu:** 12 pt inset, sits 4 pt below the composer top, radius 12, padding 5. Rows: 24 pt icon tile with radius 6, padding 6 8, 500 13 title / 11 sub / 11 mono shortcut.
  - **Chips:** 24 high, radius 7, padding 0 4 0 7, 500 11.5, 16 pt × button.
  - **Banner:** 26 high, radius 8, padding 0 8 0 9, 500 12.
- **Not reported:**
  - The menus render without scrolling in the static path, so the 10-row `/` and Quick Actions menus are clipped at the top of the 380 pt frame (framing).
  - The editing banner's × appears only because the fixture fakes the banner through `hostBanner`.
  - "Replying" (Plan Mode, plan ready) is an app state with no prototype partner. It uses the deck's "Reply, or tell it what to change…" and "⏎ Send".

## State pairs

All prototype captures are blank, so every state was compared against text only:
- idle and idle-dark ↔ empty
- draft and draft-dark ↔ typed / attachments
- planDeep ↔ plan-plus-deep-think
- slashMenu ↔ commands
- mentionMenu ↔ at-files
- plusMenu ↔ quick-actions
- modeMenu ↔ no capture
- editing ↔ editing
- talking ↔ talking
- running and running-dark ↔ working
- waiting ↔ no capture
- error ↔ no capture
- replying ↔ no capture
- long-text ↔ no app partner

## Differences

| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | running, waiting | Placeholder | "Add a correction…" / "Reply, or tell it what to change…" (`copy.md:63-64`) | "Corrections while it runs aren't available yet"; field read-only | explained | T02 Deviations "While running / waiting"; R7 |
| 2 | running | Hint line | "⌘. Stop · ⏎ Sends a correction" · "⇧⏎ Newline" (`copy.md:52-53`) | "⌘. Stop" · (empty) | explained | same; `ComposerModel.swift:365-367` |
| 3 | waiting | Hint line | "Approve or deny above, or type what to change" · "⏎ Send" (`copy.md:54-55`) | "Approve or deny above" · "⌘. Stop" | explained | same |
| 4 | waiting | Send vs Stop | Send shown, no Stop (logic `showStop` running only) | Stop | explained | T02 Deviations (shared rule 5) |
| 5 | running, waiting | Mic | usable for corrections | 50 % opacity, disabled | explained | R7 (field read-only) |
| 6 | plusMenu, slashMenu | Attach Finder Selection / Read My Screen | enabled, demo subs (`copy.md:26-29`) | disabled, "Not available yet" | explained | T02 Deviations "Quick actions" |
| 7 | plusMenu | Use Clipboard sub | "Link · developer.apple.com/documentation…" | the clipboard's first line | explained | same |
| 8 | plusMenu | Repeat Last Task age | "Clean up Downloads · 2 h ago" (`copy.md:33`) | "… · 2 hr. ago" (fixture); live "2 hours ago" (`MainInputAreaView.swift:85`) | **Fixed in ca2216f** | Q-02-1: `ComposerCopy.age` → "2 h ago" |
| 9 | talking | Timer | one line, 500 11 mono (`anatomy.md:113-115`) | wraps to "0:0 / 3" (`ComposerView.swift:820`) | **Fixed in ca2216f** | Q-02-2: one line; Deep Think and then the bars give way |
| 10 | talking | Mic padding | 0 10 0 8 (`logic.md:286`; `anatomy.md:105`) | leading 8, trailing 9 (`ComposerView.swift:826-827`) | **Fixed in ca2216f** | Q-02-3: 8 / 10 |
| 11 | draft | Chip label truncation | `text-overflow:ellipsis`, tail (`anatomy.md:66-68`) | `.truncationMode(.middle)` (`ComposerView.swift:933`) | **Fixed in ca2216f** | Q-02-4: tail; full path stays the tooltip |
| 12 | talking | Listening caret | 2 × 17 pt bar, radius 1 (`logic.md:284`) | "▏" glyph (`ComposerView.swift:198`) | **Explained** | Q-02-5: T02 Deviations "Listening caret" (a shape can't sit inline in the live words' `Text` on macOS 14 without a bitmap, which `noAssetOrBitmapIcons` forbids; same reason as F1's reply caret) |
| 13 | mentionMenu | `@` list | file index rows (`copy.md:12-18`) | only "Add File or Folder…" (⌘O) | explained | T02 Deviations "`@` menu"; R10 |
| 14 | slashMenu, plusMenu | Menu length | full list | more than 6 rows scrolls (live) | explained | T02 Deviations "Menus" |
| 15 | error | Banner | toast banners only (`anatomy.md:43-54`) | dismissible error / drop-target banner in the same style | explained | T02 Deviations "Banners" |
| 16 | idle, talking | Voice key | ⌥ (logic `winDown`) | fn; hint "Hold fn to talk…" matches `copy.md:50` | explained | T02 Deviations "Voice" |
| 17 | planDeep (dark) | Deep Think tone | `--info` (tokens.md has a light value only) | `Theme.info` #5856D6; dark #5E5CE6 | explained | F1 Shipped (T02 Q1); F1 Deviations "Theme.info dark value" |
| 18 | all | Field height | anatomy 26 → 180 vs task SIZE row 34 → 260 | 26 → 180 | explained | T02 Deviations "Field height" |
| 19 | running | Esc to stop | (logic: Esc only closes menus / ends editing) | Esc stops only from the composer | explained | T02 Deviations "Esc stops" |

## Recapture note (T13-QA, after this report)
The blank captures were not a headless limit: `02 Input Area.dc.html` mounts the composer with
`<dc-import name="InputArea" variant="b">`, and there is no `InputArea.dc.html` in
`design/components/`, so the 1b frame is empty in any browser. The 02 captures were replaced by
captures of the standalone `Composer.dc.html` (the 1b composer) at 460 × 560 (400 pt top padding injected so upward menus fit), states driven by
typing and clicking: `proto-empty`, `-typed`, `-long-text`, `-commands` (/), `-at-files` (@),
`-quick-actions` (+), `-mode-menu`, `-plan-plus-deep-think`. The standalone page draws its own field fill, has no dark theme
or "agent working" switch, so those have no capture. The rows above were compared against the
anatomy, copy and code; an image pass on the new captures is a follow-up.

## Summary

Explained: 15 · Fixed: 4 (#8–#11) · Unexplained: 0

#18 and #19 are logged deviations that match the anatomy, so they are listed but not counted.

## Fix B (after T13-QA)

Renders regenerated with `T02_WRITE_SNAPSHOTS=1 swift test --package-path ui --filter T02SnapshotRenderTests`,
plus the 300 pt composer as `app-min-{idle,draft,planDeep,running,talking}.png`.

- **Q-QA-2** (Fixed in ca2216f). At 300 pt the mode pill read "Dir…" and Deep Think "Deep…". Deep Think now
  sits in a `ViewThatFits`: full pill when the row has room, otherwise a 26 × 26 icon-only pill with the
  same tint, help and VoiceOver label ("Deep Think", selected trait). The mode pill's name is
  `fixedSize`, so it is never cut (`app-min-idle.png`, `app-min-planDeep.png`). Only the Deep Think pill
  swaps, so the mic's press-and-hold gesture never changes identity mid-press.
  Test: `T02QAFixTests.modePillKeepsItsNameAtTheMinimumPanel` (measured widths of every mode pill + icon-only
  Deep Think fit in the 263 pt control row; the full row doesn't).
- **#9 / Q-02-2**: the talking timer is one line (`lineLimit(1).fixedSize()`). When the row is short (300 pt),
  the listening bars give way before the timer (`app-min-talking.png`); at 400 pt Deep Think goes icon-only
  while talking (`app-talking.png`).
- **#10 / Q-02-3**: mic padding while talking is leading 8, trailing 10.
- **#11 / Q-02-4**: chip names truncate at the tail.
- **#8 / Q-02-1**: "Repeat Last Task" age is `ComposerCopy.age`: "just now", "N min ago", "N h ago", "N d ago"
  (the fixture now says "2 h ago").
- **#12 / Q-02-5**: explained (T02 Deviations "Listening caret").
- **Q-QA-colour** (Fixed in ca2216f): Send's arrow and the talking mic use `Theme.onFill`
  (`Composer/ComposerView.swift` drops from 2 literal colours to 0).
