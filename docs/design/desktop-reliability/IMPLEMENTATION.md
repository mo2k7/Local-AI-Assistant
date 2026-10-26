# Desktop reliability implementation evidence

Updated 2026-10-26. Integration branch: `codex/desktop-reliability`, inspected through
`2f53a49` (including P2 foundations `1a5fb8a`, test isolation `44add39` and fixture
corrections `029f174`, `93703d6`, `25b38bc`). This desktop track remains separate from main.
Main has advanced independently through the owner's environment work and includes
`e4a7046` / `ec987bd`. This page tracks the desktop integration branch.

The desktop changes are implemented in scoped packages. The release roadmap, broad regression
suite, signed-owner-auth phase and task-receipt/undo phase are **not complete**.

## Implemented behavior

- **Control and transport:** bounded ordinary RPC dispatch has separate control/reverse capacity,
  owner-cancellable prompt admission and connection-owned cleanup. Client FIFO writers have
  bounded byte/message capacity, reserved control space and explicit delivery failure. Required
  sends await actual transport completion. Ordered lifecycle admission enters each client's
  bounded writer; a stalled peer no longer holds a global fanout delivery lock and delays later
  healthy-peer events (`c51ba74`). Authentication, connection ownership and rate buckets remain.
- **Worker ownership and durability:** model, tool and DB work have dedicated 2/3/3-thread lanes
  with bounded waiting rooms of 8/8/16. Outbox persistence has a separate two-thread lane and
  waiting room of 32. Cancellation retains capacity until the actual function ends; admission
  refuses when full. Lifecycle registration/finish persistence runs off-loop, execution awaits
  registration, and shutdown drains lifecycle tails before closing workers (`df50d28`, `291ee7a`).
  Outbox cancellation retains delivery ownership through durable settlement. These are bounded
  cooperative threads, not forced termination or proof that every legacy write is off-loop.
- **Data and browser bounds:** paged history uses a 256 KiB encoded-wire budget with honest
  continuation; a single oversized record returns an explicit error. Fetch/policy/render
  admission and renderer-proxy connection/header limits bound browser work. Legacy unpaged
  arrays, chunked oversized-message delivery and long-running cache profiles remain open.
- **Computer-use safety:** the audit port is async and awaited through bounded storage work.
  Normal actions and undo perceive/check again after durable audit before acting; changed
  app/window/host, target, guard, scope, owner control or expiry refuses/replans. Typed and
  credential text remain excluded from audit. This is integrated code with regressions
  (`f5b3103`), not a completed live device/provider acceptance run.
- **P1 approvals and usage:** real backend deadline handling, host resolution events and measured
  per-prompt usage feed the native timeline. `system.approval_events` and `result.usage` are
  advertised at composition (`291ee7a`); unavailable token counters remain absent. Independent
  delivery deadlines and late-answer refusal have focused regressions.
- **Native workspace:** the full window has an actual navigation sidebar for Timeline, Notes,
  Outputs and Terminal, bounded session search, and a read-only context inspector (`baf2a21`).
  It shares the task/session/draft with the compact panel. Pending decisions return to Timeline,
  suppress covering inspector/navigation surfaces, and keep one actionable task surface.
  AppKit owns the outer edge/shadow; semantic surfaces and accessibility fallbacks are present.
  Auxiliary-window, Spaces, minimization and real-input behavior still need live QA.

## Dependency-gated foundations

- **P8:** canonical request/signature foundations and the isolated native key/presence/signing
  service are integrated (`bdd5130`, `462f19a`). They are not wired into production request
  authorization, enrollment/challenge verification or signed-by-default operation. The existing
  asserted trust model remains. Backend nonce/replay enforcement, launch-secret enrollment,
  hardware proof and complete call-site integration are still required. The signing report is
  `docs/desktop-reliability/owner-signing-report.md`.
- **P2:** checkpoint `1a5fb8a` provides task context, host-fact journal, sealed receipts and
  persistence/recovery corrections following review, now integrated. Source recording and
  lifecycle/composition integration, real RPC/Swift receipt consumers and persisted undo remain
  unfinished. `system.task_events`, `task.list`, `task.receipt` and `files.undo` stay off.
  Its evidence is `docs/desktop-reliability/receipt-foundations-report.md`. This is groundwork,
  not a working receipt/history/undo feature.
- **P5 and later dependencies:** live steering and the remaining planned surfaces are not
  advertised as implemented. iPhone and remote pairing are outside this desktop track.

