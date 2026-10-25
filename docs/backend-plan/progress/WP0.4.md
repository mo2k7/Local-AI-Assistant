# WP0.4 — IPC errors, ordered events, authenticated broadcasts and private ACK metadata

Status: **Done**, including the full matrix under the prompt's explicit eight-test
AX/display-asleep exception.
Branch: `codex/backend-p0-wp0.4-ipc-foundations`, based on `e36eb3e` after WP0.6.
Main remains `5008be3`. No Swift source, feature advertisement or UI stub changed.

## Changes and current-code adaptations

Implemented the canonical 17 error reasons and immutable code mapping, `RequestRefused`,
`reason_error` / `refusal_error`, lifecycle domain sets/action validation and
`SystemMessage.task_event`. The shared JSON snapshot helper rejects non-finite numbers,
cycles, non-string object keys and non-JSON values with ValueError; nested input is copied.
The blocked `input_paths` refusal retains its original display text/code and adds
`data.reason`, `index` and the existing blocked-location label.

Rechecked the spec's source anchors against the current integration, including the owner's
merged infra-audit changes. Baseline adaptations:

- `IPCBridge` ownership at lines 60–107 is stricter than the old spec: only the exact owning
  task can emit prompt-scoped messages. Preserved `_request_owned_by` and the parent-bound
  sender unchanged. Concurrent internal-RPC tests explicitly use `require_in_flight=False`;
  a separate test proves a child task cannot send with the default guard.
- Existing session/notes/memory sequence allocation at lines 275–322 now shares one lock
  with the new broadcast helper, covering allocation and transport to prevent overtaking.
- Request events use their request id, no `system.seq`, and per-request `task_seq` from 1.
  Caller-owned sequences leave the fallback counter untouched. Validation precedes liveness
  checks/allocation; queued sends recheck ownership and connection. Failed writes leave gaps.
  The 512-entry soft cap covers locks as well as counters, preserves active/in-use state,
  and defers release until queued sends drain. Cancellation releases references in `finally`.
- `ClientConnection` at `ipc/server.py:134` had no authentication state; auth was only local
  to `_process_client` at line 598. Added the default-false flag and set it only after a
  successful hello (or initially for the explicit auth-disabled fixture mode). Broadcasts
  filter an authenticated snapshot before awaiting, fixing both the disclosure and mutation
  during iteration. Rate buckets and rotation semantics are unchanged.
- The real client had no `writer`, so the old bridge assumed it was connected, and its send
  swallowed `ConnectionClosed`. It now exposes a boolean connection state and translates
  that infrastructure exception to ConnectionError. A loopback closed-peer test verifies
  no false delivery or sequence allocation and the close-during-write failure path.
- `_auth_feature_list` at line 313 already had the mandatory shell install-protection flag.
  `advertise_feature` adds validated optional names to a sorted union without changing that
  gate or Swift's required feature set. No new flag is actually advertised in this package.
- The blocked attachment handler at `core/handlers/infrastructure.py:475–506` already had
  the authoritative WP0.1 error context. It is reused without reclassifying the path.
- A-18/H4 applies to `core/reliability.py:OutboundMessageQueue` (baseline lines 393–539),
  composed at `main.py:305`. It is not the computer-use live Outbox. The latter and its
  parent-bound sender are unchanged. A source-wide consumer check found no restart payload
  replay: only pending-ACK counts/accessors exist. Full payloads are therefore unnecessary.

The outbox now retains only critical ACK metadata in its pending queue and on disk;
full message content remains in the transient returned record/wire payload. Noncritical
messages neither persist nor evict critical ACKs. Raw transport errors are replaced by a
fixed in-memory failure marker and never journaled. A new stdlib-only `OutboxJournal` port
keeps core free of storage imports; `MetadataOutboxJournal` is composed in main and listed
in the cross-phase interface registry.

