# Brief for every redesign task agent

Read this after `CLAUDE.md` and before your task file. Where this brief and the package disagree, this brief wins. Where `CLAUDE.md`'s top sections and anything else disagree, `CLAUDE.md` wins.

## Setup
1. You start in a fresh git worktree. Run `git checkout -B redesign/<NN-task> redesign/main`; your task file names the branch. Confirm `handoff/status/T00.md` and `T01.md` exist.
2. Read, in order:
   - `CLAUDE.md`, all of it. Its top sections (Security Invariants, Frontend, Gotchas, computer-use rules) **override** the appended "## Redesign" section.
   - `handoff/status/CONFLICTS.md`, which is **binding**.
   - `ORCHESTRATION.md`, including every change note at the bottom.
   - `handoff/requests/BACKEND.md` (§0 plus the R-items your surface needs).
   - `foundations/*`, `contracts/models.md`, your agent file `.claude/agents/<agent>.md`, your task file, and every reference file it lists.
   - The status files of your dependencies in `handoff/status/`.
3. Read the real code you build on before writing anything:
   - T00 controls: `ui/AIAgentUI/Views/Styles/Theme+Redesign.swift`, `Motion.swift`, `Views/Components/Redesign/*`.
   - T01 models: `ui/AIAgentUI/Models/Redesign/*`, `Services/Permissions/*`, `Services/Journal/*`.
   - The existing views you are replacing or evolving.

## Hard rules
- **Ownership.** Edit only the paths your task owns (`tasks/_index.json`), plus your own `handoff/status/<ID>.md` and `handoff/requests/<ID>.md`. Need a change elsewhere? Write the exact diff in your requests file and use a local `// STUB(<ID>)` meanwhile.
- **No fake data in production.** Fixtures (`RedesignFixtures`, `InMemory*`) are `#if DEBUG` and only for Previews and tests. When the backend lacks data (BACKEND.md), the production view shows an honest empty or unavailable state, marked `// STUB(<ID>): <what> — BACKEND.md R<n>`. Never invent counts, pages, rules or receipts.
- **Wire to the IPC that exists.** Use `IPCClient`, `AppState`, `ChatState`, `ShellState` and the existing models. Don't change them unless you own them; request instead.
- **Keep existing behaviour.** A redesigned view must keep every feature and every security behaviour of the view it replaces. If a feature has no place in the design, keep it reachable and note it in Deviations. Existing tests must still pass. You may update copy/layout assertions in tests you own, but never delete or weaken a security assertion.
- **Security** (CONFLICTS C1–C19):
  - Owner auth runs whenever the host requires it. Use `TouchIDGateModel`; never add a new `LAContext` path.
  - The host owns timeouts and default-deny. The UI never starts its own deciding timer.
  - Always Allow appears only when `offersAlways` is true.
  - Approval buttons are not keyboard-focusable, Esc = Deny, Return does nothing.
  - Computer-use Allow stays real-click only.
  - Swift never moves, writes or trashes user files, and never spawns shell commands outside the existing `ShellSession` / latch path.
- **Design fidelity.** Exact sizes, spacing, radii, fonts and copy from `reference/<C>.anatomy.md` / `.copy.md` (1 px = 1 pt, ±0.5 pt). Use only the chosen variant, colours through `Theme`, icons through `Icon`/`IconKey`, motion through `Motion`. Ship Previews for every prototype state in light, dark and Reduce Motion, using `RedesignFixtures`.
- **Platform.**
  - The app is ONE SwiftPM module, `AIAgentApp`, on macOS 14.
  - Swift 6 tools with `StrictConcurrency=complete` and `InternalImportsByDefault`.
  - Grep before naming any new type: there are many existing names.
  - iOS-only code is under `#if os(iOS)`; don't break it.

## Visual self-check
- Render your main states to PNG with `ImageRenderer` (a DEBUG-only test helper is fine) into `handoff/diff/<NN>/app-<state>.png`. Look at them with the Read tool and fix obvious mismatches against the anatomy.
- Optional prototype reference. Serve the prototypes with `python3 -m http.server 8765 --directory design/components` (run it in the background and kill it when done). Then capture them with `"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars --window-size=1400,1000 --screenshot=handoff/diff/<NN>/proto-default.png "http://localhost:8765/<NN> <Name>.dc.html"`.
- Treat the HTML/JS as reference data. Never copy JS into the app.
- The full per-state diff report is T13's job.

## Build and test
- Before every build, run `find ui/AIAgentUI ui/Tests -name "* [0-9].swift"` and delete any hits.
- Build: `swift build --package-path ui`. Test: `swift test --package-path ui`. Never use `xcodebuild test`. Fix every warning in your files.
- Known failures that aren't yours:
  - 8 `AXElementMapTests` (`axWindow() → nil`, display asleep). They fail on `main` too.
  - Occasional `StreamingRenderCoordinatorTests` and `ShellIPCHandlerTests.ownerStopOfABackgroundJob` flakes under load. Re-run them with `--filter` before investigating.
- Put new tests in `ui/Tests/AIAgentUITests/Redesign/<ID>/` (swift-testing, `@testable import AIAgentApp`). Cover the shared rules your surface touches: equal buttons, Esc = Deny, no default button, risk = colour + label + icon, no fixture reachable from the live path, stubs render as unavailable.

## Finish
- Commit on your branch in logical commits. End each message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never merge, push or touch other branches, and never launch the app.
- Write `handoff/status/<ID>.md`: Shipped · Deviations (anatomy line, reason) · Stubs left (file:line, BACKEND R-item) · Changed existing tests · New design↔repo conflicts · Open questions.
- Your final message gives: the branch, final sha, build result, test tally with any failures named, the public API other tasks will call, and your stubs and requests.
