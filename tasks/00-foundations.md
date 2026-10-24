# T00 · Foundations: theme, materials, motion, shared controls

| | |
|---|---|
| **Agent** | `foundations` (`.claude/agents/foundations.md`) |
| **Wave** | 0 |
| **Depends on** | nothing |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/Styles/Theme+Redesign.swift`<br>`ui/AIAgentUI/Views/Styles/Motion.swift`<br>`ui/AIAgentUI/Views/Components/Redesign/*`<br>`ui/Tests/AIAgentUITests/Redesign/T00/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T00.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md` |
| **Branch** | `redesign/00-foundations` |

Build the shared visual layer every other agent imports. Nothing surface-specific.

### Deliverables
1. `Theme` with light/dark values exactly as `foundations/tokens.md` §1 (extend `BlueTheme.swift`; do not rename existing members).
2. Tint helpers: `Color.tint(_ pct: Double)` and `Color.ink` (72% mix toward `.primary`).
3. `Motion` constants (§6) and a `.riseIn()` / `.popIn()` / `.slideInTrailing()` transition set that collapses to a 150ms fade under Reduce Motion.
4. Shared controls (each with a SwiftUI Preview in light and dark):
   - `EqualButtonRow` — n neutral buttons, equal width, height 28, radius 7, 600 12pt, fill `primary @ 7%`, 0.5 hairline. No default action; Return does nothing.
   - `SegmentedPill` — track primary@7% padding 2 radius 7; segment height 22, padding 0 9, radius 5, 600 11.5pt; selected = background + shadow 0 1 2 @13%; disabled segment opacity 0.35 with tooltip.
   - `CapsuleBadge(text, color, icon?)` — height 18–20, padding 0 6–8, radius 9–10, fill color@13–14%, ink text 700 9.5–10.5 tracking .4.
   - `RiskBand(risk, tool, trailing)` — tinted band (color@9%), icon, CAPS label.
   - `TouchIDGate` — wraps an action; on high risk calls `LAContext` before running; shows inline "Touch ID" button state.
   - `GlassShell(radius:)` — material + highlight gradient + 0.5 stroke + depth shadow.
   - `StatusDot(status)` — 6–8pt, breathing when running.
   - `Toast(text, undo?)` — bottom-center, radius 10, floating shadow, auto-hide 5 s.
   - `Sheet(icon, title, body, cancel, confirm)` — 320 wide, radius 14, icon disc 48.
5. `Icon(_ key)` mapping prototype keys → SF Symbols per `foundations/icons.md`.

### Acceptance
- Snapshot previews of every control in light, dark, Reduce Motion.
- No hard-coded colors outside `Theme`.
- Grep shows zero custom SVG/emoji.

### Done when
1. Builds with zero warnings on the repo's current Xcode/Swift version.
2. Previews and tests above pass.
3. `handoff/status/T00.md` written: what shipped, deviations from prototype (with reason), open questions.
