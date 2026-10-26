# WP0.1 — Always-blocked paths and install protection

Status: **Done and integrated** into `codex/backend-plan` through `708782a`;
WP0.1b followed in `5f7e2f2`, completing the required first pair. Implementation
and A-24 resolution: `1375cf0` and `3cc2125`. Branch:
`codex/backend-p0-wp0.1-blocked-paths`, based on `7f15ef0`. No app launch,
production Keychain access, push, or main merge was performed. WP0.1b/C1 is
still required before this first security pair can ship.

## Implementation and adaptations

- One immutable `BlockedSet` is composed for files and prompt input paths. It
  checks lexical and resolved spellings before existence/root checks, including
  case, Unicode, data-volume aliases, install files, the real virtualenv target,
  configured memory/audit locations and shared-directory store names.
- The overnight files implementation already has reviewed plans, exact protected
  path grants, runtime entry checks, recursive fingerprints and staged moves.
  These are extended, not replaced. An owner read/apply grant cannot lift an
  always-blocked path. Ancestor operations inspect descendants before reading
  fingerprints or moving a tree; denied children are pruned before scan reads.
- A-21 preserves the current cloud exceptions. iCloud Drive itself is ordinary;
  CloudStorage is ordinary only *inside* a provider, not at the provider root or
  container. Other apps' iCloud containers stay blocked. Explicit P3 lifts will
  replace this compatibility flag. Independent app-state/install denies win.
- H3/M9: Trash uses owned, real directories and held file descriptors, checks the
  final destination, and renames exclusively. A cross-volume attempt tries the
  source root's Trash; it never falls back to copying and unlinking owner data.
  Read/info/copy/scan/fingerprint/parent creation use no-follow parent walks.
  Copy verifies the opened source is still regular before creating a destination.
- Optional Spotlight metadata is queried only through the held descriptor. If
  `mdls` cannot index `/dev/fd`, metadata stays unavailable; there is no unsafe
  filename fallback. Main stat fields still describe the held inode.
- A-17/H2 expands this WP beyond the phase spec's original Python-only scope.
  The backend pins dotenv to its install and accepts only model/provider keys
  there; all security and unknown future flags retain process-launch authority.
  The unsafe `/tmp/agent_libs` import injection was also removed from browse_web.
- The backend sends immutable install/virtualenv `hard_denied_writes` in every
  chat and computer-use shell run. Swift validates the policy and applies it
  after all ordinary/git grants. Ancestor renames are denied too. Both sides
  negotiate `shell.install_protection.v1`; old peers honestly lose shell support.
  The required backend feature list is unchanged. This introduces only the
  feature-state plumbing needed now; the remaining WP0.6 work is not claimed.
- Wire changes are documented in `docs/redesign-protocol.md`, the shell protocol
  and the computer-use protocol/fixture. No UI stub is removed by this WP.
- Equivalent spec scenarios share parametrized tests (case/dot-dot, file/directory
  links, both /private/var storage aliases, and direct mutation variants). Default
  construction is exercised by the blocked-read and forged-engine-plan regressions.

## Rechecked source anchors

The phase was written against `c4dc0b3`; this work started at `7f15ef0`.
The path-security helper still had no always-blocked set. FilesPlugin's
constructor/read/approval paths and FileChanges were substantially larger than
the cited `112`/`34` anchors. The actual constructor/read paths, scoped approvals,
runtime engine checks, cloud walk targets, recursive fingerprint and undo entry
points were inspected before editing. The native `SandboxProfile` already denied
home dotfiles and git autorun paths but explicitly allowed reads; no read denial
is inferred from it. IPC auth/client/event anchors had moved to approximately
132/313/598/878, and AppState lifecycle/reset anchors to 3184/4324. Existing
`bind_request_sender` and approval machinery remain authoritative for later WPs.

## Fixture and baseline repairs

- Existing shell tests/workload fixtures now advertise and forward the mandatory
  install policy; their approval/security assertions are retained.
- Startup test config fixtures now supply memory and audit locations.
- The cross-volume repo fixture simulates EXDEV only across volumes; same-volume
  Trash renames work, matching production. Existing final-state checks remain.
- The AX identity test's obsolete full equality expected point reads to invent
  traversal ancestry. It now checks map ancestry exactly, point-read ancestry
  empty, and equality of every remaining field. No guard/action check was relaxed.
- Native tests use both `HOME` and `CFFIXED_USER_HOME`: a read-only probe confirmed
  Foundation ignores HOME alone. The cfprefsd escape regression uses a disposable
  preferences directory for both the attack and read/cleanup subprocesses.
