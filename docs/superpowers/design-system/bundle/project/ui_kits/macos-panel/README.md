# macOS Floating Panel — UI Kit

High-fidelity HTML/React recreation of the AI Agent's primary surface: a frosted NSPanel that sits over the desktop, 400 × 600 px at rest, edge-snappable, hidden titlebar.

## Components (JSX)

- `AmbientHeader.jsx` — 48 pt header with brain ring, session title, Notes/Clear/Menu buttons.
- `WelcomeView.jsx` — greeting + mode picker (Direct / Plan / Teacher) + suggestion chips.
- `MessageList.jsx` — user + assistant bubbles, tool-call cards, status pills.
- `Composer.jsx` — auto-growing input field with paperclip + send + keyboard hints.
- `StatusBar.jsx` — bottom bar: `Ephemeral · Concise · gemini-2.5-flash`.
- `Panel.jsx` — wraps everything in the Liquid Glass shell.

## Screens demonstrated in `index.html`

1. **Welcome / empty state** — morning greeting, mode chips, suggestions.
2. **Asking** — user bubble, thinking pill, streaming assistant bubble.
3. **Tool execution** — `search_files` running, then complete.
4. **Session switcher** popover.

## Fidelity notes

Source of truth: `ui/AIAgentUI/Views/MainPanelView.swift`, `WelcomeView.swift`, `InputField.swift`, `AmbientAppIcon.swift`. All measurements (header 48 pt, input radius 12, panel radius 20, composer padding 12, etc.) lifted directly from the Swift source. Materials use `backdrop-filter` as the web analogue of `ultraThinMaterial`.

Icons: Lucide substitutes for SF Symbols (documented in root README).
