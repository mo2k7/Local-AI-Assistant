# AI Agent Design System

A design system for **Personal macOS AI Agent** — a privacy-first, autonomous file-management assistant with a native Swift floating panel on macOS and a companion iOS client.

## Product Context

The app is a floating, edge-snappable panel that sits on your desktop and executes natural-language file commands via Google Gemini. It is visually defined by Apple's **Liquid Glass** material language: ultra-thin blurred backgrounds, soft highlights, tight radii, and a single blue accent that modulates through **status colors** (idle grey → thinking blue → tool-call purple → streaming green → error red).

**Three execution modes** — Direct, Plan, Teacher — each with their own tint and suggestion chips.

### Products represented

| Surface | Path | Notes |
|---|---|---|
| macOS floating panel | `ui/AIAgentUI/` (SwiftUI) | Primary surface. Frosted NSPanel with hidden titlebar. |
| iOS companion | `ui/AIAgentUI/` (iOS target) | Same codebase, different window chrome. |
| Agent host backend | `agent_host/` (Python) | Headless — no UI. |

### Sources used

- **Repo:** https://github.com/mo2k7/Local-AI-Assistant (branch `main`)
- **Primary style files:** `ui/AIAgentUI/Views/Styles/BlueTheme.swift`, `LiquidGlassStyle.swift`
- **Key views:** `MainPanelView`, `WelcomeView`, `InputField`, `AmbientAppIcon`, `StatusIndicator`, `ToolCallCard`

## Index

- `colors_and_type.css` — all design tokens as CSS custom properties.
- `assets/` — logo, brain mark.
- `preview/` — Design-System-tab cards (type, colors, spacing, components, brand).
- `ui_kits/macos-panel/` — high-fidelity clickable recreation of the floating panel.
- `SKILL.md` — Agent-Skills-compatible entry point.

---

## Content Fundamentals

- **Voice:** calm, direct, second-person ("Ask me anything…"). Status lines are terse, present-tense participles — *Thinking*, *Calling tool*, *Streaming*.
- **Greeting:** time-aware — "Good morning / afternoon / evening / Hello".
- **Casing:** Title Case for buttons, menu items, section headings ("Rename Session", "Clear Messages", "Deep Think"). Sentence case in body copy and descriptions.
- **Keyboard hints:** inline with Unicode glyphs, no brackets — `⏎ Send · ⇧⏎ Newline`, `Cmd+Shift+N`.
- **Pronouns:** "you" to the user; the agent refers to itself as "AI Agent" in the header but never uses "I" in the UI chrome.
- **Emoji:** **never**. All iconography is SF Symbols.
- **Microcopy examples:**
  - Placeholder: *"Ask me anything…"*
  - Menu labels: *"Switch Session", "Manage Sessions", "Memory: Ephemeral", "Verbosity: Concise"*
  - Confirmation title: *"Approve Destructive Operation"*
  - Error toast: *"Request Timed Out" / "Connection lost"*
  - Suggestions: short imperative prompts per mode (Direct / Plan / Teacher).
- **Numbers:** live timers use monospaced digits (`0.4s`, `1:02.3`).

---

## Visual Foundations

