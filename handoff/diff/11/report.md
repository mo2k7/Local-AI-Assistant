# 11 Settings · visual diff (T13-QA)

Variant: 1a "By setting type" · Task: T11 · Anatomy: reference/Settings.anatomy.md · Copy: reference/Settings.copy.md

## How this was compared

- **Prototype captures:**
  - Headless Chrome at 1x (1400 px window), clipped to `[id="1a"]`, with the state set by the page's own demo switcher.
  - The window is 980 × 660 at x = 41, y = 72 in each capture.
  - The desk background, the IDEA / MOTION / SWIFTUI notes and the "1a" caption were ignored.
- **App renders:**
  - From `renderSettingsForReview` (`ui/Tests/AIAgentUITests/SettingsSnapshotTests.swift`), through `SettingsWindowView` over `InMemoryPermissionBackend` (`.inMemory`). Live states use `.live`.
  - The PNGs are **2x**: 1960 × 1320 for the 980 × 660 window, and 800 × 1200 for the 400 × 600 compact overlay. Every app measurement was halved to pt.
- **Compared by image pair:** tool-permissions, tool-permissions-dark, general, without-asking, from-approval-card, folders, privacy.
- **Compared against anatomy, copy and code only:**
  - **Model:** there is no app render. The test skips this pane because it reads the Keychain (`SettingsSnapshotTests.swift:108`), so it was checked in `ModelSettingsPane.swift`.
  - **No prototype capture:** the Privacy content below the fold, the Touch ID sheet, the rule editor, the live panes and the compact overlay.
- **What matches:** the column (620), sidebar (220), title bar (52), search (28), sidebar rows (30 + 1 gap), cards, segments (22 / 26), toggles (32 × 19), row buttons (24) and the Touch ID sheet (320 wide, top 70, icon 48, buttons 30).

## State pairs

| Prototype | App render | Notes |
|---|---|---|
| proto-tool-permissions.png | app-tool-permissions.png | In-memory store |
| proto-tool-permissions-dark.png | app-tool-permissions-dark.png | |
| proto-general.png | app-general.png | |
| proto-model.png | none | No render (Keychain); checked in code |
| proto-without-asking.png | app-without-asking.png | Fixture "last today" times differ (01:41 / 12:02 vs 10:41 / 09:02). That's the render-time clock, not a diff. |
| proto-from-approval-card.png | app-deep-link-rule.png | The prototype's stFlash had faded by capture time, so the frame equals without-asking. The app ring is the `.flashRing` pulse. |
| proto-folders.png | app-folders.png | |
| proto-privacy.png | app-privacy.png | |
| proto-default.png | app-tool-permissions.png | Older full-page capture of the same frame |
| none | app-without-asking-editing.png | Checked against anatomy :188-231 |
| none | app-touch-id-sheet.png | Checked against anatomy :324-349; matches |
| none | app-live-tool-permissions / -without-asking / -folders.png | App-only live states (R2, R3, R10) |
| none | app-inline-compact.png | App-only compact overlay |

## Differences

