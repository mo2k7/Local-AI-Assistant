# WP0.1b — Shell reads of always-blocked paths (review C1)

Status: **verified implementation checkpoint; not Done or integrated while the
first pair's PA-24 policy conflict is unresolved**. This WP depends on the WP0.1
checkpoint `1375cf0`; PA-24 remains unresolved, so the first security pair is not
Done or integrated. The branch `codex/backend-p0-wp0.1b-sensitive-reads` was
created from `codex/backend-plan` (`7f15ef0`), then took the prerequisite through
dependency merge `eeec674`. Integration still contains neither unfinished WP.

## Implementation and adaptations

- `main.py` passes the same configured `BlockedSet` used by files and prompt
  paths into `register_shell`. Both the chat plugin's permission/execution
  classifiers and computer-use assessment receive it. Standalone classifiers
  construct their default from the supplied home, not the launcher's HOME.
- The existing classifier and approval machinery are extended. A blocked
  lexical or resolved argument, glob match, directory change, implicit working
  directory or recursive entry produces `SENSITIVE_READ_REASON` and disables
  Always. Custom memory/audit locations, install/real environment paths and
  symlink targets use the same immutable authority; A-21 cloud exceptions stay.
- Existing sensitive-name matches also disable Always: an early `.env` match
  must not hide a later blocked operand/entry from the no-persistence rule.
  Existing exact-command entries are ignored, and a stale `always` reply permits
  only that one run. Denial still dispatches nothing and remains sticky.
- An unverifiable command also cannot use Always. Variable expansion (including
  `$HOME`), arbitrary code and unknown cwd/targets can conceal a blocked read;
  exact matching of the command text does not make those targets known. The
  regression seeds an old allow entry and proves denial now prevents dispatch.
  Known, inspectable commands retain their existing Always eligibility.
- The old recursive name walk covered grep/rg only. C1 also requires du, find,
  archive creation and copying/syncing. Those handlers now inspect their source
  trees; recursive globs expand within bounds. Tar's successive `-C` operands
  use successive bases without changing the shell's working directory.
- Git object/LFS stores retain their name-only scan and entry-budget exemption;
  their names and links still receive blocked checks. No blob content is read
  during classification. Known blocked PEM files are rejected before a header
  read. Per-directory candidate caching avoids repeating every denied-prefix
  comparison for every ordinary file; it does not cache across commands.
- Git history/pathspec syntax can hide disk locations (`REV:path`, unqualified
  diffs and log patches). Repository discovery now checks the working root and
  linked git/common directories against the configured set, including invocations
  from a child directory or with `-C`. Existing ref parsing and hardening remain.
  Ruling 76b's exact-file `git blame` keeps its narrower working-file scope;
  blocked git/common metadata is still carded for it. A full-suite failure and
  an additional failing regression caught and corrected over-broad tree gating.
- Optional du/ls flags cannot consume a following source operand. Sync/copy
  inspection includes possible option values as well as positionals because scp
  and rsync give some flags different arities; colons do not exclude local paths.
- The existing 60,000-entry and 300 ms walk limits remain unchanged. A scan that
  exhausts a limit, cannot inspect a directory, or encounters an uninspected
  directory link cannot reuse Always. Dynamic file lists (`tar -T`, rsync
  `--files-from`, zip stdin names, find/du list options) likewise require a fresh
  card instead of trusting an unchecked source list.
- C1's inaccurate storage-map assertion is corrected: files hard-denies these
  paths; shell reads are carded, not OS-denied. A-4 and the stale P0 deferral now
  name WP0.1b, with P4 limited to swapping in P3's snapshot. Canonical interfaces,
  shell protocol and both repository rule files describe the actual behavior.
  No wire shape, Swift file or UI stub changes in this WP.

## Rechecked anchors and test adaptations

The spec's `classifier.py:68,402-427` anchors predate the current classifier.
The actual sensitive checks, `_Analysis` read/walk methods, git object-store
scanner, plugin `_prepare`/`_approve`, CU assessment and `register_shell` were
inspected before editing. Existing one-time approval, audit-before-dispatch,
exact allow-store persistence, write grants and computer-use guard behavior
remain authoritative.

The old "ordinary" find/du fixture recursively included a link to `.ssh`.
Its clean-command cases now search `src`, while new C1 cases explicitly require
a fresh card for protected trees. The touch test keeps its protected-write
assertion and additionally expects the C1 argument reason and no Always.
No security assertion is relaxed and no test is skipped.

The full suite also found two obsolete performance-reference assumptions. C1
intentionally changes approval classifications and makes incomplete walks fail
closed. The snapshot was reviewed: 256 classification changes, no newly read-only
or Always-enabled result, and all redaction bytes/digests unchanged. The existing
os.walk equivalence check remains for inspectable trees; separate real symlink
loop and inaccessible-directory cases now require an error and a fresh card.
The corpus's recursive host `/tmp` search now targets its own outside-root
fixture. Snapshot regeneration asserted that every scan stayed in the fixture;
account-home lookup was mocked and the walk clock frozen for determinism.
Of those changes, 159 are solely `offers_always: true → false` on already
unverifiable commands; no other assessment field changed in that final update.