- **Colors.** One accent — `#007AFF` primary blue — extended through a 4-step family (secondary `#5AC8FA`, dark `#0A84FF`, light `#E1F0FF`). Status is a second axis: idle grey, connecting cyan, thinking blue, tool-call purple, streaming green, error red, success green. No brand palette beyond this.
- **Typography.** 100% Apple system stack: `-apple-system` / `SF Pro Text` / `SF Pro Display`, with **SF Mono** for timers, argument keys, session IDs, and code. No custom webfonts. Inter is the cross-platform substitute on non-Apple browsers. Sizes follow SwiftUI system font roles: `headline 17`, `subheadline 13`, `caption 11`, `caption2 10`, `body 15`.
- **Backgrounds.** Never flat. Every surface is a **frosted material** (`ultraThinMaterial` / `thinMaterial` / `regularMaterial`) layered over a top-leading → bottom-trailing glass highlight gradient. No imagery, no illustrations, no patterns. The *only* decorative gradient is a radial tint under the welcome illustration.
- **Animation.** Everything uses `Animation.smooth` or `.snappy` springs at **150ms / 250ms / 300ms / 500ms**. Breathing effects (pulse, scale 1.0 → 1.15, opacity 0.7 → 1.0) on busy states. Angular-gradient rotating ring for streaming. Respect `prefers-reduced-motion`.
- **Hover.** Background opacity bumps (0.06 → 0.12 on suggestion chips; 0.42 → full on icon buttons). Never scale or translate on hover — only fill/stroke opacity.
- **Press.** Scale `0.98` + slightly stronger fill (`0.7 → 0.9`). Always `fast` (150ms).
- **Borders.** Hairline 0.5–1 px, `separatorColor @ 10–28%` depending on depth. Focus = **2 px primary-blue @ 52%** stroke.
- **Shadows.** Three depth levels (`base`, `surface`, `floating`) — Y-offset 5 / 9 / 12 px, radius 10 / 18 / 22 px, black @ 16–32%. Always downward, never coloured.
- **Capsules vs gradients.** Inline badges (mode tag, "Active" pill, status chip) are **capsules with tinted fill @ ~14%** and same-color text at full opacity. No protection gradients.
- **Transparency & blur.** Backdrop-filter is the defining motif. All containers sit over a blurred view of whatever is behind them; stroke + shadow provide the only edge. Never solid-fill a panel.
- **Imagery.** None. The only "image" is the animated Canvas welcome illustration (radiating rings around an SF Symbol).
- **Corner radii.** `8 / 12 / 20` — tags & inputs / cards & bubbles / panel shell.
- **Cards.** `background: .thinMaterial`, `radius: 12`, `stroke: glassStroke @ 18%`, `shadow: 0 5 10 rgba(0,0,0,0.16)`. That's it.
- **Layout.** 400 × 600 px ideal panel, 300 × 400 min, uncapped max. Vertical stack: header (48 pt) · scrollable content · input (auto-growing 34 → 260 pt). Safe-area insets on iOS for the Dynamic Island.
- **Depth rule.** Base shell = deepest blur, biggest shadow. Cards inside = middle. Interactive chips / popovers = lightest blur, sharpest stroke. Never invert this.

---

## Iconography

- **System:** **Apple SF Symbols** exclusively, rendered via `Image(systemName:)`. Weight `.medium` or `.semibold`, size 10–20 pt.
- **No custom SVG icons in the codebase.** Every glyph you see — `brain`, `wrench.and.screwdriver`, `checkmark.circle.fill`, `paperclip`, `arrow.up`, `ellipsis.circle`, `note.text`, `gearshape`, `xmark.octagon.fill`, `hand.raised.fill`, `list.bullet.clipboard`, `memorychip`, `cpu`, `sparkles`, `globe`, `lock.shield` — is an SF Symbol.
- **Web substitution:** since SF Symbols are not web-licensed for redistribution, the preview cards and UI kit use **[Lucide](https://lucide.dev)** as the closest structural match (same stroke weight, rounded joins, similar silhouettes). This is a **flagged substitution** — ask the user for SF Symbol exports if pixel fidelity is required.
- **Logo:** the app ships no formal logo — the app icon is a rendered `brain` glyph inside an ambient glow ring (`AmbientAppIcon.swift`). `assets/logo.svg` is a design-system reproduction of that treatment.
- **Emoji:** **never used**.
- **Unicode glyphs:** used sparingly for keyboard hints (`⏎`, `⇧`, `⌘`, `·`).

---

## Caveats & substitutions

- **SF Symbols → Lucide** for web rendering (see Iconography).
- **SF Pro → -apple-system chain** natively; **Inter** on non-Apple browsers. No webfont file is shipped — Apple's chain resolves at OS level.
- **Liquid Glass material** approximated in CSS via `backdrop-filter: blur() saturate()`. Exact rendering is OS-level; the CSS is a high-fidelity visual match, not a pixel-perfect reproduction.
