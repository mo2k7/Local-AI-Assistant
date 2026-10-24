# Design tokens (exact)

Source of truth: `ui/AIAgentUI/Views/Styles/BlueTheme.swift` and `LiquidGlassStyle.swift` in **mo2k7/Local-AI-Assistant** (`main`). The prototypes resolve every color through the CSS custom properties below. **1 CSS px = 1 pt.**

## 1. Runtime theme values used by every prototype

The prototypes override the base stylesheet with these two sets (light is primary). Build `Theme.light` / `Theme.dark` from exactly these values; where a SwiftUI system color matches (e.g. `#007AFF` = `Color.accentColor`/`.blue`), prefer the system color so it adapts.

| Token | Light | Dark |
|---|---|---|
| `--fg-1` | `rgba(0,0,0,.85)` | `rgba(255,255,255,.92)` |
| `--fg-2` | `rgba(0,0,0,.6)` | `rgba(235,235,245,.66)` |
| `--fg-3` | `rgba(0,0,0,.3)` | `rgba(235,235,245,.3)` |
| `--panel-bg` | `rgba(246,246,248,.8)` | `rgba(34,34,37,.78)` |
| `--card-bg` | `rgba(255,255,255,.66)` | `rgba(66,66,70,.5)` |
| `--input-bg` | `rgba(255,255,255,.9)` | `rgba(44,44,47,.9)` |
| `--hover-bg` | `rgba(0,122,255,.08)` | `rgba(10,132,255,.16)` |
| `--glass-stroke` | `rgba(60,60,67,.2)` | `rgba(255,255,255,.13)` |
| `--glass-highlight` | `rgba(255,255,255,.4)` | `rgba(255,255,255,.07)` |
| `--primary-blue` | `#007AFF` | `#0A84FF` |
| `--success` | `#34C759` | `#30D158` |
| `--warning` | `#FF9500` | `#FF9F0A` |
| `--danger` | `#FF3B30` | `#FF453A` |
| `--status-idle` | `#8E8E93` | `#98989D` |
| `--status-thinking` | `#007AFF` | `#0A84FF` |
| `--status-tool-call` | `#AF52DE` | `#BF5AF2` |
| `--status-streaming` | `#34C759` | `#30D158` |
| `--status-complete` | `#34C759` | `#30D158` |
| `--depth-base-shadow` | `0 12px 32px rgba(0,0,0,.22)` | `0 18px 44px rgba(0,0,0,.55)` |
| `--depth-surface-shadow` | `0 2px 8px rgba(0,0,0,.07)` | `0 3px 10px rgba(0,0,0,.3)` |
| `--depth-floating-shadow` | `0 9px 24px rgba(0,0,0,.16)` | `0 12px 28px rgba(0,0,0,.5)` |
| `--depth-surface-stroke` | `rgba(60,60,67,.14)` | `rgba(255,255,255,.1)` |
| `--depth-floating-stroke` | `rgba(60,60,67,.22)` | `rgba(255,255,255,.16)` |

Desk background behind windows in previews only (not shipped): light `linear-gradient(160deg,#E7EAF0,#C9D0DB)`, dark `linear-gradient(160deg,#2B2F37,#141519)`.

## 2. Derived colors (formulas used everywhere)