## Tests first: real failure evidence

Raw logs are preserved in `.build/backend-evidence/wp0.1b-*.log` (ignored local
artifacts). These are excerpts from the commands' actual pytest output:

```text
# red-sensitive-reads: direct/default paths, composition and allow persistence
================= 37 failed, 3 passed, 83 deselected in 3.26s ==================
# red-recursive-links: implicit cwd, linked state and object-store paths
====================== 12 failed, 35 deselected in 1.63s =======================
# red-recursive-programs: missing du/find/copy/sync/archive walks
================== 8 failed, 4 passed, 42 deselected in 1.55s ==================
# red-globs-shortcuts: expansion, implicit find roots and Always after limits
================= 11 failed, 1 passed, 54 deselected in 0.47s ==================
# red-source-lists: mutable source lists and successive tar bases
================== 8 failed, 1 passed, 66 deselected in 0.37s ==================
# red-incomplete-walk: unreadable directories and deeper directory links
======================= 4 failed, 75 deselected in 0.26s =======================
# red-git-state: history syntax, repository discovery and linked metadata
====================== 15 failed, 79 deselected in 0.82s =======================
# red-source-options-isolated: optional flags and colon-containing local sources
======================= 6 failed, 94 deselected in 0.49s =======================
# red-unverifiable-reads-valid: expanded/code reads and a seeded exact allow
====================== 5 failed, 175 deselected in 0.64s =======================
# red-blame-scope: preserve Ruling 76b for an exact ordinary file
====================== 1 failed, 107 deselected in 0.46s =======================
```

The initial end-to-end test incorrectly expected CU rights to expose classifier
reasons. It was corrected to observe the real classifier result while exercising
the real composition. With only `main.py` and `composition.py` temporarily restored
to HEAD, the corrected regression failed for the actual missing injection:

```text
# red-composition (the exact working files were restored in finally)
============================== 1 failed in 2.11s ===============================
```

Earlier implementation runs recorded `3 failed, 183 passed` (walk cost plus the
incorrect CU assertion) and `4 failed, 1132 passed` (old fixture expectations).
The per-directory cache restored the existing walk budget; the corrected tests
retain the C1 requirement. Focused runs included:

```text
$ poetry run pytest tests/regression/test_shell_blocked_reads.py \
    tests/unit/test_shell_walk_limits.py tests/unit/test_shell_tool.py \
    tests/unit/test_shell_end_to_end.py --no-cov
============================= 177 passed in 14.25s =============================
$ poetry run pytest tests/regression/test_shell_blocked_reads.py tests/unit/test_shell_perf.py --no-cov
============================= 136 passed in 28.43s =============================
$ poetry run pytest tests/regression/test_shell_blocked_reads.py tests/unit/test_shell_tool.py --no-cov
============================= 180 passed in 4.69s ==============================
```

## Final verification

The final full Python rerun passed, as did every required automated gate. All commands use the isolated
`.build/test-home` for both HOME and CFFIXED_USER_HOME; native checks also isolate
their scratch/cache paths and do not enable Keychain or AX opt-ins. No product
app is launched. Lint passes; the initial mypy run found three option-helper
annotation errors, corrected by accepting `Collection[str]` (no runtime change).

Final Python evidence, on the final production/test changes (116 additional
tests versus the WP0.1 checkpoint, with the same eight existing skips):

```text
# wp0.1b-full-pytest-third.log, exit 0
TOTAL                                                      27170   4725    83%
=========== 5660 passed, 8 skipped, 11 warnings in 595.13s (0:09:55) ===========
```

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX \
  HOME="$PWD/.build/test-home" CFFIXED_USER_HOME="$PWD/.build/test-home" \
  PLAYWRIGHT_BROWSERS_PATH="$PWD/.build/playwright" poetry run pytest
env -u VIRTUAL_ENV -u CONDA_PREFIX \
  HOME="$PWD/.build/test-home" CFFIXED_USER_HOME="$PWD/.build/test-home" \
  poetry run ruff check .
env -u VIRTUAL_ENV -u CONDA_PREFIX \
  HOME="$PWD/.build/test-home" CFFIXED_USER_HOME="$PWD/.build/test-home" \
  poetry run mypy agent_host
