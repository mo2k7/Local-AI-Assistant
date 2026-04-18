# Design-System Application Spec

**Source of truth:** extracted design bundle at
`/tmp/claude-design-47352/ai-agent-design-system/` (Claude Design handoff,
2026-04-17). Design README lives at `ai-agent-design-system/README.md`.

**User directive:** follow the EXACT extracted design system (NOT the warm-pivot
chat branch). Full redesign across macOS + iOS + Siri + widgets.

**Token foundation:** `ui/AIAgentUI/Views/Styles/BlueTheme.swift` +
`LiquidGlassStyle.swift` already declare all required tokens. No token-layer
changes needed. The work is STRUCTURAL + CONSISTENCY application.

---

## Design language invariants (from design README)

Always:
- **Liquid Glass** materials (`.ultraThinMaterial` / `.thinMaterial` /
  `.regularMaterial`) — never flat fills on containers.
- **One accent:** `#007AFF` (`Color.primaryBlue`). Extend via status colors;
  never introduce new hues.
- **SF Symbols** exclusively for iconography (`Image(systemName:)`).
  No emoji. No custom SVG glyphs.
- **System font stack** — SwiftUI `.system(...)` or explicit `-apple-system`.
  SF Mono for timers / session IDs / arg keys.
- **Spring animations** — `.smooth` / `.snappy` at **150ms / 250ms / 300ms / 500ms**.
- **Capsules + hairline strokes + soft shadows** — no coloured glows,
  no left-border cards.

Never:
- Scale or translate on hover (only fill/stroke opacity bumps).
- Solid-fill a panel (always frosted material).
- Use emoji in UI chrome.
- Use custom SVG icons in production (the `brain` / `sparkles` / etc. are
  SF Symbols — `brain.head.profile`, `sparkles`).

---

## Component mapping — JSX kit → SwiftUI

The bundle's `ui_kits/macos-panel/*.jsx` defines 6 components. Each has a
SwiftUI analogue in the existing codebase. The refactor target is
**pixel-close match** to the JSX layout while keeping Swift idioms.

| JSX component | SwiftUI analogue | Refactor target |
|---|---|---|
| `Panel.jsx` | `MainPanelView.swift` | Vertical stack: header 48pt · content · composer auto-grow. Frosted shell at `cornerRadius: 20`. |
| `AmbientHeader.jsx` | new `AmbientHeaderView.swift` (extracted from MainPanelView) | `AmbientRing` (28pt brain + animated ring + status dot) · title block (headline + caption-2 status) · Notes/Clear/Menu 28pt circular buttons. |
| `WelcomeView.jsx` | `WelcomeView.swift` | 96pt radiating brain glow · greeting (title-2) + sub (subheadline) · Direct/Plan/Teacher segmented mode picker · 2×2 suggestion chip grid. |
| `MessageList.jsx` | `MainPanelView.messages` + `ResponseBubble.swift` | UserBubble (primary-blue fill, white text, radius 12, maxWidth 75%) · AssistantBubble (white @ 70% + blur, caption body) · StatusPill (tinted capsule) · ToolCallCard. |
| `Composer.jsx` | `InputField.swift` | Frosted textarea · paperclip left · send button right (30pt circle, primary-blue when hasText, gray when empty, scale 0.88 → 1.0 transition) · keyboard hint footer (`⏎ Send · ⇧⏎ Newline`). |
| `StatusBar.jsx` | new `StatusBarView.swift` (bottom of MainPanelView) | Hairline top border · 6pt green/gray connection dot · memory · verbosity · model (mono, fg-3, right-aligned). |

---

## Shared SwiftUI components to extract

These are used across multiple surfaces — create as standalone components
under `ui/AIAgentUI/Views/Components/DesignSystem/`:

1. **`AmbientRing`** — animated status ring + brain glyph + activity dot.
   Used in AmbientHeader and WelcomeView.
2. **`StatusPill`** — tinted capsule (color + label for
   thinking/tool/streaming/error/complete).
3. **`UserMessageBubble`** — primary-blue right-aligned message.
4. **`AssistantMessageBubble`** — frosted left-aligned message w/ optional
   streaming caret (blinking green bar).
5. **`ModePicker`** — Direct/Plan/Teacher segmented picker.
6. **`SuggestionChip`** — icon + label tinted primary-blue @ 6% fill.
7. **`AmbientAppIconView`** — refined to match JSX `AmbientRing` sizing.

---

## Color & type application rules

