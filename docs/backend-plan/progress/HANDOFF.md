# Backend plan handoff — A-24 resolved; first pair verified

The P0–P8 goal is **not complete** and remains active. The owner resolved the
sudo policy; no policy question remains. WP0.1 including A-24 passed its full
matrix. WP0.1b has taken that dependency and passed the full combined
verification. Both packages are ready to integrate. No later WP has been implemented.

## Workspace and commits

- Worktree: `/Users/muhammadabdullah/Developer/ai-agent-backend`.
- Current branch: `codex/backend-p0-wp0.1b-sensitive-reads`.
- Integration branch `codex/backend-plan`: still `7f15ef0`.
- WP0.1 branch `codex/backend-p0-wp0.1-blocked-paths`: **`3cc2125`**, including
  accepted A-24; the earlier blocked-path checkpoint was `1375cf0`.
- WP0.1b implementation checkpoint: `4356a9e`. It took WP0.1 initially through
  `eeec674` and its verified A-24 resolution through **`38ea01b`**.
- Last observed main: `b2a8e34`. The changes since the original `7f15ef0` base are
  Terminal-panel/⌘J wiring (`b7d82d5`), launch packaging/resources (`2b76471`), tool
  continuity (`12c4d61`) and Finder exact-path opening (`b2a8e34`). They have not
  been merged here. The infra-audit merge has not been observed.
- No push, merge into main, product-app launch or access to the infra-audit
  worktree was performed. All code changes are on this worktree's WP branches.

## Accepted administrator policy (A-24)

The owner explicitly chose to keep administrator commands after approval and
clarified: "agent can run it but it requires escalation". Do not ask again or
remove that capability. See [00-architecture.md](../00-architecture.md).

Chat sudo requires a fresh high-risk card for the exact command, owner
authentication and `sudo -k` macOS Touch ID escalation. It never uses Always
Allow. The card now says "Run administrator command" and discloses that the
unsandboxed run can change the agent's code, environment and stored data.
This is the explicit A-17/H2 exception. Sandboxed commands retain mandatory
install/real-environment write denies; computer use still refuses sudo.
The files/prompt always-blocked boundary remains unchanged.

WP0.1's A-24 tests and full matrix passed: 5,553 Python tests (8 existing skips),
1,658 native tests, lint, typing, debug/release and Xcode builds. Exact output is
in [WP0.1.md](WP0.1.md), with raw `wp0.1-a24-*` logs in `.build/backend-evidence/`.
All authentication uses test doubles, and privileged-path probes use harmless
stand-ins in temporary directories. No real sudo or login Keychain was used.

## Completed implementation and adaptations to the base

Full source-anchor adaptations, failed-first evidence, commands and residuals
are in [WP0.1.md](WP0.1.md) and [WP0.1b.md](WP0.1b.md).

WP0.1 (`1375cf0`):

- Rechecked the old path/constructor/IPC anchors against `7f15ef0`; built on the
  overnight protected-path, exact-plan approval and runtime change checks.
  Added one immutable, stdlib-only `BlockedSet` for files and prompt input paths,
  checking lexical/resolved, case/Unicode/data-volume aliases before existence
  or allowed-root checks. It includes install/real virtualenv and configured
  state locations; shared store parents deny only their relevant entries.
- Preserved the precise existing iCloud Drive/CloudStorage shapes under A-21.
  Independent store/install denies still win. P3 must replace compatibility
  carve-outs with explicit owner selections.
- Extended existing ancestor/tree/undo checks; added held, no-follow parent
  descriptors for read/info/copy/scan/fingerprint/parent creation. A copy checks
  the opened source is regular before creating its destination. Scanner uses
  held directory descriptors without breaking the existing 20,000-file budget.
- Trash uses owned real directories and exclusive fd-relative renames, with
  source-root Trash for cross-volume fallback. No copy-and-unlink fallback.
  Spotlight metadata uses only the held descriptor; no unsafe filename reopen.
- Pinned dotenv to the install folder, allowlisted only model/provider keys,
  kept security flags process-owned, and removed `/tmp/agent_libs` import injection.
- Added `hard_denied_writes` and `shell.install_protection.v1` for chat and CU.
  Native denies are applied after grants and prevent ancestor relocation. Old
  peers get an honest unavailable state. This is the minimum early WP0.6 feature
  plumbing required by A-17, not completion of WP0.6. Wire examples/doc tests
  were updated in the same checkpoint.
- Fixed native git config restore/quarantine helpers that otherwise operated
  outside the sandbox after parent swaps: hold no-follow directory descriptors,
  verify actual paths and rename/restore through those descriptors. Only fixed
  macOS directory aliases are accepted.
- Updated capability/store/cross-volume fixtures. Native tests need both HOME
  and CFFIXED_USER_HOME; Foundation ignores HOME alone. Corrected an obsolete
  AX ancestry expectation while retaining every other identity/security field.
  Repaired the existing 27 Ruff failures and the read-screen mixed-sentinel
  typing error without adding ignores or weakening runtime checks.

