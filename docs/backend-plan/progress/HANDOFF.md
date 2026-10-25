# Backend plan handoff — blocked on PA-24

The P0–P8 goal is **not complete**. The first two security work packages have
verified implementation checkpoints, but neither is declared Done or integrated
while the A-17/sudo policy conflict remains unresolved. No later WP has started.

The continuation recheck after goal resumption found a clean worktree, unchanged
main (`b2a8e34`), and no owner decision on PA-24. Implementation remains blocked
on that decision. The two options have been explained and presented in a choice
prompt. No code changed and no verification was repeated during this recheck.

## Workspace and commits

- Worktree: `/Users/muhammadabdullah/Developer/ai-agent-backend`.
- Current branch: `codex/backend-p0-wp0.1b-sensitive-reads`.
- Integration branch `codex/backend-plan`: still `7f15ef0`.
- WP0.1 branch `codex/backend-p0-wp0.1-blocked-paths`: `1375cf0`, verified checkpoint.
- WP0.1b branch was created from integration and took WP0.1 through dependency
  merge `eeec674`; its implementation checkpoint is **`4356a9e`**.
- Last observed main: `b2a8e34`. The changes since the original `7f15ef0` base are
  Terminal-panel/⌘J wiring (`b7d82d5`), launch packaging/resources (`2b76471`), tool
  continuity (`12c4d61`) and Finder exact-path opening (`b2a8e34`). They have not
  been merged here. The infra-audit merge has not been observed.
- No push, merge into main, product-app launch or access to the infra-audit
  worktree was performed. All code changes are on this worktree's WP branches.

## Required owner decision

**PA-24 is the only pending owner question/proposed amendment.** See
[00-architecture.md, Proposed amendments](../00-architecture.md).

A-17/H2 requires mandatory install/real-venv write protection. Existing Touch
ID sudo intentionally uses `ShellProcess.launchRaw` outside `sandbox-exec`, so
those denies cannot constrain it. Computer use already refuses sudo. Keeping
this route while claiming unconditional install protection would be false.

Choose one:

1. **Recommended: disable model-driven sudo while mandatory install protection
   is required.** Give an honest refusal and let the owner perform privileged
   operations in their own Terminal. Ordinary approved elevated shell runs stay.
2. Retain Touch ID sudo as an explicit exception, with a clear disclosure that
   it can modify agent code, the environment and stores. This changes the
   unconditional A-17 requirement and requires an explicit owner decision.

No choice has been received. Existing sudo behavior is unchanged; investigation
used harmless stand-ins, never real sudo authentication or the login Keychain.
The question is pending in the session as well as in PA-24. Work stops here
because [CODEX-PROMPT](../CODEX-PROMPT.md) says to stop and record unsettled
code/plan contradictions, and requires the verified WP0.1/WP0.1b pair to be
integrated before the remaining work packages. Independent work on both members
of that pair and their complete verification is finished.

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

Latest checkpoint (`4356a9e`) — all commands exited 0. Raw logs are retained in
`.build/backend-evidence/`; exact isolated commands and failure histories are
in the WP notes.

```text
# wp0.1b-full-pytest-third.log
TOTAL                                                      27170   4725    83%
=========== 5660 passed, 8 skipped, 11 warnings in 595.13s (0:09:55) ===========
# wp0.1b-ruff-final.log
All checks passed!
# wp0.1b-mypy-final.log
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 192 source files
# wp0.1b-swift-build.log
Build complete! (14.83 secs.)
# wp0.1b-full-swift-serial.log
✔ Test run with 1656 tests passed after 298.367 seconds.
# wp0.1b-swift-release.log
Build complete! (138.74 secs.)
# wp0.1b-xcode-build.log
** BUILD SUCCEEDED **
```

The eight Python skips are unchanged from baseline. No AX/Keychain opt-ins were
enabled. Earlier WP0.1b runs exposed obsolete snapshot/walk expectations and an
over-broad blame check; all were fixed. One Python benchmark timing overrun
(101.92 versus 80 ms/turn) passed both its unchanged focused rerun and the final
full suite. Swift's first two default runs had one AX lookup issue and then 11
timing/cancellation issues under high load; the isolated AX suite passed 15
tests, and the complete explicit `--no-parallel` run passed all 1,656. No native
source, assertion or timing bound was changed to obtain that result.

WP0.1 had independently passed 5,544 Python tests (8 existing skips), 1,656
Swift tests, Ruff, mypy, debug/release builds and Xcode build before its commit.
Its earlier failed runs and fixes are preserved in its note.

`git diff --check` passed. CLAUDE.md and AGENTS.md security sections match.
All **62 listed UI stubs / 62 production Swift marker lines remain**; none was
removed by either hotfix. `everyRemainingStubIsBackendBlocked` passed in the
complete Swift run.

## Resume order and remaining scope

1. Read this handoff and the two WP notes; get the owner's PA-24 choice. Implement
   it tests-first on the appropriate WP branch. Do not silently choose a sudo
   exception, declare either WP Done, or integrate the unresolved pair.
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
