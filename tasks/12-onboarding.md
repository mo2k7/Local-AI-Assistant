# T12 · First run (12 · 1a Setup window, step by step)

| | |
|---|---|
| **Agent** | `onboarding` (`.claude/agents/onboarding.md`) |
| **Wave** | 2 |
| **Depends on** | T00, T01, T11 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/Onboarding/*`<br>`ui/Tests/AIAgentUITests/Redesign/T12/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T12.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/Onboarding.*`, `reference/SetupRows.*` |
| **Branch** | `redesign/12-onboarding` |

### Decision
> Surface 12 First run: **1a Setup window, step by step** (Onboarding.dc.html variant "a", rows in SetupRows.dc.html): window before panel; rail Welcome, Connect Gemini, Folders, Mac Permissions, How It Asks, Shortcut, Ready. Key required (Paste / Check Key, saved to keychain), later steps unlock after; folders none pre-granted (Read Only / Read and Change); Accessibility, Screen Recording, Notifications optional (Skip for Now); risk explainer low/med/high; ⌥ Space try-it. Back/Continue equal. Lands in Settings 1a.

### Spec
| | |
|---|---|
| **WHAT** | Setup window shown before the panel on first launch. Rail: Welcome, Connect Gemini, Folders, Mac Permissions, How It Asks, Shortcut, Ready. |
| **KEY** | Required. Paste / Check Key, saved to the login keychain. Later steps unlock only after it works. |
| **FOLDERS** | None pre-granted. Each row: checkbox + Read Only / Read and Change. |
| **MAC PERMS** | Accessibility, Screen Recording, Notifications, all optional. Open System Settings → chip goes Waiting… → Granted. Skip for Now. |
| **ASKS** | Low / medium / high explained with the same risk rows used everywhere. |
| **SHORTCUT** | ⌥ Space, try it live; Change Shortcut…. |
| **BUTTONS** | Back and Continue equal weight. Ready → opens the panel. Everything set here appears in Settings. |
| **SWIFTUI** | Window scene gated by @AppStorage("didOnboard"); AXIsProcessTrusted / CGPreflightScreenCaptureAccess polled while visible. |

### From the 12 First Run exploration page (chosen 1a: Setup window, step by step)
What someone sees the first time they open AI Agent. Only the Gemini key is required. Folders, Mac permissions (Accessibility, Screen Recording, Notifications), how approvals work and the ⌥ Space shortcut are optional. Everything set here lands in Settings 1a. The options differ in when those steps happen.

- Try it. Click Paste, then Check Key. A shortened key fails. Open System Settings flips a permission to Granted after a moment. Press ⌥ Space on the Shortcut step.
- Nothing is pre-granted. No folders are readable until you pick them, and Computer Use stays off until macOS grants both permissions.
- Equal buttons. Back and Continue, or Not Now and Allow, have the same weight here too, so it’s never one click to give access by reflex.

- **Idea:** A setup window before the panel appears: Welcome, Connect Gemini, Folders, Mac Permissions, How It Asks, Shortcut, Ready. The rail shows where you are, and you can jump back to any done step. Steps past the key unlock once it works.
- **Motion:** Each step rises 5pt and fades in (250ms smooth); completed rail dots fill green. Permission chips go from Waiting… with a spinner to Granted when macOS reports the change. Reduced motion uses fades only.
- **SwiftUI:** A `Window` scene shown when `@AppStorage("didOnboard")` is false, with `NavigationSplitView` and a step enum. Key check is one `models.list` call, then `SecItemAdd`. Permissions poll `AXIsProcessTrusted()` and `CGPreflightScreenCaptureAccess()` while the step is visible.


### Exact references (read all before coding)
- `reference/Onboarding.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/Onboarding.copy.md` — every string; use verbatim
- `reference/Onboarding.logic.md` — props, state, timings, full behaviour source
- `reference/SetupRows.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/SetupRows.copy.md` — every string; use verbatim
- `reference/SetupRows.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/12 First Run.dc.html` (variant 1a). Only the chosen variant is in scope; ignore the others in the same file.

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
3. `handoff/status/T12.md` written: what shipped, deviations from prototype (with reason), open questions.
