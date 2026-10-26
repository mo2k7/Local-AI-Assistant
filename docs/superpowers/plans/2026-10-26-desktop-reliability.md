# Native desktop reliability implementation

Approved source: the owner's conversation plan, 2026-10-26. Mac desktop only;
separate branch, never merge to main or push. The owner subsequently authorized
launching the updated product app; original audit history must remain intact.

## Goal and constraints

Keep Stop and approvals responsive under extreme single-Mac workloads, bound resource use,
preserve the untrusted-model security boundary, simplify native window rendering, and provide
a local interactive decision website. Existing backend architecture/amendments remain binding.
P2/P5/P8/P9 capabilities must not be advertised before their real dependencies work.
The owner wants a fast reviewed result, not a multi-hour audit. Implement independently
testable fixes in parallel; document remaining dependency work honestly.

## Task 1: IPC control and transport isolation

Own agent_host/ipc/server.py, core/handlers/infrastructure.py and new scoped tests/modules.
Bound concurrent ordinary handler work, keep control/reverse replies independent, own and clean
up spawned tasks on disconnect/shutdown. Add bounded per-client writers with ordered delivery,
byte/message budgets, send deadline, explicit slow-client failure, and reserved control capacity.
Use failing same-connection blocked-history/control and slow-client tests first. Preserve auth,
rate buckets, same-connection approval checks, critical delivery, and existing wire behavior.

## Task 2: Worker and data bounds

Own core/services/runtime_services.py, core/reliability.py, memory/outbox_journal.py,
core/services/ipc_bridge.py, core/use_cases/manage_session.py, browse_web handler/render/proxy,
new contracts ports/adapters where required, and scoped tests. Coordinate any infrastructure.py
wiring with Task 1 through root. Bound shared worker capacity with lifetime-aware cancellation;
storage work cannot block loop and must retain awaited durability. Add history encoded-byte
budget with honest continuation. Cleanup per-request sequence state only after final delivery
responsibilities. Fix browse batch timeout/worker ownership and add global rendering admission.
Preserve files revocation and audit-before-act. Tests first for concurrent/durability changes.

## Task 3: Native workspace and chrome

Own ui/ sources/tests except IPC owner-auth changes, plus foundations/shared-rules.md.
Use the existing full window as primary workspace and keep compact summon/capture panel.
Use calm semantic surfaces, native outer edge/shadow, accessible appearance fallbacks.
Shared task/session/draft, no duplicate actionable approval; pending card stays visible across
surface changes. Preserve trusted status, Stop, equal approval actions and real-click gates.
Profile-driven rendering changes only; preserve existing coalescing. Add tests for window policy,
keyboard/approval routing and bounded derivation where meaningful. Do not fake P2/P5 features.
Record live border-diagnosis matrix; no system setting changes or app launch.

## Task 4: Decision website and integration

Root owns docs/design/desktop-reliability/, shared protocol/docs, evidence and integration.
Build dependency-free loopback-only page: concise overview, sourced confidence-labelled findings,
roadmap, interactive workspace/panel wireframe, radio preferences and optional-view checkboxes,
local save/reset and JSON/Markdown export. No external assets/network or permission changes.
Preferences: workspace+panel, calm native, comfortable density, bounded queue, session diagnostics;
optional inspector/output shortcuts/terminal/reduced animation. Accessibility and responsive QA.
Preserve unrelated docs/design/agent-environment/ and owner dirty backend-plan docs.

## Task 5: Security/review and verification

After parallel lanes, review integration for auth/durability/cancellation regressions. P8 signed
owner authentication remains a real dependent phase: do not claim asserted auth is signed, or
shortcut its P4 dependencies. Add feasible independent hardening with regressions. Run relevant
Python tests, Ruff/mypy, Swift debug/release + meaningful scoped tests; full suites if within the
owner's time budget. Record exact completed checks and remaining gates.

Proposed performance targets (not measured): summon p95 100ms, local Stop feedback 50ms,
control p95 100ms/p99 250ms, loop lag p99 50ms, history page 256KiB. Run deterministic overload
and recovery tests now; two-hour soak and live Mac display/accessibility checks are separate gates.
