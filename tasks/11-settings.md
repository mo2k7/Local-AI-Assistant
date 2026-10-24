# T11 · Settings (11 · 1a By setting type)

| | |
|---|---|
| **Agent** | `settings` (`.claude/agents/settings.md`) |
| **Wave** | 1 |
| **Depends on** | T00, T01 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/Settings/*`<br>`ui/AIAgentUI/Views/InlineSettingsView.swift`<br>`ui/Tests/AIAgentUITests/Redesign/T11/*`<br>`ui/Tests/AIAgentUITests/SettingsSnapshotTests.swift` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T11.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/Settings.*` |
| **Branch** | `redesign/11-settings` |

### Decision
> Surface 11 Settings: **1a By setting type** (Settings.dc.html variant "a"): System Settings-style sidebar (General, Model | Permissions: Tool Permissions, Without Asking, Folders | Privacy). Tool Permissions = every tool on one page, Allow / Ask First / Never per action; high risk can't be Allow, loosening needs Touch ID sheet, tightening instant; Reset per tool when changed. Allowed Without Asking = Always Allow rules (exact action + place, came from, usage), inline edit (Where, remove if unused 30/90 days), Remove with Undo toast, unused split out; approval card "Edit in Settings" lands here and pulses the rule. Folders = Read Only / Read and Change, Add Folder, Always Blocked (~/Library, ~/.ssh, Keychains). Privacy: memory, keep receipts, audit log, delete history (confirm), what's sent to Gemini.

### Spec
| | |
|---|---|
| **WHAT** | Settings window, System Settings style. Sidebar: General, Model | Permissions: Tool Permissions, Without Asking, Folders | Privacy. |
| **TOOLS** | Every tool on one page, Allow / Ask First / Never per action. High risk can’t be Allow. Loosening needs a Touch ID sheet; tightening is instant. Reset appears per tool when changed. |
| **RULES** | Always Allow rules: exact action + place, where it came from, usage. Inline edit (Where, remove if unused 30/90 days). Remove with an Undo toast. Unused rules split out. “Edit in Settings” on an approval card lands here and pulses the rule. |
| **FOLDERS** | Read Only / Read and Change, Add Folder. Always Blocked: ~/Library, ~/.ssh, Keychains. |
| **PRIVACY** | Memory, keep receipts, audit log, delete history (confirm), what’s sent to Gemini. |
| **SWIFTUI** | Settings scene, NavigationSplitView, Form(.grouped); LAContext.evaluatePolicy before loosening. |

### From the 11 Settings exploration page (chosen 1a: By setting type)
The Settings window. Most of it is about what AI Agent may do: Allow, Ask First or Never for each action of each tool, the Always Allow rules saved from approval cards, and the folders it can touch. General, Model and Privacy are the same in all three options; they differ in how permissions are organized.

- Try it. Set Shell › Commands with sudo to Never, then back to Ask First (Touch ID). Edit or remove a rule and use Undo. Change a folder to Read Only. Switch to From an Approval Card to see where “Edit in Settings” lands.
- High risk can’t be Allow. Trash, permanent delete, outside-folder commands, sudo, payments, System Settings and keychain can be Ask First or Never. Loosening one needs Touch ID; tightening is instant.
- Rules stay narrow. Each rule is one exact action in one place, shows where it came from and how often it’s used, and can remove itself after 30 or 90 days unused.

- **Idea:** Like System Settings. Three panes: Tool Permissions (every tool on one page, an Allow / Ask First / Never control per action), Allowed Without Asking (all rules, unused ones split out), and Folders (allowed and always blocked).
- **Motion:** Segments move with `.snappy` (150ms). A rule opens its editor inline with a 200ms rise. The Touch ID sheet scales in from 96% (250ms). An approval card’s “Edit in Settings” opens the Rules pane and pulses the rule’s outline twice.
- **SwiftUI:** `Settings` scene with `NavigationSplitView`; each pane a `Form` with `.formStyle(.grouped)`. `Picker(.segmented)` per action, bound to a `PermissionStore`. Loosening a high-risk action calls `LAContext.evaluatePolicy(.deviceOwnerAuthentication)` before writing.

### Interface notes
Expose `SettingsDeepLink.rule(id)` so "Edit in Settings" on an approval card opens Without Asking and pulses that rule (stFlash 1.4s ×2).

### Exact references (read all before coding)
- `reference/Settings.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/Settings.copy.md` — every string; use verbatim
- `reference/Settings.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/11 Settings.dc.html` (variant 1a). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T11.md` written: what shipped, deviations from prototype (with reason), open questions.
