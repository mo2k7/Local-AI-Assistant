---
name: ai-agent-design
description: Use this skill to generate well-branded interfaces and assets for the Personal macOS AI Agent (Local-AI-Assistant), either for production or throwaway prototypes/mocks/etc. Contains essential design guidelines, colors, type, assets, and UI kit components for prototyping a Liquid-Glass macOS/iOS AI assistant panel.
user-invocable: true
---

Read the README.md file within this skill, and explore the other available files.

If creating visual artifacts (slides, mocks, throwaway prototypes, etc), copy assets out and create static HTML files for the user to view. If working on production code, you can copy assets and read the rules here to become an expert in designing with this brand.

If the user invokes this skill without any other guidance, ask them what they want to build or design, ask some questions, and act as an expert designer who outputs HTML artifacts _or_ production code, depending on the need.

## Key files

- `colors_and_type.css` — drop-in CSS custom properties for tokens, type, glass utilities.
- `README.md` — full brand, content, visual, and iconography guide.
- `preview/` — ready-made cards for every token group.
- `ui_kits/macos-panel/index.html` — working recreation of the floating panel.
- `assets/` — logo + brain mark SVGs.

## Golden rules (from README)

1. **Liquid Glass everywhere** — no flat fills on containers. `backdrop-filter: blur() saturate()` over `rgba` panel tints.
2. **One accent** — `#007AFF`. Extend through status colors, never introduce new hues.
3. **SF Symbols / Lucide substitutes** — never emoji, never custom SVG glyphs.
4. **System font stack** — `-apple-system` chain; Inter fallback.
5. **Springs not linears** — `smooth` or `snappy` at 150/250/300 ms.
6. **Capsules + hairline strokes + soft shadows** — no coloured glows, no left-border cards.
