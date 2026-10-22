# Computer-use flow fixes — 2026-10-22

Implemented in the existing workspace. The product app was not launched, restarted or installed. Rebuild before testing the native changes. Selected model/thinking settings and approval/scope policies are preserved.

## Changes

- Editing a correction holds native input and cancels stale planning. Send waits for a quiet handoff, receives acknowledgement, refreshes observation and replans. Explicit Pause, Take over and Stop remain authoritative.
- Drafts stay until acknowledged. Exact phase, text, ID and question ID survive retry; a lost cancel acknowledgement retries Cancel. Only explicit backend validation rejection unlocks an uncertain draft for changes. Late acknowledgements cannot reopen a stopped session.
- A proven native refusal before dispatch permits safe replanning. Possibly partial mutations retain the existing uncertainty protection and cannot be blindly replayed.
- The visible agent pointer follows a bounded trajectory with continuous position/velocity on retargeting. Click markers retain exact coordinates. Reduced Motion snaps directly; idle animation stops. Actual input is never delayed for the animation.
- Native read-only document steps can reuse their just-checked screen for at most 500 ms; later writes still perform fresh prechecks, and completion still observes afresh. Unchanged successfully saved checkpoints are not rewritten. Planning/checking/acting labels and model-wait elapsed time reflect actual phases.
- End-session audit metrics include model, perception and action timing plus capture/checkpoint counts.

## Evidence

| Check | Observed result |
|---|---|
| Focused Python safety/session/control/IPC/checkpoint/approval/architecture suites | **876 passed**, `evidence/python-final.log` |
| Final native feedback/cursor regressions, including review fixes | **15 passed**, `evidence/native-review-final.log` (parameterized validation-error case exercises nil, internal-error and invalid-request codes) |
| Other completed native batches | **206 passed** across completed batches in `evidence/native-final-summary.log`; overlaps the targeted run and must not be added to it as a unique-test total |
| Native routing, gate and round-two batches | **INCOMPLETE**: three batches exceeded 45 seconds; no pass inferred |
| Broad Python run | **NOT GREEN**: 225 passed, 4 skipped, then existing `test_fetch_url_respects_redirect_policy_callback` mismatch (`robots_txt_blocked` expected; `redirect_security_violation` returned), `evidence/python-full.log` |
| Protocol documentation checks | **6 passed**, `evidence/protocol-doc.log` |
| Ruff, mypy on changed backend modules, whitespace checks | **Passed**, `evidence/ruff-final.log`, `evidence/mypy-final.log`, `git diff --check` |
| Independent review | Two continuation bugs fixed; recheck refined ambiguous-error classification. See `evidence/review.txt` |
| Real desktop/provider run, visual motion, physical controls | **NOT TESTED**; app launch was excluded by the owner |

The deterministic four-chunk read comparison used identical fake ports and model calls:
captures **10 → 6**, checkpoint writes **9 → 1**, model calls **5 → 5**, actions **4 → 4**.
This measures work removed, not a live browsing speedup. See `evidence/efficiency-comparison.json`.

## Owner desktop check after rebuilding

1. Start a benign read-only browsing task. During planning, open the correction field: no further action should start.
2. Send a change, leaving the pointer over Send. The draft clears after acknowledgement, and the agent observes/replans without a separate Resume.
3. Repeat with explicit Pause or Take over: Send must preserve that hold; Resume/Hand back returns control. Stop must remain final.
4. While answering an agent question, verify the correction field remains usable. Cancel a draft and confirm continuation. A failed send should preserve the draft and offer retry.
5. Watch rapid navigation targets and exact click markers; verify motion is smooth and that Reduced Motion removes animation.

No purchases, authentication, real transaction controls or system-setting changes are needed for these checks.

Pre-change copies: `/private/tmp/cu-flow-baseline-20261022`. The baseline-relative patch and changed-file list are in `evidence/task-diff.patch` and `evidence/changed-files.txt`. Existing first-nine changes were preserved; no git commit or worktree mutation was made.
