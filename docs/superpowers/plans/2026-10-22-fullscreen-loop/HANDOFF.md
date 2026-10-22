# Fullscreen/navigation cycle fix — 2026-10-22

## Observed failure

The backend log records the request failing at 19:29:09 after 15 dispatched actions:
`Stopped: the same navigation cycle repeated without new recorded progress`.
Request-scoped IPC outbox events show one fullscreen shortcut at 19:28:13, followed
by three View-menu / Escape cycles. It did not repeatedly send the fullscreen shortcut.
The owner reported that Safari was already fullscreen. `session-evidence.txt` retains
only the relevant action/status events, without screenshots, task content or credentials.

Two implementation gaps explain why this interaction was difficult to recover from:

1. Perception did not expose native fullscreen state. The planner only had screenshots,
   truncated element text and an owner correction repeated in every turn's context;
   there was no explicit distinction between persistent constraints and a fulfilled
   one-time request. The missing field and immediate cycle failure are reproduced in tests.
2. Cycle detection terminated the task before another observation or recovery plan.
   Successful menu opens/closes did not count as action failures, so the failure tracker
   could not prevent repeating those actions before the cycle governor stopped the task.

The logs do not contain the model's private reasoning or establish Safari's native
fullscreen attribute during that run. The event sequence is confirmed; the owner report
establishes what they saw. The implementation changes address the demonstrated gaps.

## Changes

- Capture the current native AXWindow's CFBoolean `AXFullScreen` attribute and propagate
  it as optional `window_fullscreen` metadata. Missing/unreadable means unknown. Geometry,
  webpage text, menu labels, numeric values and strings cannot manufacture this evidence.
- Display fullscreen state in the model header and include it in change detection.
  Add `observe.expect.fullscreen` for condition-based true/false observation. Report
  fullscreen shortcut results with state evidence and warn against undoing success.
- Keep owner instructions, while explicitly telling the planner that fulfilled one-time
  requests do not need repeating and that remaining work must continue.
- Give the first navigation cycle one fresh-observation/replan window. Block its repeated
  transitions on the same semantic screen (including after element ID renumbering).
  Escape remains available to close a menu. Every alternative input still goes through
  the existing guard, task permissions and precheck. No action is automatically replayed.
- Preserve Stop, denials, uncertainty, model/step/time budgets and completion verification.
  A second cycle or repeated blocked proposals still stops. No model/thinking changes.

`task-diff.patch` is relative to the dirty workspace at task start. Earlier changes were
preserved. No production logs or checkpoint files were modified.

## Verification

- Initial Python reproduction: 9 failed, 2 passed for the expected missing evidence and
  immediate cycle stop (`python-red.log`). The repaired exact-cycle scenario continues
  to a new page with navigation approval; its redundant View click sends no input.
- Final focused Python suites: **1142 passed in 15.41 seconds** (`python-regression.log`).
  Covers native metadata parsing, observation, renumbering, cycle recovery/refusal, Stop,
  hard budgets, existing actions/reasoner, feedback, safety, permissions and architecture.
- Native build succeeded. Focused command reported **7 tests passed** (`native-regression.log`),
  including the two new fullscreen tests (true/false parameterization and unknown/error/type
  cases), fake AX tree regressions, deadline coverage and protocol payload coverage.
- Verification caveat: the first native run did not report a deliberately failing
  `#expect` on the missing field. The new fullscreen tests therefore use explicit throwing
  checks; these produced the expected native red failures before implementation and passed
  afterward (`native-red.log`, `native-green.log`). Legacy `#expect` results are not treated
  as independent proof of their assertions. Investigation of that test-runner behavior is
  separate from this runtime fix.
- Ruff passed; mypy passed for all seven changed Python modules; `git diff --check` passed.

No live model calls or real desktop actions were used for verification. The app was not
launched, installed or restarted. The currently running build has not been updated.
Rebuild before the owner-run retest: ask for the original browsing task, request fullscreen
once during planning, then confirm it resumes research without reopening View repeatedly.
