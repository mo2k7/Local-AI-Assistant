# Desktop reliability implementation evidence

Updated 2026-10-26. Integration branch: `codex/desktop-reliability`, inspected through
`1626568` (including Claude's main `8df2323`, P2 foundations `1a5fb8a`, strict
test isolation and the later concurrency/protocol fixes). Codex has not merged into main
or pushed. Main advanced independently through the owner's environment work; its current
code was merged into this desktop branch, preserving both implementations.

The desktop changes are implemented in scoped packages. The release roadmap,
signed-owner-auth phase and task-receipt/undo phase are **not complete**.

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
- **Parallel-tool compatibility:** child notifications retain parent-bound IPC authority.
  Concurrent scheduler runs use distinct private ownership while sharing actual resource/host
  caps; cancellation joins that run's factories before releasing its claims. Every confirmed
  serial continuation answers unexecuted calls explicitly when replaying an original multi-call
  model turn. Signed content and approval behavior are preserved (`4a58b97`, `4a5156a`, `5db9101`).
- **Startup diagnosis:** the known audit-chain error leads the dialog with an integrity/recovery
  reason instead of only code1. It does not repair, replace or bypass audit verification (`7edb138`).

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
| Integrated native debug build and selected tests | Build succeeded; **140 selected Swift tests passed in 2.304 s**, including tool lanes and startup regressions. `/tmp/desktop-final-native.log`. This is not the entire native or live UI suite. |
| Final Python regression | **7,287 passed, 8 skipped; zero failures.** Every one of the **7,295 normally collected tests** ran in three isolated processes at `1626568`, with no test files excluded. Shards:442 passed/4 skipped,3380 passed,3465 passed/4 skipped. Longest shard292.41s. See `.build/desktop-final-shard-manifest.json` and `desktop-final-shards-summary.json`; this is a sharded run, not a single-process ordering proof. |
| Earlier failed snapshots | **6,938 passed, 8 skipped, 76 failed** with two rendering files excluded. Later unexcluded snapshot: **7,088 passed, 8 skipped, 23 failed in 561.21s**, all in the two real-renderer files. The final copied-program fixture corrects those failures while preserving containment. Earlier logs remain intact. |
| Real local WebSocket load | **75 controls over three short cycles** with gated model/tool/DB work, a stalled peer and ordered lifecycle traffic. Control p95/p99 met 100/250 ms in these runs. Reported loop-lag p99 reached **102.144 ms**, missing the **50 ms** target. Twenty-five samples per cycle do not establish production tail latency. |
| Latest focused integration checks | **80 receipt/architecture/IPC/harness checks**, **15 native-home isolation checks**, **20 CU benchmark checks**, **118 multi-call continuation checks** and **74 scheduler/parallel/sampler/architecture checks** passed. Fresh integrated backend Ruff and mypy passed (236 source files). Selections overlap and must not be added. |
| Parser/fixture corrections | An intermediate selection had **136 passed, 2 failed**; both failures were fixture reads under the install deny. The corrected format selection then had **13 passed in 58.71 s**. That is not a completed full parser or repository rerun. |
| Real WebKit checks | **53 renderer/containment/home/copy checks passed in 50.84 s**, plus **7 additional isolation checks**. Only installed WebKit program files are copied into temporary storage. Owner-home denial, SSRF proxy restrictions and canary are unchanged; no allowlist was regenerated. |
| Release build and packaging | Selected-SDK 27 release build **passed in 95.56 s**, `/tmp/desktop-final-release.log`. The earlier stable-SDK attempt failed on legacy `PushToTalk.__installTap` / `TimelineNodeViews` diagnostics. The signed `AIAgentDesktopPreview.app` candidate passed assembly, resource/plist and deep signature checks. |
| Decision page | **17 preference/export assertions passed** and loopback HTTP returned200. Earlier local browser inspection passed. This refresh changes prose only; controls, exports, CSP and application behavior are unchanged. |

The latest focused logs are `.build/integrated-receipt-ipc-regression.log`,
`.build/native-home-green.log`, `.build/cu-benchmark-regression.log` and
`.build/parser-format-fixtures-green.log`. The load source is
`.build/load-completion-report.md` in the load-completion worktree;
computer-use evidence is its `.build/async-computer-audit-report.md`. The final broad load run
also missed loop p99 (52.565 ms). Earlier misses remain recorded. Compiler contention is a
possible contributor, not a confirmed cause. A two-hour soak and warm-summon/local-Stop UI
measurements remain separate gates. Branch Ruff/mypy selections passed; they do not override
failing broader tests or establish live behavior.

Separately, a delayed debug-trace write deterministically stalled the loop because optional
trace file I/O is synchronous. Tracing was disabled in the historical mixed-load misses,
so this does not explain those results. This optional-diagnostics path remains follow-up work;
tiny passing probes are not a new p99 result.

## Launch blocker and remaining gates

The signed app bundle was assembled and launched in the coordinated integration run. Backend
startup then failed closed on the existing legacy audit-chain mismatch at **event 10175**.
This prevents a successful live task/receipt acceptance run. Old audit history was left untouched;
no repair, truncation or replacement was authorized. The owner's choice about a separate branch
journal is pending. This is not evidence that the backend ran successfully after launch.

Tests previously selected owner-default audit paths or tried to read fixtures from the protected
install folder. Disposable native/Python homes, exact read-only runtime test access and copying
reader samples into `tmp_path` correct those fixture assumptions (`44add39`, `029f174`). The
install deny remains enforced. The WebKit program is copied into disposable storage before
per-test home changes, so real renderer tests run without allowing access to the owner's cache
or data. These fixes do not erase the earlier failed snapshots; final results are recorded separately.

Still required: complete P2/P8/P5 dependencies; full native checks and the live
keyboard/approval/accessibility/display matrix; extended mixed
load and recovery; and remaining legacy storage/oversized-data work. Threads can still finish
late or delay shutdown, even while their admission remains bounded.

The system-wide black-outline cause remains **unconfirmed**. Native chrome cleanup is an app-local
change; neither the launch nor build/test results establish that an all-app display artifact is
fixed. A read-only AppKit query returned increasedContrast=false, reduceTransparency=false,
reduceMotion=false. No global display setting changed. The current preview returned
`cgWindowNotFound` during attempted native UI observation; no successful latest live interaction is claimed.

This static server serves only the decision-page directory. Raw logs, repository files and owner
data are not exposed by the page. Save/Export only records planning preferences and grants no
permissions or approval.