```

The first full Python run exposed the stale classification snapshot and the old
walk-error expectation; both were corrected as described above. Its real result:

```text
FAILED tests/unit/test_shell_perf.py::test_optimisations_preserve_every_classification_and_redaction
FAILED tests/unit/test_shell_perf.py::test_walk_matches_os_walk - OSError: [E...
====== 2 failed, 5626 passed, 8 skipped, 11 warnings in 416.56s (0:06:56) ======
```

The second full Python run caught the exact-file blame scope above and a
benchmark timing overrun (`rename_files`: 101.92 ms/turn, existing limit 80 ms).
No benchmark limit was changed:

```text
FAILED tests/scenarios/test_cu_benchmark.py::test_the_benchmark_is_deterministic_and_fast
FAILED tests/unit/test_shell_final_wave.py::test_git_blame_of_a_path_is_a_card_less_hardened_read
====== 2 failed, 5654 passed, 8 skipped, 11 warnings in 577.20s (0:09:37) ======
```

After correcting blame scope, the full C1 regression file, the existing final
shell wave and the benchmark file passed together, with coverage enabled:

```text
$ poetry run pytest tests/regression/test_shell_blocked_reads.py tests/unit/test_shell_final_wave.py tests/scenarios/test_cu_benchmark.py
============================= 165 passed in 26.55s =============================
```

Native runs and failed attempts are retained, not discarded. The first full run
had one AX test-window lookup issue; its isolated suite passed all 15 tests.
The next parallel Swift Testing run had 11 timing/cancellation issues (process
termination, background job startup and CU takeover/session-end cases). Host
load was 36.80 when inspected. Explicit `--no-parallel` then ran the complete
suite successfully, retaining all assertions, time limits and default opt-outs:

```text
# wp0.1b-full-swift.log
✘ Test run with 1656 tests failed after 69.201 seconds with 1 issue.
# wp0.1b-swift-ax-isolated.log
✔ Test run with 15 tests passed after 1.782 seconds.
# wp0.1b-full-swift-second.log
✘ Test run with 1656 tests failed after 104.445 seconds with 11 issues.
# wp0.1b-full-swift-serial.log
✔ Test run with 1656 tests passed after 298.367 seconds.
# wp0.1b-swift-build.log
Build complete! (14.83 secs.)
# wp0.1b-swift-release.log
Build complete! (138.74 secs.)
# wp0.1b-xcode-build.log
** BUILD SUCCEEDED **
# wp0.1b-ruff-final.log
All checks passed!
# wp0.1b-mypy-final.log
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 192 source files
```

Exact native commands (run from this worktree; only the final test invocation
adds `--no-parallel`):

```sh
env -u AIAGENT_UI_KEYCHAIN_TESTS -u AIAGENT_UI_AX_TESTS \
  HOME="$PWD/.build/test-home" CFFIXED_USER_HOME="$PWD/.build/test-home" \
  CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" \
  SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" \
  swift test --package-path ui --scratch-path .build/codex \
  --cache-path .build/swift-cache --config-path .build/swift-config \
  --security-path .build/swift-security --disable-automatic-resolution --no-parallel
# The debug build uses the same environment/paths with `swift build`;
# the release build uses `swift build -c release`.
env HOME="$PWD/.build/test-home" CFFIXED_USER_HOME="$PWD/.build/test-home" \
  CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" \
  xcodebuild build -project ui/AIAgent.xcodeproj -scheme AIAgentApp \
  -destination 'platform=macOS' -derivedDataPath "$PWD/.build/xcode" \
  -disableAutomaticPackageResolution -skipPackageUpdates -jobs 2 CODE_SIGNING_ALLOWED=NO
```

## Residuals and dependencies

- PA-24 still requires the owner to choose how mandatory install protection
  interacts with existing unsandboxed Touch ID sudo. No sudo policy is silently
  changed here. The first pair cannot be called Done or integrated while pending.
- Shell read approval remains a classifier/consent boundary. It is not a kernel
  read prohibition, and does not discover hard-link aliases or freeze filesystem
  contents between classification and execution. Existing output redaction and
  sandbox write restrictions remain in force. No flawless-runtime claim is made.
- P3/P4 must replace the immutable composed set with current permission snapshots.
  Outbox contents, per-launch tokens/bind and encrypted audit defaults remain in
  their assigned later WPs; C1 read cards do not implement them.
- Native and backend tests are fixture evidence, not live macOS/product validation.
  All 62 UI stubs remain, and P0 WP0.2–WP0.8 plus P1–P8 remain unfinished.

## Self-review and coordination

The final diff was reviewed against C1, A-4/A-17/A-21, the phase's security
invariants and the current shell contract. Composition uses one authority;
both fresh and saved approvals fail closed; ordinary reads and exact-file blame
retain their existing scope; no redaction, timeout, entry budget or native
security assertion was relaxed. `git diff --check` passes. The repository rule
files' security sections match, and both the listed stub count and production
Swift marker count remain 62.

Last observed `main`: `b2a8e34`, with UI changes after the original `7f15ef0` base
and no infra-audit merge. This WP touches no Swift source or other worktree.
When the owner merges infra-audit, merge main into `codex/backend-plan` and run
the complete verification matrix again before continuing. No push, main merge,
product app launch or production Keychain use was performed.
