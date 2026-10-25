# WP0.3 — Protocol skeleton and UI-only reachability guards

Status: **Done**, including the full matrix under the prompt's explicit
eight-test AX/display-asleep exception. No Swift code changed in this package.
Branch: `codex/backend-p0-wp0.3-ui-only-guard`, based on `e1883e9` after the
verified main synchronization `ac222a7` (main `5008be3`).

## Change and adaptation

Expanded the existing `docs/redesign-protocol.md` rather than replacing it. Its
WP0.1 install-protection and A-24 administrator examples remain executable, with
all their existing assertions retained. The new skeleton defines conventions,
the 17 error reasons, the exact UI-only method list and the later method/event/
enum sections. Empty sections explicitly do not advertise future capabilities.
The only listed feature is the already implemented `shell.install_protection.v1`.
H5's truncated digest format, A-6 narrowing and A-18 content exclusions are
included; helpers and owner authentication remain assigned to WP0.4/WP0.5.

Added the fixed D-21 regression constant and guards for schema declarations,
schema ids/titles, permission-tool enums, real validator rejection, the built
system prompt, registered plugins, computer-use actions, IPC-name collisions and
validation before device dispatch. Added `tests/regression/__init__.py` for the
shared constant import. The protocol parser rejects duplicate/malformed example
markers, invalid/non-finite JSON, missing sections and mismatched tables.

Rechecked the old anchors against the merged code:

- `composition.py:38` requires `event_bus` when building the strict executor;
  the test passes `None` and uses temporary memory/audit paths. Async plugins
  remain at `composition.py:110`.
- `build_system_prompt` is now `system_prompt.py:254`; the test builds it with
  the real schema catalog.
- `_auth_feature_list` is now `ipc/server.py:313`, with its base set at 315.
  The AST guard reads that set plus literal registrations in main/composition.
- The model validator is at `core/orchestrator.py:1481`, before device-proxy
  dispatch at 2306. Existing enforcement already rejects UI-only method names;
  no parallel production gate was added.

No production code, wire payload, handler registration, feature advertisement,
Swift source, security assertion or UI stub changed. All 62 stub markers remain.

## Tests first

`wp0.3-red.log`, exit 1:

```text
FAILED tests/unit/test_redesign_protocol_doc.py::test_error_reason_table_matches_contract
FAILED tests/unit/test_redesign_protocol_doc.py::test_ui_only_list_matches_regression_constant
FAILED tests/unit/test_redesign_protocol_doc.py::test_every_documented_method_is_ui_only_and_has_examples
FAILED tests/unit/test_redesign_protocol_doc.py::test_every_documented_event_has_scope_domain_and_example
FAILED tests/unit/test_redesign_protocol_doc.py::test_doc_states_audit_content_rule
======================== 5 failed, 115 passed in 1.00s =========================
```

The five failures were the absent skeleton sections. The existing production
reachability checks and both earlier protocol examples already passed.

After adding the document, `wp0.3-focused.log`, exit 0:

```text
============================= 120 passed in 0.88s ==============================
```

The focused command was `poetry run pytest
tests/regression/test_ui_only_methods_unreachable.py
tests/unit/test_redesign_protocol_doc.py --no-cov -q`, with inherited virtualenv
variables removed and HOME/CFFIXED_USER_HOME set to `.build/test-home`.

## Full verification

Raw evidence is under `.build/backend-evidence/wp0.3-*`.

`wp0.3-full-pytest.log`, exit 0:

```text
TOTAL                                                      28454   4524    84%
================= 6405 passed, 8 skipped in 544.64s (0:09:04) ==================
```

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX HOME="$PWD/.build/test-home" \
  CFFIXED_USER_HOME="$PWD/.build/test-home" \
  PLAYWRIGHT_BROWSERS_PATH="$PWD/.build/playwright" \
  poetry run pytest -W error::ResourceWarning \
  -W error::pytest.PytestUnraisableExceptionWarning
```

The skipped node ids exactly match the eight in the verified main-sync run.
All 74 isolated command-line shell workloads passed. No warnings or new skips.

Native debug build, exit 0 (`wp0.3-swift-build.log`):

```text
Build complete! (1.61 secs.)
```

Full native tests, exit 1 (`wp0.3-swift-test.log`):

```text
✘ Suite AXElementMapTests failed after 121.131 seconds with 8 issues.
✘ Test run with 1711 tests failed after 389.385 seconds with 8 issues.
```

Every issue is an existing AXElementMapTests fixture whose own window was not
visible to AX. No other test failed. The display was independently checked
through CoreGraphics during that run (`wp0.3-display-state.log`, exit 0):

```text
CGGetActiveDisplayList error=0, count=0
Main display asleep: True
Active display sleep states: []
```

This meets CODEX-PROMPT.md's sole native-test exception. These eight tests are
**not reported as passing**, skipped or weakened. They must run with an awake
display before claiming complete live/native validation. The immediately prior
verified main-sync run passed all 1,711 native tests on the same Swift sources.

Release and Xcode builds both exit 0 (`wp0.3-swift-release.log`,
`wp0.3-xcode-build.log`):

```text
Build complete! (7.75 secs.)
** BUILD SUCCEEDED **
```

Exact native argv, durations and exit codes are in `wp0.3-native-results.json`.
The commands were `swift build`, `swift test --no-parallel`, and
`swift build -c release`, with common options:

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

Native commands used HOME and CFFIXED_USER_HOME under `.build/test-home`, both
module-cache variables under `.build/module-cache`, and unset the real Keychain/
AX opt-ins and inherited virtualenv variables. `git diff --check` passes. The
stub count remains 62; the full native stub invariant passed.

`wp0.3-ruff.log` and `wp0.3-mypy.log`, both exit 0:

```text
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 199 source files
```

## Self-review and limits

Reviewed against WP0.3, D-21/D-23/D-24, A-6/A-8/A-18, review H5 and the repository
security invariants. The static registration/order checks supplement actual
schema/plugin/prompt checks; this package does not introduce new capabilities.
WP0.4 must replace the temporary reason/domain constants with production imports
and add its envelope examples. Later WPs add their methods/events/enums and
tests in the same commit. No live product app, external website, owner data or
Keychain was used, and no end-to-end production-readiness claim is made.