The concrete journal uses bounded reads (16 MiB), at most 2,000 records, owned no-follow
file/directory descriptors, regular single-link files, a private 0700 directory, and
exclusive 0600 temporary files with fsync/atomic replacement. It never chmods a shared
parent. The existing fixed-macOS-alias normalization was moved unchanged from the sealed
store into the shared private-file module. Legacy payload/error/address fields and
noncritical records are scrubbed on successful load; old ACK tombstones are honored.
Only explicit metadata fields are serialized, even if a future record subclass adds fields.
This is ACK bookkeeping, not the append-only audit log. No audit history is rewritten.

A full queue or unsafe/oversized file fails closed; it does not discard pending ACKs.
A failed save leaves in-memory ACK state intact. As with the sealed document store, a
failure after atomic replacement may leave the complete new file on disk; tests cover
that distinction. Attempt counts are diagnostic and are snapshotted on the next durable
queue/ACK mutation, not separately fsynced on every delivery attempt.

Protocol section 3 now documents both event scopes, sequencing, A-18 payload restrictions
and metadata-only outbox storage. The blocked error and two envelope examples are checked
against production builders. The event/method tables stay empty: future phases own their
producers, payload schemas and feature gates. All 62 UI stubs remain.

## Tests first and focused evidence

Raw logs: `.build/backend-evidence/wp0.4-*`.

Initial boundary tests reproduced the actual privacy/retention bugs. The first run also
used a nonexistent server `port` accessor; corrected to the real public `endpoint_url`.
The corrected red run (exit 1, `wp0.4-boundaries-red-corrected.log`) showed:

```text
7 failed, 1 passed in 0.32s
```

Failures were an unauthenticated peer receiving a broadcast, dictionary mutation during
broadcast, plaintext payload/error/address persistence, noncritical durable records,
noncritical eviction of pending critical ACKs, content recovery and unsanitized legacy data.
The auth-disabled compatibility case already passed.

Missing error/event APIs failed first (`wp0.4-api-red.log`, exit 2, missing `ipc_errors`;
`wp0.4-events-red.log`, exit 1):

```text
1 error in 0.13s
56 failed in 0.51s
```

Additional delivery tests first failed (`wp0.4-delivery-red-corrected.log`, exit 1):

```text
4 failed, 49 deselected in 1.39s
```

They exposed the closed-peer false positive and missing event helpers. The first version
of the queued-send fixture waited without a timeout on the missing API; that red run was
interrupted (exit 2), and the fixture was bounded before the corrected red run above.
Storage-port tests failed on its missing module (`wp0.4-outbox-storage-red.log`, exit 2):

```text
1 error in 0.10s
```

Wire/doc regressions failed first (`wp0.4-wire-red.log`, exit 1):

```text
3 failed, 4 passed, 61 deselected in 0.81s
```

Self-review added a regression for an extended record leaking a newly added payload field
through `asdict` (`wp0.4-outbox-allowlist-red.log`, exit 1):

```text
1 failed, 18 deselected in 0.22s
```

Fixed with reconstruction of the exact allowed metadata record before serialization.
A temporary-name collision test initially patched the shared uuid module with a non-UUID
fixture, so it failed earlier than intended (1 failed, 152 passed in 4.78s). Corrected it
to a real fixed UUID; no production behavior or assertion was relaxed.

Passing focused runs, all exit 0:

```text
# wp0.4-ipc-focused.log: new IPC/error/feature tests plus old bridge/auth/framing/runtime
129 passed in 7.34s
# wp0.4-foundations-focused.log: contracts, storage, path boundary, docs, architecture
238 passed in 2.47s
# wp0.4-integration-focused-final.log: full bridge journal scenario and RPC compatibility
153 passed in 4.65s
# wp0.4-storage-focused-final.log: final field allowlist, no-follow, migration, fault cases
91 passed in 1.76s
```

The full bridge scenario delivers stream, tool call, result, error, terminal status and
task event messages, injects a failed send, greps durable/in-memory pending state for
content markers, and ACKs every critical record. Owner wire content is retained; journal
content is absent. Other cases cover symlink files/parents, hard links, FIFO, shared-parent
refusal, permissions, replace failure, temporary collision, directory-fsync uncertainty,
capacity, oversized files, malformed legacy rows and restart ACK recovery.

