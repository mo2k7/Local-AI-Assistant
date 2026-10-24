# T13 · Integration, navigation and QA

| | |
|---|---|
| **Agent** | `integrator` (`.claude/agents/integrator.md`) |
| **Wave** | 3 |
| **Depends on** | T02, T03, T04, T05, T06, T07, T08, T09, T10, T11, T12 |
| **Owns (may create/edit)** | `ui/AIAgentUI/App/*`<br>`ui/AIAgentUI/Navigation/*`<br>`ui/AIAgentUI/Window/* (except NotesPanelController*)`<br>`ui/Tests/AIAgentUITests/Redesign/Integration/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T13.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md` |
| **Branch** | `redesign/13-integration-qa` |

Wire the surfaces together and verify the whole system against the prototypes.

### Wiring
| From | Action | To |
|---|---|---|
| Approval card | Edit in Settings | Settings › Without Asking, rule pulses |
| Timeline | task ends | Receipt at end of timeline; notification if panel hidden |
| Receipt (panel) | window button | Receipt window with Task History |
| Receipt | Open in Terminal Tab | Terminal tab, command selected |
| Receipt | Created › Open | Notes drawer, note selected |
| Palette | Tools › Permissions | Settings › Tool Permissions, tool section |
| Plan (≥ N changes) | Review Plan | Plan review window |
| Computer Use | approval | ApprovalCard(.floating) beside target |
| Doc viewer | proposed edit | ApprovalCard(.bare) low risk |
| First launch | didOnboard == false | Setup window; Ready → panel |
| Setup | values | same PermissionStore Settings reads |

### QA matrix (every surface)
Light · Dark · Reduce Motion · VoiceOver labels · keyboard only (Tab, Esc, ⌘., ⌘K, ⌥ Space) · 300 × 400 minimum panel · 200+ item lists (Plan, Terminal, Notes).

### Acceptance
- Side-by-side screenshots of each built view vs its prototype state at 1:1 (open `design/components/<NN …>.dc.html` in a browser) attached to the PR; deviations listed.
- All interaction constants in `foundations/shared-rules.md` covered by a UI test.

### Done when
1. Builds with zero warnings on the repo's current Xcode/Swift version.
2. Previews and tests above pass.
3. `handoff/status/T13.md` written: what shipped, deviations from prototype (with reason), open questions.