| # | State | Element | Prototype / anatomy | App | Verdict | Reference |
|---|---|---|---|---|---|---|
| 1 | all | Sidebar traffic lights | Three 12 pt dots in a 52 pt band (`Settings.anatomy.md:14-21`) | Empty 52 pt band (`SettingsWindowView.swift:281`) | explained | T11 Deviations › Window, "Sidebar header" |
| 2 | all panes | Content top inset | Padding 18, then the first block (`Settings.anatomy.md:65-67`). First line 78–79 pt below the window top. | First line at 96 pt, about 18 pt lower. The anchor sits in a `VStack(spacing: 18)` (`SettingsWindowView.swift:390-392`). | fixed | Fixed in 9cda6aa: anchor stack `spacing: 0`; first line now ≈ 78 pt |
| 3 | all | Chevrons / pane title x | chevL / chevR 15 (`Settings.logic.md:290`), gap 10, title margin 4 (`Settings.anatomy.md:54-63`). Title at 74 pt. | Chevron frames 18 × 22 (`SettingsWindowView.swift:444`). Title at 80 pt (+6). | fixed | Fixed in 9cda6aa: chevron slots 15 × 22; title at ≈ 75 pt |
| 4 | tool-permissions, without-asking, folders, editor | Two-line row height | 13/1.25 + 11.5/1.35, padding 9 (`Settings.anatomy.md:140,150,162`). Rows 53 / 55 / 54 pt; "Exactly" box 28.7 (`:197`). | 50.5 / 52 / 51.5 pt and 25.5 pt (−2.5 to −3). No line-height compensation (`SettingsChrome.swift:269-289`). | fixed | Fixed in 9cda6aa: `settingsLineHeight` (lineSpacing + half-leading) on the label 13/1.25, the sub 11.5/1.35 and the Exactly box 11.5/1.45; rows ≈ 54 pt |
| 5 | without-asking, folders | Row icon slot | Icon 14 (`Settings.logic.md:173,180,184`), gap 10 (`Settings.anatomy.md:140-144`). Label at 36 pt from the card edge. | Icon frame 16 wide (`SettingsChrome.swift:267`). Label at 38 pt. | fixed | Fixed in 9cda6aa: icon frame 14; label at ≈ 36 pt |
| 6 | tool-permissions | Disabled segments | Only Allow dims, on high-risk rows | Allow also disabled on Move / rename, Commands in allowed folders and network. Ask First disabled on Delete permanently. | explained | T11 "Floor (C14)"; C14 |
| 7 | tool-permissions | Shell card | 4 rows | Plus "Touch ID for sudo" · Set Up… | explained | T11 "New row: Touch ID for sudo" |
| 8 | live tool-permissions | Controls | Segments | Unavailable notice, no segments, HIGH RISK badges | explained | T11 "Live state is unavailable (R2)" |
| 9 | general | Shortcut chip | "⌥ Space" (`Settings.copy.md:131`) | "⌘K" | explained | T11 General, "Shortcut chip" |
| 10 | general | Appearance row; Notifications section | System / Light / Dark segments, plus `Settings.copy.md:134-136` | Not shipped | explained | T11 General, "Not shipped" |
| 11 | general | Extra rows | — | Show in Dock, Opacity, Enable animations, Reading and Responses, Connection, Pairing, This Device, About | explained | T11 General, "Added rows" |
| 12 | general | "Open at login" dev sub and error copy | Row is "Open at login" (`Settings.copy.md:133`) | "…to enable Launch at login." (`GeneralSettingsPane.swift:523`); "Launch at login could not be updated" (`:299`) | fixed | Fixed in 9cda6aa: the error reads "Open at login could not be updated"; the row's unavailable note is the pane's own "Unavailable in this development build. The packaged app can open at login." (the controller's message in `App/LaunchAtLoginController.swift` belongs to T13-wire and is no longer shown) |
| 13 | model (code) | Model control | Two-option segmented | Menu picker over `models.list` | explained | T11 Model, "Model control" |
| 14 | model (code) | Thinking level | `Settings.copy.md:138-139` | Not shipped | explained | T11 Model, "Not shipped" |
| 15 | model (code) | Extra rows and subs | No subs on Model / Deep Think | Description subs, plus Execution mode and Verbosity rows | explained | T11 Model, "Added rows"; old-settings table |
| 16 | editing | Where › Change… | Button (`Settings.anatomy.md:207-209`) | Read-only | explained | T11, "No Change… on Where" |
| 17 | without-asking (code) | Remove a rule | Toast with Undo (`Settings.copy.md:111`) | Confirm sheet, then a toast with no Undo | explained | C22 |
| 18 | live without-asking | Rule sub | Scope · usage | "in any folder · Usage isn’t recorded yet" | explained | T11, "Live usage (R3)" |
| 19 | folders | Intro | "…Anything outside asks first." (`Settings.copy.md:171`) | "…Commands outside them ask first." | explained | T11 Folders, "Intro" |
| 20 | live folders | List / note | Rows; "Can’t be added, even with approval." (`Settings.copy.md:174`) | Notice; Add Folder… disabled; "For information only until folder access moves into Settings." | explained | T11 Folders; C10 |
| 21 | privacy | Memory sub | "What it remembers between tasks" (`Settings.copy.md:145`) | The mode's real description | explained | T11 Privacy, "Memory" |
| 22 | privacy | Saved memories row | — | Added row | explained | T11, "New row: Saved memories" |
| 23 | privacy | Keep task receipts | 30 Days / 90 Days / Forever (`Settings.copy.md:146-149`) | "Not available yet" | explained | T11 (R5, R12) |
| 24 | privacy | Audit log | Sub plus Show Audit Log (`Settings.copy.md:150-152`) | READ ONLY capsule, new sub, no button | explained | C11 |
| 25 | privacy | Delete all history sub | `Settings.copy.md:155` | "Chats, with their messages, notes and memories. The audit log is kept." | explained | C11, C20 |
| 26 | privacy | Chats, Web Browsing sections | — | Added | explained | T11 Privacy, "Added sections" |
| 27 | privacy (code) | Sent to Gemini | `Settings.copy.md:159-163` | Rewritten note and four rows (`PrivacySettingsPane.swift:113-118`) | explained | C21 |
| 28 | toast (code) | Toast icon | ok 14 (`Settings.anatomy.md:316-318`) | Check 13 (T00 `Toast`) | explained | T11 Shared, "Toast" |
| 29 | inline-compact | Overlay chrome | 980 pt window only | 52 pt tile rail below 700 pt; Done button | explained | T11 Window, "Compact sidebar" / "Done button" |

## Summary

Explained: 24 · Fixed: 5 · Unexplained: 0 (fix lane D, 9cda6aa)

## Fix lane D (redesign/fix-d)
Renders regenerated after 9cda6aa and checked by eye; the measurements quoted in the Differences rows
come from those renders (2x, halved to pt). Tests: `Redesign/{T10,T11,T12}/*QAFixTests.swift`.
- **Q-QA-colour 4:** the iOS-only remote-Mac block in `GeneralSettingsPane.swift` was migrated in place:
  `Theme.accent / fg1 / fg2 / success / warning / danger`, `SettingsFonts`, `Icon` keys and
  `SettingsRowButtonStyle` (no `.borderedProminent`, no `ThemeConstants`). Same fields, validation and
  actions. The file now has 0 literal colours (baseline 10; QA-owned test, the orchestrator lowers it).
  iOS compile: `swift build --triple arm64-apple-ios18.0-simulator` of the package already fails on
  `redesign/main` outside these files (`App/OnboardingGate.swift:42` `APIKeyStore`,
  `Services/Permissions/PermissionStore.swift:47` `homeDirectoryForCurrentUser`), so it could not be
  confirmed by the compiler; the block only uses cross-platform types (`Theme`, `Icon`, `SettingsChrome`).
- C11 / C13 / C14 / C20 / C22 unchanged (no edits to Privacy, Model, Tool Permissions or rule removal).
