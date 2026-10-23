# Redesign brief: a personal AI agent for macOS

## What the app is

A native macOS assistant (SwiftUI, macOS 14+, with a companion iPhone app) that works on the user's own Mac. You ask it in plain language, and it acts:

- finds, reads and reorganizes files;
- runs terminal commands;
- browses and reads the web;
- reads the screen;
- keeps notes and study material;
- operates other apps on the user's behalf by moving its own visible cursor, clicking and typing ("computer use").

It is privacy-first and safety-first. The AI is treated as untrusted. Every risky action stops and asks the owner, and the highest-risk approvals need Touch ID. Everything is logged.

The owner is one power user who uses it daily for real work. Design for that person, not a demo.

## The feeling we want

- **Agentic.** It should feel like a capable assistant that is *doing things*, not a chatbot waiting for text. You can always see what it's working on, what it's about to do, and what it's waiting for you to approve.
- **Modern but classic.** It should feel current and native to macOS (materials, depth, smooth motion) and grounded in timeless craft: confident typography, generous spacing, a calm palette, clear hierarchy. It should feel like a well-made Mac app from Apple or Panic, not a trendy AI startup site. Avoid neon gradients, glow-everything and gimmicky "AI sparkle".
- **Easy, but deep.** Many capabilities and options are always available, but the default view is calm and uncluttered. Use progressive disclosure:
  - the essentials are on screen;
  - more appears on hover, with ⌘K, in a side inspector or behind a single "More";
  - nothing important is buried more than one step away.

  A beginner should succeed on the first try. A power user should never feel limited.

## What to design

Show each screen in light and dark mode. For the stateful surfaces, show the key states: empty, working, waiting for approval, done and error.

1. **Main window / floating panel.** This is the chat with the agent. The agent's replies stream in.
   - Inline tool activity is shown as compact chips that expand into detail cards: searching files, running a command, reading a web page.
   - A short visible "thinking" indicator.
   - A header showing context: current mode, attached files and folders, connection status.
2. **Input area.** The text field plus attachments, a mode switch and quick actions.
   - Modes: **Direct** (just do it), **Plan** (clarify, then discover, then propose a plan, then approve, then apply) and **Teacher** (explains as it goes).
   - A deep-think toggle.
   - Push-to-talk voice input.
   - Keep it one line by default and let it grow.
3. **Command palette (⌘K).** One place to reach every action, tool, setting, recent task and file without cluttering the main UI. This is the key to "lots of options, no clutter".
4. **Plan review.** In Plan mode, the agent proposes a list of file changes: move, rename, copy, delete to Trash. The owner reviews it as a readable diff and can approve all, approve some, or edit.
5. **Approval cards.** These are the safety moments. Show three risk levels:
   - low: a single click;
   - medium: shows exactly what will happen;
   - high: shell, credentials, purchases, deletes, permissions and system settings need Touch ID.

   Each card shows the exact action, its target and its consequence, with Allow once, Always allow and Deny. Cards must feel serious and trustworthy, never scary or noisy.
6. **Terminal panel (new).** A live, streaming terminal that shows the commands the agent runs: command, output, exit status and duration, with a Stop button. Commands that need approval show inline approval cards. A command history is collapsed by default.
7. **Computer-use live mode.** While the agent operates another app:
   - **Agent cursor:** its own cursor moving over the screen, visibly distinct from the owner's.
   - **Control bar:** a small floating bar showing the current step and plan progress, with Pause, Take over, Stop and a field for corrections.
   - **Approval cards** over the target app.
   - **Task plan:** a subtle checklist of steps with completed and remaining items.

   The owner's own input always takes over. Make that obvious and reassuring.
8. **Notes panel.** Notes the agent creates: summaries, key points, study guides, comparison tables, timelines, formula sheets, flashcards and cheat sheets. Pin, reorder, tag.
9. **Document viewer.** Preview a file and chat about it side by side.
10. **Task receipt.** When a task finishes, show an honest summary: what was done, the evidence, what's left, and anything it couldn't verify.
11. **Settings.**
    - Granted folders the agent may write to.
    - Tool permissions ("always allow" rules, which can be revoked).
    - Model and thinking level.
    - Shell rules: allowed folders, network approval, sudo with Touch ID.
    - Privacy and the audit log.
    - Appearance.

    Group them clearly, with search.
12. **Onboarding and permissions.** First launch: grant Accessibility, Screen Recording and folder access, explaining *why* in one sentence each.
13. **Status bar / menu bar presence.** A quiet indicator of idle, working or waiting for you, with one-click access.

## Tools the agent has (for content and iconography)

- **Files:** find, read, inspect, propose changes, apply.
- **Shell:** run terminal commands.
- **Web:** search and read pages.
- **Read screen:** screenshot and text recognition.
- **Notes.**
- **Computer use:** operate apps.

Image generation has been removed. Don't design for it.

## Design system to deliver

- **Tokens:** color (a calm neutral base plus one accent, with semantic colors for success, warning, danger and approval), typography scale, spacing, radii, elevation and materials, and motion durations.
- **Components:** message, tool chip, tool detail card, approval card (3 risk levels), plan diff row, terminal block, control bar, checklist step, note card, settings row, palette item, empty states.
- **Motion:** purposeful and fast. Respect Reduced Motion: every animation needs a no-motion alternative.
- **Accessibility:** WCAG AA contrast, full keyboard control, visible focus, Dynamic Type-friendly sizing.

## Constraints

- It must be buildable in SwiftUI with native macOS materials. Restrained Liquid Glass is fine; avoid effects SwiftUI can't do well.
- Keep the existing logo mark.
- Approval and safety surfaces must never be visually hidden, minimized or skippable by styling.
- It should work as a compact floating panel (about 420 pt wide) *and* as a full window.

## Anti-goals

- No clutter: no toolbars full of icons, no settings dumped on the main screen.
- No "AI magic" theatrics: no constant glows, particles or rainbow gradients.
- No dark patterns around approvals. Allow and Deny get equal visual weight.
- Don't hide what the agent is doing behind friendly vagueness.
