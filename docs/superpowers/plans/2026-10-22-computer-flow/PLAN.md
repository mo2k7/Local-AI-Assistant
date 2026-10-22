# Computer-use feedback, flow and cursor

Approved by the owner: “yes proceed with with all fixes”. Implement inline; do not launch the app. Preserve model/thinking settings, approvals, scope checks and stop/takeover safety.

## Contract

Opening the correction field holds new actions. Sending retains the draft until acknowledged, invalidates old plans, refreshes observation and continues. Feedback holds are separate from explicit Pause and Take over. Stop always wins. Late and duplicate feedback cannot release a newer hold or duplicate instructions. Questions remain answerable while editing.

Show editing, sending, accepted/replanning and errors truthfully. Reduce redundant work only with evidence; retain per-action safety and outcome checks. Smooth the visible agent pointer with bounded, continuous motion and exact click markers, without delaying execution or moving the owner's cursor.

## Ordered tasks / ledger

- [x] 1. Regression tests and backend feedback transaction (`controls.py`, `live_session.py`, infrastructure handler and RPC registration).
- [x] 2. Native acknowledgement and input-hold lifecycle (`ComputerUseAgent`, `IPCClient`, `LiveSessionGlue`, overlay model and steer field), with focused tests.
- [x] 3. Measure perception/model/action overhead; remove safe redundant work and misleading planning states; benchmark using deterministic fakes.
- [x] 4. Bounded cursor interpolation and rapid-retarget tests; keep precise click markers.
- [x] 5. Focused Python and Swift checks, lint/type checks, bounded broader regression run, independent final diff review, handoff with limitations.

## Verification

Exercise feedback during model planning, pending questions, guard waits and actions; repeated/late submissions; Pause/Take over/Stop winning over Send; failed/delayed IPC retaining the draft. Use fake ports and clocks; never exercise a real purchase or launch the app. Compare model/perception counts with the pre-change baseline and preserve fresh checks at mutation boundaries.

## Workspace ruling

Existing first-nine work is dirty and must be preserved. Git metadata is read-only, so implement in this workspace without commits/worktrees. Pre-change copies are in `/private/tmp/cu-flow-baseline-20261022`; review only this task's delta. Skill-directed fresh-context review happens after implementation. Offline tests do not establish a real desktop or provider pass.

## Review and evidence

Independent read-only review found two continuation blockers: incomplete retry identity
(question/cancel phase), and native pre-dispatch holds being mistaken for partial actions.
Both were fixed with regression tests. A focused recheck also required distinguishing
explicit validation rejection from ambiguous transport/internal-server failure; that
classification now checks the handler's invalid-request code only.

Final focused Python run: 876 passed, including architecture, IPC ownership, safety,
checkpoint, feedback, approval and session suites. The broader run reached the existing
`test_fetch_url_respects_redirect_policy_callback` mismatch (225 passed, 4 skipped, 1 failed).
Native batches: see evidence/native-final-summary.log; 206 tests passed in completed
batches, while three older routing/gate batches exceeded their 45-second bounds. These
are incomplete, not passes. Final targeted native regressions are recorded separately.

Final targeted native run: 15 passed after the final review fix. Protocol checks: 6 passed. Completion here means implemented and verified to the recorded offline limits; see HANDOFF.md for incomplete broader checks and the owner desktop checklist.