For every surface:
- Replace hardcoded `Color.blue` with `Color.primaryBlue`.
- Replace hardcoded `Color(hex:)` calls with named tokens in BlueTheme.
- Replace hardcoded `.font(.system(size: N))` with SwiftUI semantic roles
  (`.headline`, `.subheadline`, `.caption`, `.caption2`, `.body`) unless
  pixel-precise sizing is required (e.g. composer's 14pt).
- Replace hardcoded radii with `ThemeConstants.cornerRadiusSmall/Medium/Large`
  (8 / 12 / 20).
- Replace hardcoded spacing with `ThemeConstants.spacingXS/S/M/L/XL`
  (4 / 8 / 12 / 16 / 24).
- All material backgrounds: `.background(.thinMaterial)` or
  `.background(.ultraThinMaterial)` — never `Color(.systemBackground)`.

---

## Surface-group agent assignments

### Agent V — macOS floating panel (primary surface)
**Own files:**
- `ui/AIAgentUI/Views/MainPanelView.swift`
- `ui/AIAgentUI/Views/WelcomeView.swift` (if separate; else in MainPanelView)
- `ui/AIAgentUI/Views/Components/InputField.swift`
- `ui/AIAgentUI/Views/Components/AmbientAppIcon.swift`
- `ui/AIAgentUI/Views/Components/StatusIndicator.swift`
- `ui/AIAgentUI/Views/Components/ToolCallCard.swift`
- `ui/AIAgentUI/Views/Components/ResponseBubble.swift`
- **Create:** `ui/AIAgentUI/Views/Components/DesignSystem/{AmbientRing,StatusPill,UserMessageBubble,AssistantMessageBubble,ModePicker,SuggestionChip}.swift`

Pixel-close to Panel.jsx + AmbientHeader.jsx + WelcomeView.jsx +
MessageList.jsx + Composer.jsx + StatusBar.jsx.

### Agent W — iOS chat + document surfaces
**Own files:**
- `ui/AIAgentUI/Views/DocumentViewer/DocumentChatOverlay.swift`
- `ui/AIAgentUI/Views/DocumentViewer/DocumentViewerModal.swift`
- `ui/AIAgentUI/Views/DocumentViewer/EnhancedDocumentPreviewer.swift`
- `ui/AIAgentUI/Views/Components/FloatingSearchBar.swift`
- `ui/AIAgentUI/Views/Components/FloatingSearchOverlay.swift`
- `ui/AIAgentUI/Views/Components/FloatingAgentBubble.swift`

Apply tokens consistently. Consume shared DesignSystem components from
Agent V (assume they exist).

### Agent X — iOS settings + onboarding
**Own files:**
- `ui/AIAgentUI/Views/InlineSettingsView.swift`
- `ui/AIAgentUI/Views/Onboarding/FolderAccessOnboardingView.swift`
- `ui/AIAgentUI/Views/Settings/GrantedFoldersSettingsView.swift`
- `ui/AIAgentUI/Views/Settings/ToolAllowlistSettingsView.swift`
- `ui/AIAgentUI/Views/Settings/GrantAutoTuneAdminView.swift`
- `ui/AIAgentUI/Views/Components/StartupModal.swift`

Standardize on design tokens. Use frosted backgrounds instead of system
colors. Apply typographic hierarchy consistently.

### Agent Y — Siri snippet + PermissionCard
**Own files:**
- `ui/AIAgentUI/Views/Siri/SiriAgentView.swift`
- `ui/AIAgentUI/Views/Siri/PermissionCard.swift`
- `ui/AIAgentUI/Views/Siri/PermissionCardVariants.swift`
- `ui/AIAgentUI/Views/Siri/SiriDocumentPreview.swift`
- `ui/AIAgentUI/Views/Siri/SiriToolResultCard.swift`

Apply design language to Siri snippet. Dedupe
`SiriDocumentPreview` + inline `documentRow`. Fix layout double-frame
issue flagged in user feedback.

### Agent Z — Widgets + Live Activity
**Own files:**
- `ui/AIAgentWidget/AIAgentWidgets.swift`
- `ui/AIAgentWidget/AgentLiveActivityView.swift`
- `ui/AIAgentWidget/WidgetTimelineProvider.swift`

Apply design tokens to home screen, control, and Live Activity widgets.

---

## Execution order

1. **Main thread (now):** copy SVG assets (done) · write this spec (done) ·
   commit as baseline.
2. **Agent V first:** macOS panel defines the shared DesignSystem components
   that W/X/Y/Z will consume. **Agents W/X/Y/Z wait until V ships.**
3. **Agents W + X + Y + Z in parallel** after V commits.
4. **Final integration:** ensure all 5 agents' outputs compile together; one
   build across all 3 Xcode targets.

---

## Caveats

- Live-tested surfaces (the ones the user was just testing on Siri) get
  priority — Agent Y fixes layout issues flagged in "no links, funky layout".
- The JSX `StatusBar` includes the developer-y `memory · verbosity ·
  gemini-2.5-flash` readout. Since user pivoted toward warmth but then
  explicitly said "follow the exact extracted design", keep the dev row
  in the macOS version (it's in the committed artifact) but consider hiding
  it on iOS where space is constrained.
- The "warm pivot" copy changes (plainspoken tool calls, trust strip, plan
  cards) are NOT applied per user direction. Stick to the committed JSX
  copy: "Ask me anything…", `search_files` as tool name, "Thinking…", etc.
- SVG assets (`logo.svg`, `mark.svg`) copied to
  `ui/AIAgentUI/Resources/DesignAssets/` — in production SF Symbols are the
  actual icons, the SVGs are for reference / potential asset-catalog use.
