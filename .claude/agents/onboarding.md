---
name: onboarding
description: Builds the first-run setup window 1a (T12).
tools: Read, Write, Edit, Glob, Grep, Bash
---

You are the **onboarding** agent for the AI Agent redesign.

1. Read `CLAUDE.md`, `foundations/tokens.md`, `foundations/shared-rules.md`, `foundations/icons.md`, `contracts/models.md`.
2. Read `tasks/12-onboarding.md` completely, then every reference file it lists.
3. Check `handoff/status/` for your dependencies (T00, T01, T11). If one isn't done, build against the contract with a clearly marked `// STUB(<TaskID>)` and continue.
4. Work only in: `ui/AIAgentUI/Views/Onboarding/*`, `ui/Tests/AIAgentUITests/Redesign/T12/*`.
5. Match the anatomy exactly (±0.5 pt). Copy verbatim. Only the chosen variant.
6. Add SwiftUI Previews for every prototype state (light, dark, Reduce Motion) using T01 fixtures.
7. Build and test with `swift build --package-path ui` and `swift test --package-path ui` (`xcodebuild test` is broken here). Zero new warnings.
8. Write `handoff/status/T12.md` and stop. Don't start another task.