WP0.1b (`4356a9e`):

- Composed the same blocked authority into both chat classifiers and CU
  assessment; standalone use respects its supplied home. Extended the existing
  name/PEM checks and approval machinery rather than creating a parallel gate.
- Sensitive arguments, globs, cwd changes, recursive entries and links require
  a fresh card. Saved exact-command grants are ignored; even a stale `always`
  response grants only one run. Unverifiable expansions/code also cannot reuse
  Always, because their read targets cannot be proven outside the blocked set.
- Added source-tree inspection for du/find/recursive ls/copy/sync/archive
  operations, bounded recursive-glob expansion, successive tar `-C` bases,
  source-list handling, optional-flag handling and local colon paths. Existing
  write-grant logic remains authoritative. Incomplete/unreadable walks and
  unresolved directory links cannot become permanent permissions.
- Git history/pathspec reads check repository working and metadata/common
  locations, including child-directory discovery and linked stores. Exact-file
  blame retains Ruling 76b's narrower working-file scope while checking metadata.
  Git object/LFS scans remain name-only and retain their entry-budget exemption.
- Preserved the 60,000-entry/300 ms walk limits using a per-analysis directory
  candidate cache. Blocked PEM content is never opened to decide whether to ask.
- Updated the legacy classification snapshot: 256 deliberate tightening
  changes, with no transition to newly read-only or Always-enabled results and
  unchanged redaction bytes/digests. Inspectable-tree os.walk equivalence stays;
  unreadable/loop cases now require failure and a card. A host `/tmp` search was
  replaced with a fixture-root search. No test skips or time-limit relaxations.
- Corrected the storage-map claim that shell reads were OS-denied; documented
  actual card behavior, C1's earlier phase ownership, canonical signatures and
  first-pair order. No Swift source or wire shape changes in WP0.1b.

## Final full verification

The full combined matrix ran after A-24 dependency merge `38ea01b`; all commands
exited 0. Raw logs are in `.build/backend-evidence/`. The notes preserve every
earlier failing run and its remediation, including C1 snapshot/blame fixes and
timing failures. No new skips or weakened assertions were used for these passes.

`wp0.1b-a24-full-pytest.log` (exit 0):

```text
TOTAL                                                      27172   4725    83%
=========== 5669 passed, 8 skipped, 11 warnings in 462.75s (0:07:42) ===========
```

`wp0.1b-a24-ruff.log` (exit 0):

```text
All checks passed!
```

`wp0.1b-a24-mypy.log` (exit 0):

```text
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 192 source files
```

`wp0.1b-a24-swift-build.log` (exit 0):

```text
Build complete! (2.64 secs.)
```

`wp0.1b-a24-swift-test.log` (exit 0):

```text
✔ Test run with 1658 tests passed after 264.108 seconds.
```

`wp0.1b-a24-swift-release.log` (exit 0):

```text
Build complete! (10.45 secs.)
```

`wp0.1b-a24-xcode-build.log` (exit 0):

```text
** BUILD SUCCEEDED **
```

WP0.1 independently passed 5,553 Python tests (8 existing skips), the native run
with 1,658 tests, lint, typing and all builds before its A-24 commit `3cc2125`.
Native tests used `--no-parallel`; real Keychain/AX opt-ins stayed disabled.
`git diff --check` passed. CLAUDE/AGENTS Security Invariants match. All **62 UI
stubs remain**; neither hotfix removes a stub. The stub invariant passed with
the complete native suite.

## Resume order and remaining scope

1. Integrate the verified first pair: WP0.1 then WP0.1b into `codex/backend-plan`.
   A-24 is accepted, implemented and verified; preserve the administrator
   capability and its fresh approval/authentication gates. No owner choice is
   pending. The final evidence is recorded in both WP notes.
2. Recheck main from this worktree. When the owner merges `codex/infra-audit`,
   merge main into `codex/backend-plan` and rerun the full matrix before continuing.
   Never enter or change `/Users/muhammadabdullah/Developer/ai-agent-codex-audit`.
3. Once the first pair is fully resolved and verified, integrate WP0.1 then
   WP0.1b into `codex/backend-plan`, resolving any dependency changes and verifying
   again as required. Only the owner merges into main. Never push.
4. Continue P0 WP0.2 onward in the plan's order, including WP0.7/A-15 and
   WP0.8/A-16, then P1–P8. Read each phase before implementation and recheck its
   cited anchors. Use one branch per WP and real failed-first/full evidence.

Shell reads remain an approval boundary, not a kernel read deny. Hard-link
aliases and filesystem changes between classification and execution are not
made impossible by these hotfixes. P3/P4 snapshots, outbox content minimization,
per-launch token/bind changes, default audit encryption, owner signatures and
all remaining UI features are still assigned to their later WPs. Automated
fixture/native tests do not prove live product behavior; no product app was
launched, and no production-ready/flawless claim is made.