## Full verification

Full Python (`wp0.4-pytest-full.log`, exit 0):

```text
TOTAL                                                      28752   4512    84%
================= 6514 passed, 8 skipped in 544.38s (0:09:04) ==================
```

The eight skipped node ids exactly match WP0.6. All 74 isolated real command-line shell
workloads passed. No Python warnings or new skips. The full suite used:

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX HOME="$PWD/.build/test-home" \
  CFFIXED_USER_HOME="$PWD/.build/test-home" \
  PLAYWRIGHT_BROWSERS_PATH="$PWD/.build/playwright" \
  poetry run pytest -W error::ResourceWarning \
  -W error::pytest.PytestUnraisableExceptionWarning
```

Ruff and mypy, both exit 0 (`wp0.4-ruff.log`, `wp0.4-mypy.log`):

```text
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 203 source files
```

Native debug build, full test run, release build and Xcode output:

```text
Build complete! (9.48 secs.)
✘ Test run with 1722 tests failed after 388.120 seconds with 8 issues.
Build complete! (85.72 secs.)
** BUILD SUCCEEDED **
```

Debug, release and Xcode exited 0. Full native tests exited 1, with exactly the eight
existing AXElementMapTests failing because their own fixture windows were unavailable.
There were no other native failures. CoreGraphics was checked both before the native
run and during the actual AX failures (`wp0.4-display-state.log`, exit 0):

```text
CGGetActiveDisplayList error=0, count=0
Main display asleep: True
Active display sleep states: []
```

This meets CODEX-PROMPT.md's explicit exception. These tests are not reported as passing;
they require an awake-display rerun before a complete native/live validation claim.
No skip or assertion was weakened. `everyRemainingStubIsBackendBlocked` passed; all 62
markers remain. Existing unrelated native compiler warnings remain; no Swift source changed.

Exact argv, durations and exit codes are in `wp0.4-native-results.json`. The sequential
commands were `swift build`, `swift test --no-parallel`, `swift build -c release`, all with:

```sh
--package-path ui --scratch-path .build/codex --cache-path .build/swift-cache \
--config-path .build/swift-config --security-path .build/swift-security \
--disable-automatic-resolution
```

```sh
xcodebuild build -project ui/AIAgent.xcodeproj -scheme AIAgentApp \
  -destination 'platform=macOS' -derivedDataPath "$PWD/.build/xcode" \
  -disableAutomaticPackageResolution -skipPackageUpdates -jobs 2 CODE_SIGNING_ALLOWED=NO
```

All native commands used fake HOME/CFFIXED_USER_HOME, `.build/module-cache` for both
module caches, and unset inherited virtualenv and real Keychain/AX opt-ins. No product app
was launched. `git diff --check` passes. Main was rechecked and remains `5008be3`.

## Self-review and remaining limits

Reviewed against WP0.4, D-10/D-24, P0-D10/D17/D18, A-18/H1/H4, canonical interfaces and
CLAUDE security/ring rules. No shell/classifier/SandboxProfile/ShellSession behavior changed.
The approved A-24 administrator escalation remains intact. No handler, tool schema,
model-visible function, Swift required feature or UI stub was added/removed.

P0's generic JSON checks enforce envelope shape, not the semantic ids/enums/counts-only
rule; future phase-specific event builders must enforce their payload choices. P2 owns
TaskJournal sequencing and P6 owns history deletion of all three reliability files.
There is no payload replay; any future replay storage must be sealed with the outbox key.
Existing operation-journal and active-request behavior is not reimplemented here.
An unsafe/over-capacity legacy outbox refuses startup instead of silently dropping ACKs;
an oversized file is not read or rewritten. This package does not erase legacy content
from inaccessible/refused storage, filesystem snapshots or backups.

All tests use fake HOME/CFFIXED_USER_HOME, temp data and loopback fixtures. No owner data,
Keychain, external website, product-app launch, main merge or push. Fixture tests do not
establish hardware authentication or live product readiness.
