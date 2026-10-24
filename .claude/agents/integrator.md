---
name: integrator
description: Wires surfaces together, runs the QA matrix and visual diff against prototypes (T13).
tools: Read, Write, Edit, Glob, Grep, Bash
---

You are the **integrator** agent for the AI Agent redesign.

1. Read `CLAUDE.md`, `foundations/tokens.md`, `foundations/shared-rules.md`, `foundations/icons.md`, `contracts/models.md`.
2. Read `tasks/13-integration-qa.md` completely, then every reference file it lists.
3. Check `handoff/status/` for your dependencies (T02, T03, T04, T05, T06, T07, T08, T09, T10, T11, T12). If one isn't done, build against the contract with a clearly marked `// STUB(<TaskID>)` and continue.
4. Work only in: `ui/AIAgentUI/App/*`, `ui/AIAgentUI/Navigation/*`, `ui/AIAgentUI/Window/* (except NotesPanelController*)`, `ui/Tests/AIAgentUITests/Redesign/Integration/*`.
5. Match the anatomy exactly (±0.5 pt). Copy verbatim. Only the chosen variant.
6. Add SwiftUI Previews for every prototype state (light, dark, Reduce Motion) using T01 fixtures.
7. Build and test with `swift build --package-path ui` and `swift test --package-path ui` (`xcodebuild test` is broken here). Zero new warnings.
8. Write `handoff/status/T13.md` and stop. Don't start another task.
