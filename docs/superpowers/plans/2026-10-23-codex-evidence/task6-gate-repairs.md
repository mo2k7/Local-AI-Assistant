# Verification repairs discovered during Task 6

These repairs implement the owner's instruction to fix failures found by the full
checks. They were reproduced before changing production behavior.

## S1 — owner holds could duplicate or lose an operation reply

**Safety-state correctness / reliability.** A perceive/action task remained in
`ComputerUseAgent.inFlight` until after its asynchronous reply finished. An owner
hold arriving during reply delivery treated that completed operation as interrupted
and sent a second reply. Repeated holds could also cancel and forget an interruption
reply before it reached transport.

The agent now claims normal replies synchronously on the main actor, with the
generation/cancellation check in that same step. Holds cancel unfinished work but
keep already-committed normal/refusal/interruption replies tracked until delivery.
Stop and disconnect still cancel all tasks. No executor work is preserved by this
transport exception: a normal reply is claimed only after execution has returned.

Deterministic tests inject a hold from the fake transport's send callback, and issue
two holds before an interruption reply can run. They assert exactly one reply,
correct outcome, and a non-cancelled transport task. Existing cancellation tests now
wait for explicit entry into a cancellation-only suspension; a five-second timer
cannot expire while unrelated main-actor tests are busy. All providers/transports
in these tests are fakes.

Evidence under `.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`:

- `task6-review-swift-red`: both deterministic duplicate-reply regressions failed.
- `task6-reply-transport-red`: both committed-transport cancellation assertions failed.
- `task6-repeated-hold-red`: three tests, five issues, including a missing interruption reply.
- `task6-swift-final`: **1,004 tests passed**, zero issues; suite 35.449 s,
  wrapper 91.083 s. Includes the new regressions and existing stop/disconnect/gate tests.

## S2 — stale equality assertion for traversal-only AX metadata

The integration branch added `LiveElement.ancestry` from the actual tree traversal
(commit `795f0eb`). A single-element `describe` call deliberately has no traversal
context. An older real-AX test compared the complete values, incorrectly requiring
the fresh single-element read to reconstruct that metadata. The first Task6 full
Swift run exposed this when its in-process AX window was available.

The test now explicitly requires the mapped ancestry to be nonempty and compares
every single-element field with empty ancestry. A new headless fake-tree test pins
the exact mapped ancestry (`AXWindow`, `AXGroup`), empty ancestry on a single read,
and equality of every remaining field. The production implementation is unchanged;
its comment now states this contract. No assertions about observed element fields
were removed, and no stale ancestry is copied into a fresh read.

`task6-swift-full` records the original mismatch. `task6-review-swift-green` and
`task6-swift-final` pass the headless test; the latter also passes the real in-process
AX tests. Earlier runs' eight unavailable-window issues remain in their evidence;
this run reported none. This is automated test-host evidence, not a live app test.

## One non-reproduced Git fixture failure

`task6-shell-python-full` recorded **2,001 passed, one failed**: `/usr/bin/git add -A`
returned `Invalid argument` creating a temporary object in an existing 4,000-file
benchmark. The failure preceded its timing assertion. Disk space was available
(124 GiB). The unchanged isolated test passed (`task6-git-index-repro`, 6.65 s).
The original failure log is retained; no retry, skip, or relaxed assertion was added
to the test. The complete unchanged benchmark passes in `task6-shell-python-final`: **2,004 passed,
zero failed/errors/skipped**, 224.26 s (226.238 s wrapper). The benchmark itself
took 3.911 s. The original transient filesystem failure is not claimed as a
reproduced production defect or silently omitted from the evidence.