| Name | Formula | SwiftUI |
|---|---|---|
| Tint fill | `color-mix(in srgb, C P%, transparent)` — P is 8–16 (band 8–10, chip/capsule 12–16, icon disc 14–16, selection 12) | `C.opacity(P/100)` |
| Tinted ink (text on tint) | `color-mix(in srgb, C 72%, var(--fg-1))` (DocViewer, ComputerUse use 75%) | `C.mix(with: .primary, by: 0.28)` (macOS 15) or precomputed asset color |
| Neutral button fill | `color-mix(in srgb, var(--fg-1) 7%, transparent)` (6% for small 22–26pt buttons) | `Color.primary.opacity(0.07)` |
| Segmented track | `color-mix(in srgb, var(--fg-1) 7%, transparent)`, padding 2–3, radius 7–9 | custom `SegmentedPill` |
| Selected segment | `background: var(--input-bg); box-shadow: 0 1px 2px rgba(0,0,0,.12–.14)` | `.background(.background, in: RoundedRectangle(5)).shadow(.black.opacity(0.13), radius: 1, y: 1)` |
| Hairline | `0.5px solid var(--glass-stroke)`; inner row dividers `0.5px solid var(--depth-surface-stroke)` | `Divider()` / `.stroke(.separator, lineWidth: 0.5)` |
| Not-run / empty track | `color-mix(in srgb, var(--fg-1) 12%, transparent)` | `Color.primary.opacity(0.12)` |
| Glass shell fill | `linear-gradient(135deg, var(--glass-highlight), rgba(255,255,255,0) 50%), var(--panel-bg)` + `backdrop-filter: blur(30px) saturate(180%)` | `.background(.ultraThinMaterial)` + top-leading highlight overlay |

## 3. Status and risk

| Meaning | Token | Light | Dark | Used for |
|---|---|---|---|---|
| Low risk / thinking / accent | `--primary-blue` | #007AFF | #0A84FF | links, focus, selection, LOW band |
| Medium risk / warning | `--warning` | #FF9500 | #FF9F0A | MEDIUM band, skipped, waiting cursor |
| High risk / danger | `--danger` | #FF3B30 | #FF453A | HIGH band, failed, can't undo |
| Success | `--success` | #34C759 | #30D158 | done, granted, Succeeded |
| Tool call | `--status-tool-call` | #AF52DE | #BF5AF2 | tool activity, Computer Use tile |
| Idle / paused / stopped | `--status-idle` | #8E8E93 | #98989D | Stopped by You, paused cursor |

Risk is **always** color + CAPS label (`LOW`/`MEDIUM`/`HIGH`, 700 10.5pt, tracking +0.5) + icon (`lock.shield` / `exclamationmark.triangle` / `touchid`). High always adds Touch ID inline.

## 4. Typography (exact sizes used in prototypes)

Font: system (SF Pro). Mono: SF Mono (`.monospaced()`). Numbers that tick use `.monospacedDigit()`.

| Role | CSS | SwiftUI |
|---|---|---|
| Window title / hero | 700 22px/1.2, tracking -0.3 | `.system(size: 22, weight: .bold)` |
| Receipt window title | 600 20px/1.15, tracking -0.2 | size 20 semibold |
| Greeting | 700 19px/1.2 | size 19 bold |
| Panel / pane title | 700 15px/1 · 600 14px/1 | 15 bold · 14 semibold |
| Row title | 600 13–13.5px/1.25 | 13 semibold |
| Body / rows | 500 13px/1.3–1.5 | 13 medium |
| Secondary body | 500 12–12.5px/1.4–1.5 | 12 medium, `.secondary` |
| Button label | 600 12px/1 (11.5 small, 12.5 large) | 12 semibold |
| Caption / meta | 500 11–11.5px/1.25–1.35 | 11 medium |
| CAPS label | 700 10–10.5px/1, tracking .4–.5 | 10.5 bold, `.tracking(0.5)` |
| Mono command / path | 500 11.5–12px/1.4 SF Mono | 11.5 `.monospaced()` |
| Mono timer | 500 11–11.5px SF Mono | `.monospacedDigit()` |

## 5. Shape, spacing, depth

| Element | Radius | Height | Shadow |
|---|---|---|---|
| Floating panel shell | 20 | 600 ideal (min 400) × 400 (min 300) | `--depth-base-shadow` |
| Window (Plan, Terminal, Doc, Receipt, Settings, Setup) | 12 | per surface | `--depth-base-shadow` |
| Card in timeline | 12 | — | `--depth-surface-shadow` |
| Grouped row container | 10 | rows ≥ 34 (44 for form rows) | none, 0.5 stroke |
| Popover / menu | 10 | items 28 | `--depth-floating-shadow` |
| Sheet (Touch ID, confirm) | 14 | — | `--depth-floating-shadow` |
| Notification card | 16 | — | `--depth-floating-shadow` |
| Button | 7 | 28 (default), 30 (sheet/setup footer), 32 (key field) | none |
| Small button | 6 | 22–26 | none |
| Text field | 7–8 | 28 (search), 32 (key) | none |
| Capsule badge | 9–12 | 18–24 | none |
| Status dot | 50% | 6–8 | none |
| Icon tile (Settings sidebar) | 5 | 20 | none |