- Baseline Ruff errors were repaired without adding ignores: import ordering/
  explicit re-export, unused bindings, and inline statements in old evidence
  scripts. Those historical scripts were not executed. The existing read_screen
  mixed sentinel/result type was replaced by a separate timeout boolean for mypy.

## Verification evidence

All paths below are local logs under `.build/backend-evidence/`. Tests use
Python 3.13 in this worktree's `.venv`, unset inherited virtualenv variables,
fake HOME, local WebKit fixtures and isolated native build/cache paths.

Security regressions were run red before their fixes: blocked reads and
composition, startup dotenv, poisoned Trash, parent-swap reads/mkdir/undo/scan,
opened FIFO replacement, shell policy negotiation, install writes, ancestor
renames and native git-helper races. The output summaries below are copied from
the logs; failing intermediate runs are retained rather than erased.

## Pending / residual scope

- **PA-24 was resolved by the owner on 2026-10-25 as accepted A-24:** retain admin
  commands, blocked until each exact command is approved with Touch ID escalation.
  The existing unsandboxed argv route stays. Its card now explicitly names the
  administrator scope and discloses access to agent code, environment and stores.
  Mandatory install protection applies to sandboxed runs; no unconditional denial
  is claimed for an explicitly approved administrator command.
- Native git restoration/quarantine helper races were reproduced before the fix.
  Both now check the install deny and use held, no-follow parents. The regression
  also asserts its swap actually ran; safe early refusal cannot hide a missed test.
  Ordinary git operations pass the unchanged existing suites.
- The earlier checkpoint's verification gates below passed. A-24's final full
  verification is recorded separately below before integration.
- P2 will reduce the inherited 200,000-entry fingerprint bound as H6 specifies;
  this WP preserves its digest format and the existing performance budget.
- This is fixture/build evidence, not live macOS app validation. The task forbids
  launching the app or touching real owner data. External owner-process attacks
  remain outside A-12's model threat boundary.


### `baseline-ready-pytest.log`

```text
=========== 5409 passed, 8 skipped, 11 warnings in 482.57s (0:08:02) ===========
```

### `wp0.1-red-behavior.log`

```text
========================= 71 failed, 6 passed in 1.17s =========================
```

### `wp0.1-red-startup-trash.log`

```text
========================= 16 failed, 1 passed in 0.89s =========================
```

### `wp0.1-red-parent-mkdir.log`

```text
============================== 2 failed in 0.31s ===============================
```

### `wp0.1-red-undo-parent.log`

```text
============================== 1 failed in 0.35s ===============================
```

### `wp0.1-red-opened-inode.log`

```text
======================= 2 failed, 10 deselected in 0.23s =======================
```

### `wp0.1-red-scan-parent.log`

```text
======================= 2 failed, 12 deselected in 0.33s =======================
```

### `wp0.1-red-shell-wire.log`

```text
====================== 4 failed, 115 deselected in 1.64s =======================
```

### `wp0.1-red-swift-install.log`

```text
✘ Test run with 4 tests failed after 0.537 seconds with 24 issues.
```

### `wp0.1-red-swift-ancestor-negotiation.log`

```text
✘ Test run with 6 tests failed after 0.489 seconds with 3 issues.
```

### `wp0.1-red-swift-native-restore.log`

```text
✘ Test run with 6 tests failed after 1.444 seconds with 1 issue.
```

### `wp0.1-targeted-first.log`

```text
============================= 117 passed in 1.12s ==============================
```

### `wp0.1-shell-python-second.log`

```text
============================= 340 passed in 22.62s =============================
```

### `wp0.1-python-followup.log`

```text
============================= 667 passed in 34.44s =============================
```

### `wp0.1-swift-install-second.log`

```text
✔ Test run with 11 tests passed after 0.752 seconds.
```

### `wp0.1-full-pytest-first.log`

```text
No terminal summary recorded.
```

### `wp0.1-full-swift-first.log`

```text
✘ Test run with 1652 tests failed after 75.786 seconds with 5 issues.
```

### `wp0.1-swift-ax-isolated.log`

```text
✘ Test run with 1 test failed after 0.203 seconds with 1 issue.
```

### `wp0.1-ruff.log`

```text
All checks passed!
```

### `wp0.1-mypy.log`

```text
Success: no issues found in 192 source files
```

### `wp0.1-full-pytest-second.log`

```text
====== 2 failed, 5542 passed, 8 skipped, 11 warnings in 543.33s (0:09:03) ======
```

### `wp0.1-python-timing-isolated.log`

```text
========================= 1 failed, 1 passed in 10.75s =========================
```

### `wp0.1-red-swift-native-helpers-second.log`

```text
✘ Test run with 2 tests failed after 0.896 seconds with 3 issues.
```

### `wp0.1-swift-native-helpers.log`

