# WP0.6 — Swift feature accessors and structured refusals

Status: **Done**, including the full matrix under the prompt's explicit
eight-test AX/display-asleep exception.
Branch: `codex/backend-p0-wp0.6-swift-foundations`, based on `f3d1904` after WP0.3
integration `fe00668`. Main remains `5008be3`.

## Change and adaptation

Added `AppState.backendFeatures` and `supportsBackendFeature(_:)`, forwarding to
the existing authenticated IPC feature set. Added
`IPCRequestError.refused(reason:message:data:)`, its `reason` / `refusalData`
accessors, and routing in the existing pending-RPC error path. A string reason
keeps the original message and all nested JSON data. Missing/non-string reasons
retain the exact existing backend-error path; unknown strings remain structured
for forward compatibility. No other transport/prompt error path changed.

Rechecked the cited anchors against current code:

- WP0.1 already supplied `IPCClient.backendFeatures`, `supports(_:)`, assignment
  after successful hello and clearing at every authentication reset. Reused
  those instead of duplicating them. The baseline locations were 327/329,
  1114–1115, 543–544, 1138–1139 and 1156–1157.
- `IPCRequestError` was at `IPCClient.swift:273` and its real pending-RPC error
  continuation at 1361–1364; `sendRPC` was at 1442. Both `type:error` and an error
  within `type:result` arrive through the same dispatcher path. The tests drive
  both over a loopback WebSocket with the real parser/client/continuations.
- `ErrorData.data` already decodes `[String: AnyCodable]?` at
  `MessageProtocol.swift:302–305`. No new wire field or parallel decoder.
- `shellAllowListService` moved to `AppState.swift:2738`. Its two adjacent pure
  accessors are source-checked without initializing the product singleton.
- Reused `FakeShellBackend`, adding optional scripted RPC replies with real
  request ids. All existing fake behavior and security assertions are unchanged.
- Swift's compiler flagged the new enum's type-erased payload as non-Sendable.
  The production constructor receives only the decoder's immutable JSON value
  tree. Documented that invariant and confined `@unchecked Sendable` to this
  error enum; `AnyCodable` itself was not broadly declared Sendable. Future
  constructors must preserve the owned JSON-only payload boundary.

Added `BackendFeatureSetTests.swift` to both SwiftPM discovery and the Xcode test
group/source phase. The existing `requiredBackendFeatures` block is byte-identical
(SHA-256 pinned in the test). No backend feature, method, handler, payload shape,
approval behavior or UI stub changed. All 62 UI stubs remain. Protocol prose and
change log describe the accessors and refusal interpretation; no future feature
is advertised.

## Tests first

The initial tests ran against unchanged production code (`wp0.6-red.log`, exit 1):

```text
✘ Test appStateForwardsFeatureAccessors() failed after 0.014 seconds with 2 issues.
↳ A reason-bearing refusal was collapsed into a legacy backend error
✘ Test errorWithStringReasonThrowsRefused(envelope:) failed after 0.005 seconds with 4 issues.
✘ Test run with 9 tests failed after 0.118 seconds with 6 issues.
```

This was a behavioral failure, not a compile failure: the app accessors were
absent, and both refusal envelopes became legacy `.backend` errors. Existing
feature storage/clearing, rejection, reconnect and legacy error tests passed.

The first implementation passed all 11 focused tests
(`wp0.6-focused-first.log`, exit 0), while revealing the concurrency warning
described above:

```text
Build complete! (83.76 secs.)
✔ Test run with 11 tests passed after 0.114 seconds.
```

Final focused native run (`wp0.6-focused.log`, exit 0) covers feature/error
behavior, shell IPC/allow-list compatibility, permissions and the stub invariant:

```text
✔ Test run with 72 tests passed after 20.923 seconds.
```

Nested dictionaries/arrays/bools/numbers/null survive unchanged. Absent, null,
numeric, boolean, array and object reasons keep legacy errors; unknown and empty
string reasons stay structured. The new enum warning is gone. Existing unrelated
Swift warnings remain.

## Verification

All raw logs are `.build/backend-evidence/wp0.6-*`. Native focused commands used
`swift test --filter BackendFeatureSetTests`, then
`--filter 'BackendFeatureSetTests|ShellIPCHandlerTests|ShellAllowList|PermissionBackend|MessageProtocol|RegressionFlow|everyRemainingStubIsBackendBlocked'`.
Both use `--no-parallel` and the package/scratch/cache/config/security arguments
from the full matrix below.

Protocol test (`wp0.6-protocol.log`), Ruff and mypy, all exit 0:

```text
============================== 8 passed in 0.53s ===============================
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 199 source files
```

Full Python (`wp0.6-full-pytest.log`, exit 0):

```text
TOTAL                                                      28454   4524    84%
================= 6405 passed, 8 skipped in 547.21s (0:09:07) ==================
```

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX HOME="$PWD/.build/test-home" \
  CFFIXED_USER_HOME="$PWD/.build/test-home" \
  PLAYWRIGHT_BROWSERS_PATH="$PWD/.build/playwright" \
  poetry run pytest -W error::ResourceWarning \
  -W error::pytest.PytestUnraisableExceptionWarning
```

The eight skipped node ids exactly match WP0.3. All 74 real command-line shell
workloads passed. No Python warnings or new skips.

Native debug build (`wp0.6-swift-build.log`, exit 0):

```text
Build complete! (2.56 secs.)
```

Full native tests (`wp0.6-swift-test.log`, exit 1):

```text
✘ Test run with 1722 tests failed after 389.060 seconds with 8 issues.
```

Exactly the eight existing AXElementMapTests failed to obtain their own fixture
window; no other test failed. CoreGraphics was checked during the run
(`wp0.6-display-state.log`, exit 0):

```text
CGGetActiveDisplayList error=0, count=0
Main display asleep: True
Active display sleep states: []
```

This is CODEX-PROMPT.md's explicit exception. These tests are not reported as
passing, skipped or weakened. The full native run includes all 11 new tests and
the existing stub invariant. AX must be rerun with an awake display before a
complete native/live validation claim.

Release and Xcode builds, both exit 0 (`wp0.6-swift-release.log` and
`wp0.6-xcode-build.log`):

```text
Build complete! (91.87 secs.)
** BUILD SUCCEEDED **
```

Exact native argv, timings and exit codes are in `wp0.6-native-results.json`.
Commands are `swift build`, `swift test --no-parallel`, `swift build -c release`
with common arguments:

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

All native commands set HOME/CFFIXED_USER_HOME to `.build/test-home`, both module
cache variables to `.build/module-cache`, and unset inherited virtualenv and
real Keychain/AX opt-in variables. `git diff --check` passes.

## Self-review and limits

Reviewed the final diff against WP0.6, D-11/D-24/P0-D19, canonical interface
names and the repository's security invariants. The existing shell-install
feature gate and required feature set remain intact. Consumers of legacy
method-not-found errors still receive `.backend` when the reason is absent.
Later phases own surface-specific mapping and stub removal. A-19 reply paging
and the explicit native frame limit remain assigned to the P2/P6 handler work
(review H7); this package introduces no new or larger payload.

Tests use a loopback fake backend and fake HOME/CFFIXED_USER_HOME, with real
Keychain/AX opt-ins unset. No product app, external website, owner data or
Keychain was used. Complete live behavior and production readiness are not
claimed from these fixture tests.