## Verification and measured limits

| Evidence | Result and scope |
|---|---|
| Earlier integrated Python feature selection | **152 passed in 5.24 s**; `.build/remaining-feature-integration-final.log` covers deadlines, usage, resource bounds, prompt registration, owner-auth port, runtime/startup, canonicalization, wire docs and architecture. |
| Integrated native debug build and selected tests | Build succeeded; **109 selected Swift tests passed in 0.532 s** after compilation. `/tmp/desktop-integrated-native.log` includes workspace/approval, usage and owner-signing foundation checks. This is not the full native/release/UI suite. |
| Broad Python run | **6,938 passed, 8 skipped, 76 failed in 410.44 s**; `.build/desktop-broad-regression.log`. Two real-rendering files were excluded. A fresh all-tests run with no exclusions is now in progress in `.build/desktop-full-regression-final.log`; its result is not ready. The earlier broad run is not green or a full-suite clearance. |
| Real local WebSocket load | **75 controls over three short cycles** with gated model/tool/DB work, a stalled peer and ordered lifecycle traffic. Control p95/p99 met 100/250 ms in these runs. Reported loop-lag p99 reached **102.144 ms**, missing the **50 ms** target. Twenty-five samples per cycle do not establish production tail latency. |
| Latest focused integration checks | **80 receipt/architecture/IPC/harness checks passed in 10.59 s**; **15 native-home isolation checks passed in 1.27 s**; **20 CU benchmark checks passed in 5.95 s**. Backend Ruff and mypy passed (229 source files). Selections overlap and must not be added. |
| Parser/fixture corrections | An intermediate selection had **136 passed, 2 failed**; both failures were fixture reads under the install deny. The corrected format selection then had **13 passed in 58.71 s**. That is not a completed full parser or repository rerun. |
| Release build | Initial stable-SDK attempt failed on legacy `PushToTalk.__installTap` / `TimelineNodeViews` diagnostics. The current-SDK 27 release attempt is running; `/tmp/desktop-integrated-release-current-sdk.log` has no completed result at this snapshot. |
| Decision page | Earlier JS/preference checks and local browser inspection passed. This status refresh changes prose only; preference controls, exports, CSP and application behavior are unchanged. |

The latest focused logs are `.build/integrated-receipt-ipc-regression.log`,
`.build/native-home-green.log`, `.build/cu-benchmark-regression.log` and
`.build/parser-format-fixtures-green.log`. The load source is
`.build/load-completion-report.md` in the load-completion worktree;
computer-use evidence is its `.build/async-computer-audit-report.md`. The final broad load run
also missed loop p99 (52.565 ms). Earlier misses remain recorded. Compiler contention is a
possible contributor, not a confirmed cause. A two-hour soak and warm-summon/local-Stop UI
measurements remain separate gates. Branch Ruff/mypy selections passed; they do not override
failing broader tests or establish live behavior.

## Launch blocker and remaining gates

The signed app bundle was assembled and launched in the coordinated integration run. Backend
startup then failed closed on the existing legacy audit-chain mismatch at **event 10175**.
This prevents a successful live task/receipt acceptance run. Old audit history was left untouched;
no repair, truncation or replacement was authorized. The owner's choice about a separate branch
journal is pending. This is not evidence that the backend ran successfully after launch.

Tests previously selected owner-default audit paths or tried to read fixtures from the protected
install folder. Disposable native/Python homes, exact read-only runtime test access and copying
reader samples into `tmp_path` correct those fixture assumptions (`44add39`, `029f174`). The
install deny remains enforced. These fixes do not erase the recorded broad-run failures; a new
completed run is required. Real WebKit rendering remains unverified under the existing native-home
containment of the installed Playwright cache; containment was not relaxed to obtain a pass.

Still required: finish the all-tests run and resolve any remaining failures; complete P2/P8/P5
dependencies; finish the current release attempt and full native checks; live keyboard/approval/accessibility/display matrix; extended mixed
load and recovery; and remaining legacy storage/oversized-data work. Threads can still finish
late or delay shutdown, even while their admission remains bounded.

The system-wide black-outline cause remains **unconfirmed**. Native chrome cleanup is an app-local
change; neither the launch nor build/test results establish that an all-app display artifact is
fixed. No global display setting change is claimed.

This static server serves only the decision-page directory. Raw logs, repository files and owner
data are not exposed by the page. Save/Export only records planning preferences and grants no
permissions or approval.