```text
✘ Test run with 51 tests failed after 9.901 seconds with 27 issues.
```

### `wp0.1-swift-native-helpers-second.log`

```text
✔ Test run with 51 tests passed after 9.784 seconds.
```

### `wp0.1-scan-descriptor.log`

```text
========================= 1 failed, 23 passed in 8.32s =========================
```

### `wp0.1-scan-descriptor-second.log`

```text
============================== 24 passed in 8.17s ==============================
```

### `wp0.1-full-swift-second.log`

```text
✔ Test run with 1656 tests passed after 56.858 seconds.
```

### `wp0.1-ruff-final.log`

```text
All checks passed!
```

The second full Python run's two failures were the 20,000-entry scanner deadline
and the existing 40,000-entry shell walk timing. Isolated, the shell passed but
the scanner still failed: reopening every ancestor per file exhausted its budget.
The scanner now uses each held walk descriptor for metadata, checking the folder
identity once per directory. The intermediate descriptor optimization failed the
parent-swap regression; the final version keeps that regression and passes all
24 focused scan/parent tests without changing any timing limit.

The first native helper fix rejected ordinary git snapshots because Foundation
standardizes existing `/private/var` paths to `/var`, a system symlink. A disposable
standalone probe confirmed errno 20 for that spelling. The helper expands only
macOS's fixed `/var`, `/tmp` and `/etc` aliases, then refuses every other symlinked
parent. The 51 focused tests and subsequent full 1,656-test run pass.

## Final checkpoint verification (2026-10-23)

Every command exited 0. Python baseline was 5,409 passed / 8 skipped; the
checkpoint is 5,544 passed / 8 skipped (+135 tests, no new skips). Native test
count is 1,656, with no failures. Both scan timing cases that failed during the
previous full run passed in the final full run. No timing limits or security
assertions were removed to obtain this result.

Common Python command environment:

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX \
  HOME="$PWD/.build/test-home" CFFIXED_USER_HOME="$PWD/.build/test-home" \
  PLAYWRIGHT_BROWSERS_PATH="$PWD/.build/playwright" poetry run <command>
