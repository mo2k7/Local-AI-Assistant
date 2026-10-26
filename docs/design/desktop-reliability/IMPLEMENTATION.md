# Desktop reliability implementation evidence

Branch: `codex/desktop-reliability`.
Worktree: `/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability`.
Review base: `297eb54`. Main is unchanged; nothing was pushed or merged to main.
This is a fast, scoped implementation pass, not completion of the entire release roadmap.

## Backend delivered

- Ordinary RPC handlers have eight per-connection slots, separate from 32 control/reverse
  handlers. Busy/rate replies cannot block the reader. Authentication, ownership, framing,
  role/realm checks and existing rate buckets remain enforced.
- Prompt admission is eight globally and two per client. Preparation is registered before
  DB/NLP awaits, cancellable by its owner, duplicate-ID safe, and atomically transferred to
  execution. Even a cancellation-suppressing preparation dependency cannot later start tools.
- Each client has a FIFO writer, including the frame currently sending: 64 messages / 4 MiB
  ordinary capacity plus 16 messages / 256 KiB reserved for control. Five-second end-to-end
  delivery timeout. A successful send still means actual transport completion. Capacity and
  deadline failures revoke/close the peer explicitly; critical messages are not silently dropped.
- Broadcast fanout sends to clients concurrently. Healthy peers receive that fanout without
  first waiting for a slow peer. Subsequent lifecycle broadcasts still share a global lock.
- Runtime blocking work has eight lifetime-owned slots. Timeout/cancellation stops the caller's
  wait but does not release capacity until the underlying function exits. This bounds submitted
  runtime work; it is not forced termination or complete model/database executor isolation.
- Outbox preparation, fsync and ACK bookkeeping run off-loop with two admitted operations;
  required durability is still awaited. Per-request delivery serialization preserves order.
  Final request cleanup retires counters only after live sends and critical ACK obligations.
- The periodic reliability health check now uses one bounded worker, avoiding an event-loop
  lock wait behind journal persistence. Startup's pre-listener check remains synchronous.
- Paged history is limited to 256 KiB of actual encoded wire data. Whole messages are retained
  with an honest older cursor. An individually oversized record returns an explicit error.
- Browser work shares six fetch slots, eight policy workers and two rendering lifetimes.
  Batch timeout no longer waits for a nested local executor shutdown. Live work retains slots.
- The local renderer SSRF proxy permits at most 32 active connections and two seconds for
  request headers; unauthenticated slow peers cannot retain unlimited sockets/tasks.

## Native work

- The existing full window is now the launch/Dock workspace, with a native title bar and
  toolbar. The compact panel remains summonable. A conditional task host instantiates the
  established MainPanelView only on the selected task surface, sharing session, composer,
  draft, attachments and task state rather than creating a second pipeline.
- Native opaque window backgrounds own the outer boundary/shadow. Duplicate root SwiftUI
  glass/stroke/shadow and saved alpha are removed. Semantic inner backgrounds and accessibility
  appearance/motion fallbacks replace universal glass styling.
- Pending decisions pin Timeline, prevent task-surface hide/close and palette/header covering,
  and preserve the fallback summon route. Equal decisions, trusted state and Stop remain.
- This is the existing task view plus a native toolbar, not a newly implemented sidebar or
  inspector. Those parts of the page wireframe remain proposals. P2/P5/P8 capabilities remain
  unavailable until their real dependencies are delivered.
- The pre-existing Plan Review auxiliary window can still share an actionable apply model
  with chat. The task panel/workspace exclusivity fix is not claimed to solve every auxiliary
  presentation. Minimize/Spaces/system-level hiding and real input provenance require live QA.
- Surface switching preserves shared state; transient local popovers/picker state is rebuilt.

## Verification completed

- Final integrated Python selection: **121 passed in 9.20 seconds**. Includes runtime socket
  startup/cancellation, new admission/control/worker/data bounds, proxy limits, lifecycle,
  outbox privacy, home isolation and architecture rules.
- Earlier corrected isolation recheck: **85 passed in 8.57 seconds**.
- Resource lane independent selection: **196 passed in 3.21 seconds**.
- Control lane independent selection: **175 passed in 22.35 seconds**; preparation-cancel fix
  additionally passed its 18-test focused set. Selections overlap; counts must not be added.
- Backend Ruff passed. Mypy passed across 216 source files, with its existing unchecked-body
  informational note in `ipc/streaming.py`.
- Native scoped selection: **39 passed in 0.543 seconds**, including observed red-then-green
  Terminal and palette approval-navigation regressions. This compiles the native app/tests;
  native debug build also passed in 12.51 seconds. The full native suite, release/Xcode
  builds and live UI are not claimed. Native UI/foundation sources match the tested lane commit.
- Page JS syntax check and 17 preference assertions passed: defaults, changes, save/reload,
  preview switching, JSON/Markdown export, reset and malformed preference validation.
- Local HTTP returned 200. The page was opened and visually inspected in Chrome. IAB browser
  automation was unavailable; preference behavior was separately checked using a Node VM with
  a synthetic DOM/storage, not claimed as an end-to-end browser export test.
- Independent read-only review found preparation-cancel and periodic-check lock blockers.
  Both were corrected with regressions and passed scoped re-review.

## Failed checks and corrected isolation

Legacy startup tests initially selected the owner's default audit path when constructing
`Config(...)` directly, despite env-only test store overrides. Integrity checking failed before
startup writes; no audit repair or rewrite was attempted. A regression reproduced this default
path leak, then the fixture redirected Python home defaults into its disposable native home.
Explicit synthetic HOME overrides in path-security tests remain honored. All 23 runtime tests
passed afterward. The first 117-test integration run had one path-policy fixture incompatibility;
honoring explicit HOME overrides fixed it, followed by the green 85- and 121-test runs.

Twenty-two real WebKit rendering/containment checks failed at browser launch because native
home containment denies the installed Playwright executable under the owner's Library cache.
The original rendering implementation failed identically in an isolated baseline check.
Containment was not relaxed. Those checks remain unverified, not passed.

## Open work and release gates

- Signed owner authentication (P8), durable task receipts/undo (P2), live steering (P5), and
  their dependencies remain real implementation work. No new feature advertisement or fake
  stub completion was added. iPhone and remote pairing are outside this desktop track.
- Lifecycle/active-request and other legacy audit writes can still block the loop. The global
  lifecycle broadcast lock still waits for a fanout, bounded by transport timeout. A shared
  default executor and waiting callers are not fully isolated by the new admission controls.
- Python threads and arbitrary coroutine cancellation remain cooperative. A blocked native
  call can finish later or delay executor shutdown; this pass adds bounds, not a process-kill
  architecture. Outbox cancellation/retirement interleavings deserve extended stress coverage.
- Legacy unpaged history/session arrays and a chunk API/UI for a single oversized message are
  not implemented. Long-running memory, terminal, attachment and render-cache profiling remain.
- No product-app launch, global display-setting change, live provider call, production Keychain
  test, two-hour soak, complete full-suite pass, or live p95/p99 measurement is claimed.
- The all-app black-outline cause remains unconfirmed. Native composition cleanup is a plausible
  app-local correction, not evidence that a system-wide artifact is fixed.

Proposed targets remain targets: warm summon p95 100 ms, local Stop 50 ms, control p95/p99
100/250 ms, loop lag p99 50 ms, and bounded two-hour mixed-load recovery.

Raw logs remain in `.build/` in this worktree and the two backend lane worktrees. The static
server serves only this page directory, so raw logs and repository/owner files are not exposed.
