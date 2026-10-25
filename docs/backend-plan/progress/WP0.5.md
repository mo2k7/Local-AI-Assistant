# WP0.5 — Owner-authentication port and shared clock

Status: **Done**, including the full matrix under the prompt's explicit eight-test
AX/display-asleep exception.
Branch: `codex/backend-p0-wp0.5-owner-auth-clock`, based on `2ff54cf` after verified
WP0.4 integration `eae3429` (implementation `d15a746`). Main remains `5008be3`.

## Change and adaptation

Added the canonical frozen OwnerAuthClaim/OwnerAuthResult types, verifier protocol,
asserted verifier, reason mapping and safe audit fields. `tool.confirm` constructs its
claim with the confirming connection id and uses the injected verifier instead of
reading the raw parameter itself. Production main always composes the asserted adapter.
The legacy uninitialized-test-fixture fallback preserves literal-True T0 semantics.

Rechecked the current constructor and handler instead of using the stale spec anchors:
InfrastructureHandlers starts at line 109, its optional approval/checkpoint dependencies
were at 146–153, the confirmation handler at 684, and the only direct authentication
claim read in all production Python at 743. Main's construction was at 595. The existing
same-client check still runs before any authentication claim is evaluated; pending
future handling, yes/no result, decision tuple, acknowledgement and guard scopes stay
unchanged. No parallel approval implementation, RPC or tool route was added.

Two defensive adaptations to the spec's illustrative helper: a verifier result must be
literal True, so malformed truthy results fail closed; and verifier exceptions produce
only a generic method-named warning, without exception text/trace that could contain
claim or signature bytes. Dedicated tests cover both. No exception becomes an approval.

The new architecture guard forbids direct owner_authenticated reads outside the dedicated
contract module, requires actual main injection, and checks the asserted adapter's
imports. Protocol section 1 and its executable example explicitly distinguish asserted
trust from P8's future signed biometric proof. A-24's administrator-command escalation
is unchanged; this package neither enables silent sudo nor removes approved sudo.

Added the stdlib Clock port, SystemClock using nanoseconds divided into integer
milliseconds, and a test-only ManualClock whose wall clock can jump independently.
As specified, no SystemClock consumer is composed yet; P1/P2 own the first consumers.
Contracts are not added to eager ports/__init__ imports. Main is 1,407 lines, below its
1,500-line limit. No Swift source, optional/required feature set or UI stub changed;
all 62 markers remain.

## Tests first

Raw evidence is `.build/backend-evidence/wp0.5-*`.

Before implementation, handler/architecture tests (`wp0.5-handler-red.log`, exit 1):

```text
================= 10 failed, 5 passed, 25 deselected in 0.97s ==================
```

The old handler trusted the parameter rather than the injected verifier, did not supply
the connection-bound claim, and approved despite a failing/malformed verifier. The
legacy literal-True behavior and wrong-client refusal already passed. Architecture
failures identified the direct read, missing production injection and missing adapter.

Missing contract/clock tests (`wp0.5-contracts-red.log`, exit 2):

```text
============================== 2 errors in 0.10s ===============================
```

Both failed collection because their modules did not exist. The wire example failed
before its doc change (`wp0.5-doc-red.log`, exit 1):

```text
======================= 1 failed, 10 deselected in 0.35s =======================
```

## Focused verification

New contract, adapter, composition, handler, clock, architecture and doc tests, plus the
unmodified permission-grants, approval-contract and computer-use IPC suites
(`wp0.5-focused.log`, exit 0):

```text
============================= 167 passed in 21.63s =============================
```

Cases cover literal True versus absent/false/string/numeric/object/array claims, raw
asserted/envelope/connection preservation, reason precedence, frozen value objects,
content-free audit fields, port-controlled approval, exception privacy, malformed
verifier results, existing T0 fallback, and ownership-before-authentication. Clock tests
cover epoch milliseconds, 1,000 monotonic reads, advancement and backwards wall jumps.

Ruff and mypy (`wp0.5-ruff.log`, `wp0.5-mypy.log`), both exit 0:

```text
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 207 source files
```

`git diff --check` passed. `test_permission_grants.py`, `test_approval_contract.py`,
`test_cu_live_ipc.py` and all `tests/integration/shell_workload` sources are byte-unchanged.

## Full verification

Full Python (`wp0.5-pytest-full.log`, exit 0):

```text
TOTAL                                                      28831   4512    84%
================= 6568 passed, 8 skipped in 545.76s (0:09:05) ==================
```

The eight skipped node ids exactly match WP0.4. All 74 isolated real command-line shell
workloads passed. No Python warnings or new skips. The command was:

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX HOME="$PWD/.build/test-home" \
  CFFIXED_USER_HOME="$PWD/.build/test-home" \
  PLAYWRIGHT_BROWSERS_PATH="$PWD/.build/playwright" \
  poetry run pytest -W error::ResourceWarning \
  -W error::pytest.PytestUnraisableExceptionWarning
```

Native debug build (`wp0.5-swift-build.log`, exit 0), full tests
(`wp0.5-swift-test.log`, exit 1), release (`wp0.5-swift-release.log`, exit 0)
and Xcode (`wp0.5-xcode-build.log`, exit 0):

```text
Build complete! (1.96 secs.)
✘ Test run with 1722 tests failed after 388.917 seconds with 8 issues.
Build complete! (7.62 secs.)
** BUILD SUCCEEDED **
```

Exactly the eight existing AXElementMapTests failed to obtain their fixture windows.
CoreGraphics confirmed the display asleep before the run and again during the native
run after those failures (`wp0.5-display-state.log`, exit 0):

```text
CGGetActiveDisplayList error=0, count=0
Main display asleep: True
Active display sleep states: []
```

The prompt's explicit exception applies; these are not passing tests and need an
awake-display rerun before a complete native/live claim. No other test failed, and no
skip/assertion was weakened. The remaining-stub invariant passed. Existing native compiler
warnings remain; no Swift source changed.

Exact native argv, durations and exits are in `wp0.5-native-results.json`. Commands were
`swift build`, `swift test --no-parallel`, `swift build -c release`, with common arguments:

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

Native commands used fake HOME/CFFIXED_USER_HOME, `.build/module-cache` for both module
caches, and unset inherited virtualenv and real Keychain/AX opt-ins. Main was rechecked:
`5008be3`. `git diff --check` passed.

## Self-review and limits

Reviewed against WP0.5, D-01/A-12, canonical names and security/ring rules. Only the port
module reads owner-auth params. The factory and adapter are the P8 replacement point;
future signed verification must preserve connection/method/params binding and fail closed.
The optional constructor fallback is the plan's compatibility path; main's injected
factory is enforced by tests. This package creates no authentication bypass or new
method accessible to the model.

Asserted mode remains the already accepted authenticated-app trust, not backend proof
of a Touch ID event. All tests use fake claims/verifiers and isolated stores. No real
sudo, biometrics, Keychain, owner data, external website or product app was used. Future
phase callers own the new clocks and audit-field wiring. No production/live claim is
made from these fixture tests.