Spacing scale: 4 · 8 · 12 · 16 · 24 (+ 2/3/5/6/7/9/10/14 used locally, listed verbatim in each anatomy file). Panel header 48pt; window title bar 52pt; Setup window title bar 46pt.

## 6. Motion

| Name | Duration / curve | SwiftUI |
|---|---|---|
| Hover | 150ms ease, fill/stroke opacity only | `.animation(.easeOut(duration: 0.15))` |
| Press | 150ms, scale 0.98 | `.scaleEffect(pressed ? 0.98 : 1)` |
| Segment / toggle | 150ms snappy `cubic-bezier(.2,.8,.2,1)` | `.snappy(duration: 0.15)` |
| Rise in (nodes, cards, inline editors, menus) | 200–250ms `cubic-bezier(.2,.8,.2,1)`, translateY 4–5 → 0 + fade | `.smooth(duration: 0.25)` + `.transition(.move(edge:.top).combined(with:.opacity))` offset 4 |
| Sheet / popover pop | 250ms, scale 0.96 → 1 + fade | `.spring(response: 0.25, dampingFraction: 0.9)` |
| Notification slide | 300ms, translateX 28 → 0 | `.transition(.move(edge: .trailing))` |
| State cross-fade | 300ms | `.contentTransition(.opacity)` |
| Flash ring (rule, passage) | 1.4s ease-out ×2, `0 0 0 3px rgba(0,122,255,.5)` → 0 | `.overlay(ring).animation(.easeOut(duration: 1.4).repeatCount(2))` |
| Spinner | 0.8s linear infinite | `ProgressView().controlSize(.small)` |
| Breathing dot | scale 1 → 1.15, opacity .7 → 1 | `.symbolEffect(.pulse)` or repeatForever |

**Reduce Motion** (`@Environment(\.accessibilityReduceMotion)`): every move/scale becomes a 150ms opacity fade; loops stop; auto-scroll jumps instead of animating.

## 7. Base stylesheet (verbatim)

