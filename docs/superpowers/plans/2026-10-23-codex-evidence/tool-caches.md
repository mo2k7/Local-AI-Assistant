# Task 10 — persistent tool caches

The fixed cache is `HOME/Library/Caches/com.aiagent.shell`, outside the ordinary
allowed roots when necessary. `ShellToolCaches` creates it as mode 0700 and checks
the directory chain by descriptor before every run. It rejects symlinks, changed
entry identities, wrong ownership, unsafe parent permissions and a non-0700 root.
Existing permissions are never repaired silently. Every workload here uses a fake
home beneath the private temporary directory; the owner's Library is untouched.

The 13 fixed environment variables and their subdirectories are documented in
`docs/shell-protocol.md`. `SWIFTPM_MODULECACHE_OVERRIDE` and
`CLANG_MODULE_CACHE_PATH` are real variables already exercised by the Task 5 native
toolchain workload; `SWIFTPM_CACHE` is not introduced. SwiftPM still needs explicit
package/config/security CLI paths and retains the previously documented beta
Swift Build limitation. No retry or build-system fallback was added.

The profile reopens exactly the cache after each Library deny, before the existing
explicit Git creation/configuration grants. It reapplies the git and direnv rules
within the cache, then retains the global HEAD and hard-deny rules. The root entry
itself stays immutable to the command. Preferences, LaunchAgents, sibling caches
and symlink destinations outside the cache remain denied. Existing cloud-document
exceptions are unchanged. The cache is an ordinary writable location in the
classifier, but every write remains carded. It is excluded from the trusted base
PATH, and executables found there through carried PATH are treated as writable.
No app-private-data read rule was changed; the separate backend P0 finding remains
assigned to that session.

## Failure-first evidence

Scratch evidence lives under
`.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`; each named run has a `.log`
and `.json` containing the actual command, exit code and wall time.

- `task10-python-red`: five failures; the cache was incorrectly considered
  unwritable and a planted cache program remained in base PATH.
- `task10-classifier-red`: cache writes unnecessarily requested an outside grant.
- `task10-swift-red`: cache writes/environment/persistence and symlink refusal
  failed. The separate `task10-permissions-red` confirmed all three unsafe-mode
  cases fail their explicit refusal assertion on the old implementation.
- `task10-swift-caches-green` was a **failed attempt**, despite its name: an overly
  strict spelling comparison refused valid roots. The isolated
  `task10-existing-path-probe` showed that Foundation's `standardizingPath` removes
  `/private` from an existing `/private/var` path. The fixed-root comparison now
  uses its canonical spelling directly.
- `task10-git-cache-red`: six cache tests passed; approved Git creation inside the
  cache still failed the old protected-Library grant check. The precise cache
  exception now applies to grant validation, and cache rules precede explicit Git
  grants so they cannot erase that approval.
- `task10-pip-offline` and the two diagnostic reruns failed: pip disabled caching
  because its missing leaf caused its W_OK check to probe the immutable root.
  `task10-first-cache-access-red` reproduced that behavior in a native unit test.
  The app now creates and validates every fixed tool subdirectory by descriptor
  before launching the command; the root itself stays immutable.

## Verification

- `task10-python-green`: **323 passed**, 33.31 seconds of pytest time / 53.716
  seconds wrapper wall time; cache, executable-path and shared classifier rules.
- `task10-mypy`: **zero errors**, 193 source files, 1.880 seconds.
- `task10-ruff`: whole repository clean, 0.631 seconds.
- `task10-swift-cache-final`: nine focused tests passed before the additional pip
  first-run regression; 0.932 seconds test time / 75.037 seconds including build.
- `task10-pip-offline-green`: one real backend/native workload passed, 32.02 seconds
  pytest / 32.957 seconds wrapper (includes compiling the harness). Cold/warm pip
  installs took **319 / 245 ms**, the same wheel cache entry was reused, both CLIs
  worked, and teardown found **zero processes** with harness exit 0.

- `task10-swift-full`: **1680 tests, 10 issues**, exit 1, 362.822 seconds test time /
  431.640 seconds wrapper. Eight are the plan's AX window-discovery baseline:
  `task10-console-state` confirmed `CGSSessionScreenIsLocked=True`; no screen-lock
  or permission settings were changed. The other two were stale expectations that
  CARGO_HOME stays unset and Library never exists. They now assert the exact fixed
  cargo path, no carried hostile directory, and only the app cache under Library,
  with LaunchAgents still absent. All eight new cache tests passed in this full run.
  Ten existing opt-in tests remain skipped (file Keychain, AX actions/disclaim,
  and six snapshot render cases). This full run is not reported as green.

- `task10-swift-contracts-green`: **12 passed**, 1.091 seconds test time / 63.205
  seconds including build. Includes both corrected existing contracts, all new
  cache tests, the first-run pip regression, and a symlinked pip leaf.
- `task10-shell-gate`: **2431 passed, zero skips/failures**, 197.44 seconds pytest /
  198.496 seconds wrapper, with ResourceWarning and unraisable exceptions fatal.
  Includes all shell unit suites, architecture/audit rules, all 34 performance
  tests, and the entire real backend/native workload suite. The ordinary gate's
  offline pip installs measured **327 / 240 ms** and reused one cached wheel.
  Harness exit 0, zero processes left behind.
- `task10-ruff-final`: whole repository clean, 0.424 seconds. `main.py` remains
  1395 lines; whitespace/diff checks are clean.

The workload metrics file is `task10-workload-metrics.json`. Card-less round trips
were p50/p95 **37.8 / 40.4 ms**, engine **33 / 35 ms**, backend/transport overhead
**4.7 / 5.3 ms**. Classifier CPU p50/p95 **0.192 / 0.542 ms**, 1 MB to model median
**0.500 s**, 40-command burst **1.322 s**, six-command batch **258.1 ms**. The
native Swift package built in **7.723 s**. These satisfy the existing workload
budgets; they are one local run, not a claim about all machines or networked tools.

## Offline cache proof

The test installs a local wheel and a dependency-free PEP 517 source package into
two fresh virtual environments in different chats. All commands have network
disabled. Plain `--find-links` wheel installs do not themselves fill pip's wheel
cache; the companion source distribution builds a wheel on the first install.
The second must report that cached wheel, omit the build marker, and retain the
same cache path, modification time and bytes. Both installed console scripts must
run. Timing is recorded without requiring a machine-load-sensitive speedup.

Caches persist across chats and are untrusted executable/package inputs. There is
no automatic quota or deletion policy in this task; that owner decision belongs
in the gated-features document.