```

Native checks used the same HOME/CFFIXED_USER_HOME, unset opt-in Keychain/AX
variables, module cache `.build/module-cache`, scratch `.build/codex` and
worktree-local Swift cache/config/security directories. Package resolution was
disabled; dependencies had already been installed. Exact build commands:

```sh
swift build --package-path ui --scratch-path .build/codex --cache-path .build/swift-cache --config-path .build/swift-config --security-path .build/swift-security --disable-automatic-resolution -j 2
swift test --package-path ui --scratch-path .build/codex --cache-path .build/swift-cache --config-path .build/swift-config --security-path .build/swift-security --disable-automatic-resolution
swift build -c release --package-path ui --scratch-path .build/codex --cache-path .build/swift-cache --config-path .build/swift-config --security-path .build/swift-security --disable-automatic-resolution -j 2
xcodebuild build -project ui/AIAgent.xcodeproj -scheme AIAgentApp -destination 'platform=macOS' -derivedDataPath "$PWD/.build/xcode" -disableAutomaticPackageResolution -skipPackageUpdates -jobs 2 CODE_SIGNING_ALLOWED=NO
```

Copied terminal output:

`poetry run pytest` (`wp0.1-full-pytest-third.log`):

```text
=========== 5544 passed, 8 skipped, 11 warnings in 483.70s (0:08:03) ===========
```

`poetry run ruff check .` (`wp0.1-ruff-final.log`):

```text
All checks passed!
```

`poetry run mypy agent_host` (`wp0.1-mypy-final.log`):

```text
Success: no issues found in 192 source files
```

`swift build` (`wp0.1-swift-build.log`):

```text
Build complete! (2.67 secs.)
```

`swift test` (`wp0.1-full-swift-second.log`):

```text
Build complete! (61.35 secs.)
✔ Test run with 1656 tests passed after 56.858 seconds.
```

`swift build -c release` (`wp0.1-swift-release.log`):

```text
Build complete! (113.24 secs.)
```

`xcodebuild build` (`wp0.1-xcode-build.log`):

```text
** BUILD SUCCEEDED **
```


Self-review covered the WP0.1 acceptance cases, A-2/A-17/A-21, H2/H3/M9/L1,
unchanged approval/guard enforcement, branch scope, protocol examples and the
current main delta. `main.py` is 1,400 lines (below the existing 1,500-line gate).
CLAUDE/AGENTS security sections match; their pre-existing redesign appendices
intentionally differ. No stub was removed.

Main had advanced to `b2a8e34` with Terminal-panel/continuity, launch packaging and
Finder-opening changes. Those commits do not change the backend security paths
edited here. `codex/infra-audit` has not been merged into main. It was not accessed.

To continue independent C1 work while PA-24 is pending, WP0.1b will be branched
from `codex/backend-plan` and take this checkpoint as a dependency merge. Neither
WP will be merged into the integration branch or declared Done until the pair's
policy and implementation requirements are met. This preserves separate WP
branches without pretending the unresolved sudo exception is verified away.


## A-24 resolution — owner-approved administrator commands (2026-10-25)

The owner chose to keep admin commands with escalation: "just block till approved
and approve on touch id and keep it as an admin command", then clarified "agent
can run it but it requires escalation". This resolves PA-24; no further policy
question is pending. The preceding pending text describes the earlier checkpoint.

Rechecked `main` `b2a8e34` at `ShellSession.swift:1792-1831`: the existing argv route
uses `ShellProcess.launchRaw`. Preserved that route and its `sudo -k`, fixed base
environment, capability refusal, no-password-input rule, timeout and output limits.
Added the host-owned "Run administrator command" title and first card reason:
"Runs as administrator outside the shell sandbox. Can change the agent's code,
environment and stored data." No wire shape or Swift production code changed.

Tests first: the new scope-disclosure regression failed on the old ordinary
command title. Seven real plugin/T0/confirmation-handler cases already proved the
existing enforcement: no run while pending; only literal true owner auth plus
Allow Once dispatches; missing/false/string/integer auth, denial and Always refuse;
replaying a consumed approval is rejected. Existing suites cover missing sudo
Touch ID configuration, per-run cards, saved-rule bypass attempts and auth failure.
The native card test uses fake authentication and waits for its completion. A
harmless executable stand-in writes only a temporary fixture's install-denied path,
then proves the next sandboxed write is still denied. No real sudo, Touch ID,
login Keychain or owner file was accessed.

Commands used the same isolated environment and scratch/cache paths as the earlier
checkpoint. Raw logs are under `.build/backend-evidence/`.

`wp0.1-a24-red.log` (exit 1; expected failed-first disclosure):

```text
E       AssertionError: assert 'Run command' == 'Run administrator command'
========================= 1 failed, 7 passed in 4.04s ==========================
```

`wp0.1-a24-focused-green.log` (exit 0; shell tool, real shell wiring, T0 contract):

```text
============================= 100 passed in 8.90s ==============================
```

`wp0.1-a24-doc-red.log` (exit 1; new administrator example absent), then
`wp0.1-a24-doc-green.log` (exit 0; example exercises actual T0 decision logic):

```text
========================= 1 failed, 1 passed in 1.60s ==========================
============================== 2 passed in 1.61s ===============================
```

`wp0.1-a24-native-baseline.log` (exit 0; existing native behavior, new scope/exception tests):

```text
Build complete! (87.35 secs.)
✔ Test administratorCardShowsScopeAndWaitsForOwnerAuthentication() passed after 0.001 seconds.
✔ Test administratorExceptionDoesNotLiftTheNextSandboxedRun() passed after 21.365 seconds.
✔ Test run with 2 tests passed after 21.405 seconds.
```

Full-suite verification below passed. The policy exception is intentional and
disclosed; the fixtures do not prove live Touch ID/PAM behavior. Owner-run live verification remains separate from these
permitted build/test checks.


### Final A-24 verification (all exit 0)

The full Python result is 9 tests above the earlier WP0.1 checkpoint, with
the same 8 skips. The native run adds 2 tests, retaining the existing opt-in
Keychain/AX skips. No tests were skipped or weakened to make this pass.

`wp0.1-a24-full-pytest.log`:

```text
TOTAL                                                      27024   4720    83%
=========== 5553 passed, 8 skipped, 11 warnings in 452.06s (0:07:32) ===========
```

`wp0.1-a24-ruff.log`:

```text
All checks passed!
```

`wp0.1-a24-mypy.log`:

```text
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 192 source files
```

`wp0.1-a24-swift-build.log`:

```text
Build complete! (1.08 secs.)
```

`wp0.1-a24-swift-test.log`:

```text
✔ Test run with 1658 tests passed after 258.288 seconds.
```

`wp0.1-a24-swift-release.log`:

```text
Build complete! (9.23 secs.)
```

`wp0.1-a24-xcode-build.log`:

```text
** BUILD SUCCEEDED **
```

Self-review checked the changed approval payload, real T0 confirmation path,
native authentication display, one-run administrator exception, A-17/H2/A-24,
and the unchanged computer-use refusal. CLAUDE/AGENTS security sections match;
`git diff --check` passes. No stub was removed. Main remains `b2a8e34`; the
infra-audit branch has not been merged into it. The complete first pair must
still be verified together before subsequent WPs begin.