```css
/* =========================================================================
   AI Agent Design System — Colors & Type
   Source of truth: ui/AIAgentUI/Views/Styles/BlueTheme.swift
   Product: Personal macOS AI Agent (Local-AI-Assistant)
   ========================================================================= */

:root {
  /* --------------------------------------------------------------------
     COLORS — PRIMARY BLUE FAMILY
     Apple HIG-aligned with custom liquid-glass accents
     -------------------------------------------------------------------- */
  --primary-blue:   #007AFF;   /* Default accent / links / primary actions */
  --secondary-blue: #5AC8FA;   /* Highlights, connecting state, ambient */
  --dark-blue:      #0A84FF;   /* Pressed / active states */
  --light-blue:     #E1F0FF;   /* Subtle washes, selected row fills */

  /* --------------------------------------------------------------------
     SEMANTIC — STATUS COLORS
     Used by AmbientAppIcon ring, StatusIndicator, ToolCallCard border
     -------------------------------------------------------------------- */
  --status-idle:        #8E8E93;   /* gray */
  --status-connecting:  #5AC8FA;   /* secondary blue */
  --status-thinking:    #007AFF;   /* primary blue */
  --status-tool-call:   #AF52DE;   /* purple — tool activity */
  --status-streaming:   #34C759;   /* green — live tokens */
  --status-error:       #FF3B30;   /* red */
  --status-complete:    #34C759;   /* green */

  --success: #34C759;
  --warning: #FF9500;
  --danger:  #FF3B30;
  --info:    #5856D6;

  /* --------------------------------------------------------------------
     TEXT — macOS label hierarchy (light)
     -------------------------------------------------------------------- */
  --fg-1: rgba(0, 0, 0, 0.85);   /* textPrimary  — headlines, body */
  --fg-2: rgba(0, 0, 0, 0.55);   /* textSecondary — captions, labels */
  --fg-3: rgba(0, 0, 0, 0.30);   /* textTertiary — hints, placeholders */
  --fg-inverted: #FFFFFF;

  /* --------------------------------------------------------------------
     SURFACES — the Liquid Glass stack
     Real rendering uses SwiftUI .ultraThinMaterial / .thinMaterial / .regularMaterial
     Web fallback uses blurred semi-transparent layers below.
     -------------------------------------------------------------------- */
  --panel-bg:       rgba(246, 246, 248, 0.78);  /* windowBackgroundColor @ 75% */
  --card-bg:        rgba(255, 255, 255, 0.62);  /* controlBackgroundColor */
  --input-bg:       rgba(255, 255, 255, 0.88);  /* textBackgroundColor */
  --hover-bg:       rgba(0, 122, 255, 0.08);    /* hover wash */

  --glass-stroke:   rgba(60, 60, 67, 0.22);     /* separatorColor @ 35% */
  --glass-highlight: rgba(255, 255, 255, 0.20); /* top inner gradient */
  --glass-shadow:   rgba(0, 0, 0, 0.20);

  /* Ambient glow (brain-icon ring in header) */
  --ambient-glow:        rgba(0, 122, 255, 0.25);
  --ambient-glow-active: rgba(90, 200, 250, 0.40);

  /* --------------------------------------------------------------------
     DEPTH LAYERS — BlueTheme.swift DepthLevel
     -------------------------------------------------------------------- */
  --depth-base-stroke:    rgba(60, 60, 67, 0.10);
  --depth-base-shadow:    0 12px 22px rgba(0, 0, 0, 0.26);
  --depth-surface-stroke: rgba(60, 60, 67, 0.18);
  --depth-surface-shadow: 0 5px 10px rgba(0, 0, 0, 0.16);
  --depth-floating-stroke: rgba(60, 60, 67, 0.28);
  --depth-floating-shadow: 0 9px 18px rgba(0, 0, 0, 0.32);

  /* --------------------------------------------------------------------
     RADII — ThemeConstants
     -------------------------------------------------------------------- */
  --radius-xs:     4px;
  --radius-sm:     8px;   /* input fields, tags, small buttons */
  --radius-md:    12px;   /* cards, message bubbles, buttons */
  --radius-lg:    20px;   /* floating panel shell */
  --radius-pill: 999px;

  /* --------------------------------------------------------------------
     SPACING — ThemeConstants
     -------------------------------------------------------------------- */
  --space-xs:  4px;
  --space-s:   8px;
  --space-m:  12px;
  --space-l:  16px;
  --space-xl: 24px;

  /* --------------------------------------------------------------------
     PANEL DIMENSIONS
     -------------------------------------------------------------------- */
  --panel-min-w: 300px;
  --panel-w:     400px;
  --panel-min-h: 400px;
  --panel-h:     600px;

  /* --------------------------------------------------------------------
     MOTION — AnimationConstants
     -------------------------------------------------------------------- */
  --dur-fast:     150ms;
  --dur-standard: 300ms;
  --dur-slow:     500ms;
  --ease-smooth:  cubic-bezier(0.33, 1, 0.68, 1);
  --ease-snappy:  cubic-bezier(0.2, 0.8, 0.2, 1);

  /* --------------------------------------------------------------------
     TYPOGRAPHY — Apple system fallbacks
     SF Pro Display/Text is the design source; -apple-system chain renders
     it natively on Apple devices. Inter is the cross-platform substitute.
     -------------------------------------------------------------------- */
  --font-system: -apple-system, BlinkMacSystemFont, "SF Pro Text",
                 "SF Pro Display", "Inter", "Helvetica Neue", Arial, sans-serif;
  --font-mono:   ui-monospace, "SF Mono", "Menlo", "Cascadia Code",
                 "JetBrains Mono", Consolas, monospace;
  --font-rounded: "SF Pro Rounded", -apple-system, BlinkMacSystemFont,
                  "Inter", sans-serif;

  /* Type scale — mirrors SwiftUI system fonts at default Dynamic Type */
  --type-large-title: 700 34px/1.15 var(--font-system);
  --type-title-1:     600 28px/1.2  var(--font-system);
  --type-title-2:     600 22px/1.25 var(--font-system);
  --type-title-3:     600 20px/1.3  var(--font-system);
  --type-headline:    600 17px/1.35 var(--font-system);   /* "AI Agent" */
  --type-body:        400 15px/1.45 var(--font-system);
  --type-subheadline: 500 13px/1.4  var(--font-system);
  --type-footnote:    400 12px/1.4  var(--font-system);
  --type-caption:     500 11px/1.35 var(--font-system);   /* "activeSessionTitle" */
  --type-caption-2:   400 10px/1.3  var(--font-system);
  --type-code:        400 12px/1.5  var(--font-mono);
}

/* =========================================================================
   DARK MODE — macOS labelColor dark variant + material inversion
   ========================================================================= */
@media (prefers-color-scheme: dark) {
  :root {
    --fg-1: rgba(255, 255, 255, 0.92);
    --fg-2: rgba(235, 235, 245, 0.60);
    --fg-3: rgba(235, 235, 245, 0.30);

    --panel-bg: rgba(28, 28, 30, 0.78);
    --card-bg:  rgba(58, 58, 60, 0.55);
    --input-bg: rgba(44, 44, 46, 0.85);
    --hover-bg: rgba(10, 132, 255, 0.14);

    --glass-stroke:    rgba(255, 255, 255, 0.12);
    --glass-highlight: rgba(255, 255, 255, 0.06);
    --glass-shadow:    rgba(0, 0, 0, 0.55);

    --primary-blue: #0A84FF;  /* macOS uses brighter blue in dark mode */
  }
}

/* =========================================================================
   SEMANTIC SHORTHANDS
   ========================================================================= */
body, .ds-body       { font: var(--type-body);        color: var(--fg-1); }
.ds-h1               { font: var(--type-title-1);     color: var(--fg-1); }
.ds-h2               { font: var(--type-title-2);     color: var(--fg-1); }
.ds-h3               { font: var(--type-title-3);     color: var(--fg-1); }
.ds-headline         { font: var(--type-headline);    color: var(--fg-1); }
.ds-subheadline      { font: var(--type-subheadline); color: var(--fg-1); }
.ds-caption          { font: var(--type-caption);     color: var(--fg-2); }
.ds-caption-2        { font: var(--type-caption-2);   color: var(--fg-3); }
.ds-footnote         { font: var(--type-footnote);    color: var(--fg-2); }
.ds-code             { font: var(--type-code);        color: var(--fg-1); }
.ds-mono-digit       { font-variant-numeric: tabular-nums; font-feature-settings: "tnum"; }

/* =========================================================================
   GLASS UTILITIES — browser approximations of SwiftUI materials
   ========================================================================= */
.glass-base {
  background:
    linear-gradient(135deg, var(--glass-highlight), rgba(255,255,255,0) 60%),
    var(--panel-bg);
  backdrop-filter: blur(30px) saturate(180%);
  -webkit-backdrop-filter: blur(30px) saturate(180%);
  border: 1px solid var(--depth-base-stroke);
  border-radius: var(--radius-lg);
  box-shadow: var(--depth-base-shadow);
}
.glass-surface {
  background: var(--card-bg);
  backdrop-filter: blur(18px) saturate(160%);
  -webkit-backdrop-filter: blur(18px) saturate(160%);
  border: 0.8px solid var(--depth-surface-stroke);
  border-radius: var(--radius-md);
  box-shadow: var(--depth-surface-shadow);
}
.glass-floating {
  background: var(--card-bg);
  backdrop-filter: blur(22px) saturate(180%);
  -webkit-backdrop-filter: blur(22px) saturate(180%);
  border: 1px solid var(--depth-floating-stroke);
  border-radius: var(--radius-sm);
  box-shadow: var(--depth-floating-shadow);
}

```
