# Handoff: AI Agent redesign (macOS), multi-agent build package

## Overview
A full redesign of the **Personal macOS AI Agent** app (repo `mo2k7/Local-AI-Assistant`, SwiftUI target `ui/AIAgentUI`): floating panel, composer, command palette, plan review, approval cards, terminal, computer use, notes, document viewer, task receipts, settings and first-run setup. Twelve surfaces were explored with 2–3 options each; one was chosen per surface. This package splits the build into 14 tasks for parallel Claude Code subagents.

## About the design files
Everything in `design/` is a **design reference built in HTML**: clickable prototypes showing exact look and behaviour. It is **not production code**. Recreate it natively in the existing SwiftUI codebase using its patterns (`BlueTheme.swift`, `LiquidGlassStyle.swift`, existing ComputerUse/Live views). Do not ship or embed the HTML.

## Fidelity
**High fidelity.** Final colors, type, spacing, radii, copy, states and motion. Rebuild pixel-exact (1 CSS px = 1 pt, ±0.5 pt). Light theme is primary; dark is fully specified.

## Start here
1. Copy this folder's contents to the **repo root** (`CLAUDE.md`, `.claude/`, `tasks/`, `foundations/`, `contracts/`, `reference/`, `design/`, `handoff/`). If the repo already has a `CLAUDE.md`, append this one under a `## Redesign` heading.
2. In Claude Code: `/build-wave 0` → review and merge → `/build-wave 1` → … → `/build-wave 3`. Or run one task: `/build-task T05`.
3. To view prototypes: `cd design/components && python3 -m http.server 8000`, open `http://localhost:8000/13%20Handoff.dc.html` (all chosen surfaces with specs) or any `NN … .dc.html` page. A local server is required; components load siblings by URL.

## Package map
| Path | What |
|---|---|
| `CLAUDE.md` | Rules every agent follows + the approved decisions |
| `ORCHESTRATION.md` | Waves, dependencies, ownership, merge order, status protocol |
| `.claude/agents/*.md` | 14 subagent definitions (one per task) |
| `.claude/commands/` | `/build-wave`, `/build-task`, `/visual-diff` |
| `tasks/NN-*.md` | One work package per agent: decision, spec, interfaces, references, acceptance |
| `tasks/_index.json` | Machine-readable task graph |
| `foundations/tokens.md` | Exact light/dark values, derived color formulas, type, shape, motion, verbatim base CSS |
| `foundations/shared-rules.md` | 10 non-negotiable rules + interaction constants |
| `foundations/icons.md` | Prototype glyph key → SF Symbol |
| `contracts/models.md` | Shared Swift types, event stream, receipt sentence grammar |
| `reference/<C>.anatomy.md` | Mechanically extracted element tree, every inline style verbatim |
| `reference/<C>.copy.md` | Every user-facing string, verbatim |
| `reference/<C>.logic.md` | Props, state, static data, full behaviour source |
| `design/components/` | The runnable prototypes (component files + surface pages 01–13) |
| `handoff/status`, `handoff/requests` | Agents write results and cross-lane requests here |

## Screens
| # | Surface | Chosen | Component (variant) | Task |
|---|---|---|---|---|
| 01 | Main Panel | 2a Live log | `TimelinePanel v2 (live)` | T02 |
| 02 | Input Area | 1b Controls under the text | `Composer` | T02 |
| 03 | Command Palette | 1b Preview beside the panel | `Palette (b)` | T03 |
| 04 | Plan Review | 1b Folders, list and inspector | `PlanReview (b)` | T04 |
| 05 | Approval Cards | 1b Header band and table | `ApprovalCard (b)` | T05 |
| 06 | Terminal Panel | 1b Command list and output | `TerminalPanel (b)` | T06 |
| 07 | Computer Use | 1b Bar with correction field | `ComputerUse (b)` | T07 |
| 08 | Notes Panel | 1b List and reader side by side | `NotesPanel (b)` | T08 |
| 09 | Document Viewer | 1a Page links | `DocViewer (a)` | T09 |
| 10 | Task Receipt | 1b One sentence, details in tabs | `Receipt (b)` | T10 |
| 11 | Settings | 1a By setting type | `Settings (a)` | T11 |
| 12 | First Run | 1a Setup window, step by step | `Onboarding (a) + SetupRows` | T12 |
| 13 | Design system handoff | — | `13 Handoff.dc.html` | reference |

Per-screen layout, components, states, interactions, motion and SwiftUI notes are in the task files; exact measurements are in `reference/`.

## Design tokens
See `foundations/tokens.md` (complete). Key values: accent `#007AFF` / dark `#0A84FF`; warning `#FF9500`; danger `#FF3B30`; success `#34C759`; tool `#AF52DE`; idle `#8E8E93`. Radii 20 (panel) · 12 (window, card) · 10 (rows, menus) · 7 (buttons) · 5–6 (small). Durations 150 / 250 / 300 ms.

## Assets
No images. Icons: SF Symbols (prototypes use Lucide-style stand-ins; mapping in `foundations/icons.md`). Fonts: system SF Pro and SF Mono. Sample data: `design/components/notes-data.js`, `doc-data.js`, plus inline fixtures in each component's logic.

## Substitutions in the prototypes
- Lucide-style glyphs stand in for SF Symbols.
- CSS `backdrop-filter` stands in for `.ultraThinMaterial` / `.thinMaterial`.
- Touch ID, System Settings, notifications and Finder are simulated with short delays.
- Previews are fixed size; the real panel resizes from 300 × 400.
