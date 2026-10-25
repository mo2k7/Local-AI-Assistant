# Backend plan handoff — WP0.5 integrated; next WP0.7

The P0–P8 goal is **not complete** and remains active. **WP0.1, WP0.1b, WP0.2, WP0.3, WP0.6, WP0.4 and WP0.5
are Done and integrated into `codex/backend-plan`.** The owner resolved the sudo
policy as A-24. The owner has now merged infra-audit into main (`5008be3`), and
that merge is now integrated here as **`ac222a7`**, fully verified with
all overlap fixes, full Python/native tests, lint, typing and builds passing.
WP0.3 is integrated as **`fe00668`** (implementation **`1d0f8fc`**), followed by
WP0.6 as **`fa3a06e`** (implementation **`0ff63a6`**). Both packages used the
explicit eight-test AX/display-asleep exception documented below. The next
package is WP0.7. WP0.4 is now integrated as **`eae3429`**
(implementation **`d15a746`**), followed by WP0.5 **`e9c9e4c`**
(implementation **`fd84066`**), with the same explicit AX/display-asleep exception.

## Workspace and commits

- Worktree: `/Users/muhammadabdullah/Developer/ai-agent-backend`.
- Current branch: `codex/backend-plan`.
- Latest integration: **`e9c9e4c`**, WP0.5 branch
  `codex/backend-p0-wp0.5-owner-auth-clock` at **`fd84066`**.
- Prior integration: **`eae3429`**, WP0.4 branch
  `codex/backend-p0-wp0.4-ipc-foundations` at **`d15a746`**.
- Prior integration: **`fa3a06e`**, WP0.6 branch
  `codex/backend-p0-wp0.6-swift-foundations` at **`0ff63a6`**.
- Prior integration: **`fe00668`**, WP0.3 branch
  `codex/backend-p0-wp0.3-ui-only-guard` at **`1d0f8fc`**.
- Integration: `708782a` (WP0.1), `5f7e2f2` (WP0.1b), then **`d17be12`** (WP0.2).
- WP0.2 branch `codex/backend-p0-wp0.2-sealed-documents`: **`ebafe04`**.
- Verified main merge: **`ac222a7`**, bringing in main **`5008be3`** and infra-audit `4f59477`.
- Final verified WP0.1b checkpoint: `401078d`; no merge conflict or code change occurred.
- WP0.1 branch `codex/backend-p0-wp0.1-blocked-paths`: **`3cc2125`**, including
  accepted A-24; the earlier blocked-path checkpoint was `1375cf0`.
- WP0.1b implementation checkpoint: `4356a9e`. It took WP0.1 initially through
  `eeec674` and its verified A-24 resolution through **`38ea01b`**.
- The incoming main also includes Terminal-panel/⌘J wiring (`b7d82d5`), launch
  packaging/resources (`2b76471`), tool continuity (`12c4d61`) and Finder exact-path
  opening (`b2a8e34`). Its terminal/infra changes and merge adaptations are recorded
  in [MAIN-SYNC-2026-10-25.md](MAIN-SYNC-2026-10-25.md).
- No push, merge into main, product-app launch or access to the infra-audit
  worktree was performed. Changes are confined to this worktree's WP branches
  and their verified integration/main-sync merges.

## Latest verified package — WP0.5

Added the replaceable OwnerAuthVerifier port, frozen claims/results, the asserted adapter,
reason mapping and content-free audit fields. Production main injects the verifier and
`tool.confirm` uses it after its existing same-client check. A failing or malformed verifier
denies without logging claim/signature content. Existing T0 yes/no/decision behavior and
A-24 administrator escalation remain intact. Added SystemClock and test-only ManualClock;
future phases own their first consumers. The integrated tree exactly matches the verified
package. See [WP0.5.md](WP0.5.md).

Latest full output (raw `wp0.5-*` logs in `.build/backend-evidence/`):

```text
TOTAL                                                      28831   4512    84%
================= 6568 passed, 8 skipped in 545.76s (0:09:05) ==================
All checks passed!
Success: no issues found in 207 source files
Build complete! (1.96 secs.)
✘ Test run with 1722 tests failed after 388.917 seconds with 8 issues.
Build complete! (7.62 secs.)
** BUILD SUCCEEDED **
```

All commands exited 0 except full native tests (exit 1). Only the eight existing
AXElementMapTests fixture windows failed; CoreGraphics confirmed the display asleep
before the run and again after those failures during the run. The explicit exception
applies; an awake-display rerun remains required before a complete native/live claim.
All other native tests and the stub invariant passed. Python had no warnings; its eight
skips match WP0.4, and all 74 real CLI shell workloads passed. No skip/assertion was
weakened. Existing approval, permission, computer-use IPC and shell-workload test files
are unchanged. All 62 UI stubs remain. Asserted mode is not hardware authentication proof;
P8 owns signed verification.

Next is WP0.7/A-15, then WP0.8/A-16 before P1. The read-only preflight is
`.build/backend-evidence/wp0.7-preflight.md`. Important current-code correction: normal
BackendLauncher calls already pass `--host 127.0.0.1`, overriding its stale wildcard env
value. The daemon explicitly binds 0.0.0.0. Both still reuse a persisted plaintext pairing
token for local IPC. A-15 requires a fresh app-launch token over stdin, separate sealed
pairing credentials and explicit enable/revoke controls. Preserve existing process
ownership/TLS safeguards; read the scripts/custom-endpoint paths before changing them.

## WP0.4

Added the shared 17 error reasons, ordered lifecycle/task event helpers, authenticated-only
broadcasts and optional feature advertisement. The new request helper preserves exact-task
ownership and the parent-bound sender. Real closed WebSocket clients no longer report
successful delivery. The blocked attachment error retains its text/code and gains its
structured reason. Wire examples are checked against the builders.

A-18/H4 is implemented through a contract-injected metadata-only outbox. Noncritical events
never persist or evict pending critical ACKs. Full payloads and raw errors are absent from
the journal and pending queue; the wire content is unchanged. Successful legacy loading
scrubs plaintext via private, bounded, no-follow atomic replacement. There is no payload
replay consumer; future replay requires the outbox purpose key. The computer-use live
Outbox is untouched. Unsafe/oversized legacy storage and exhausted capacity fail closed.
Full adaptations, tests-first evidence, storage limitations and fault cases are in
[WP0.4.md](WP0.4.md). The integrated tree exactly matches the verified package tree.

Latest full output (raw `wp0.4-*` logs in `.build/backend-evidence/`):

```text
TOTAL                                                      28752   4512    84%
================= 6514 passed, 8 skipped in 544.38s (0:09:04) ==================
All checks passed!
Success: no issues found in 203 source files
Build complete! (9.48 secs.)
✘ Test run with 1722 tests failed after 388.120 seconds with 8 issues.
Build complete! (85.72 secs.)
** BUILD SUCCEEDED **
```

All commands exited 0 except native tests (exit 1). Its only issues are the eight existing
AXElementMapTests fixture-window failures; CoreGraphics confirmed the display asleep and
zero active displays before the run and during those failures. The explicit exception
applies. These tests still need an awake-display rerun before a complete native/live claim.
No skip/assertion was weakened. Python had no warnings; its eight skipped nodes match WP0.6.
All 74 real CLI shell workloads and the native stub invariant passed. All 62 UI stubs remain.
There are no Swift source or shell engine/classifier changes in WP0.4.

## WP0.6

Reused WP0.1's authenticated feature set and disconnect clearing. Added the two
AppState accessors and `IPCRequestError.refused(reason:message:data:)`, preserving
all structured data and the original message. Missing/non-string reasons keep
legacy behavior. The required feature set is byte-identical; no feature, handler
or stub was added/removed. Tests use the real client/parser with a loopback fake.
The integrated tree exactly matches the verified package. See [WP0.6.md](WP0.6.md).

Latest full output (raw `wp0.6-*` logs in `.build/backend-evidence/`):

```text
TOTAL                                                      28454   4524    84%
================= 6405 passed, 8 skipped in 547.21s (0:09:07) ==================
All checks passed!
Success: no issues found in 199 source files
Build complete! (2.56 secs.)
✘ Test run with 1722 tests failed after 389.060 seconds with 8 issues.
Build complete! (91.87 secs.)
** BUILD SUCCEEDED **
```

All commands exited 0 except full native tests (exit 1). Its only issues are the
eight existing AXElementMapTests fixture-window failures. CoreGraphics again
confirmed the main display asleep and zero active displays during that run.
The explicit exception applies; those tests must be rerun with an awake display
before a complete native/live validation claim. No skips/assertions were changed.
The 11 new native tests and all other native tests passed. Focused compatibility
verification passed 72 tests; protocol, lint and typing passed. No Python warning;
the eight Python skips are unchanged. All 62 UI stub markers remain.

## WP0.3

Expanded the existing protocol document into the binding skeleton and added the
UI-only method reachability guards. Existing install-protection/A-24 examples
and assertions are unchanged. No production behavior, Swift source, feature
advertisement or UI stub changed. All 62 UI stub markers remain. The integrated
tree exactly matches the verified package tree. See [WP0.3.md](WP0.3.md).

Latest full output (raw `wp0.3-*` logs in `.build/backend-evidence/`):

```text
TOTAL                                                      28454   4524    84%
================= 6405 passed, 8 skipped in 544.64s (0:09:04) ==================
All checks passed!
Success: no issues found in 199 source files
Build complete! (1.61 secs.)
✘ Test run with 1711 tests failed after 389.385 seconds with 8 issues.
Build complete! (7.75 secs.)
** BUILD SUCCEEDED **
```

All commands exited 0 except `swift test` (exit 1). Exactly the eight existing
AXElementMapTests failed to obtain their own fixture window; no other native
test failed. CoreGraphics confirmed `Main display asleep: True` and zero active
displays during that run. This is the explicit CODEX-PROMPT.md exception, not a
passing result. Rerun these tests with an awake display before claiming complete
native/live validation. No assertion or skip was changed. The eight Python
skips are unchanged; there were no Python warnings. Mypy's existing untyped-body
note remains. The prior full native run passed all 1,711 tests on these same
Swift sources.

## WP0.2 and main synchronization

WP0.2 adds shared, bounded AES-GCM documents and nine purpose keys; the existing
shell allow-store format and checkpoint key remain byte-identical. It reuses
P0's parent-descriptor walk and shared-parent check through `memory/private_files.py`,
enforces M7's dedicated settings folders, and documents them in `90-interfaces.md`
section 10. Future store composition must pass configured roots as `shared_roots`.
All original flat store names remain denied. Its original three shell test files
were unchanged. See [WP0.2.md](WP0.2.md) for every failed-first run and adaptation.

Final WP0.2 verification, all exit 0 (raw `wp0.2-*` logs under `.build/backend-evidence/`):

```text
TOTAL                                                      27269   4727    83%
=========== 5724 passed, 8 skipped, 11 warnings in 471.89s (0:07:51) ===========
All checks passed!
Success: no issues found in 195 source files
Build complete! (11.37 secs.)
✔ Test run with 1658 tests passed after 287.012 seconds.
Build complete! (99.20 secs.)
** BUILD SUCCEEDED **
```

The native builds above are debug, test, release and Xcode, respectively; mypy's
existing `streaming.py:197` untyped-body note remains. Integration `d17be12` exactly
matched the verified WP tree before starting the main merge.

Main-sync status: **Done (`ac222a7`)**. All 11 textual conflicts were resolved. Five new
overlap regressions first failed, then passed after configured blocked paths
were wired into batch preflight and the install-protection gate was shared with
internal job-log reads. The focused Python run passed **300 tests in 12.11s**;
Ruff is clean and mypy passes **199 source files**. Native focused verification
passed **31 tests** after supplying the mandatory install-protection field in
main's new scoped-network fixture; its assertions remain unchanged. The combined
full Python suite passed with resource/unraisable warnings as errors:

```text
TOTAL                                                      28454   4529    84%
================= 6287 passed, 8 skipped in 644.28s (0:10:44) ==================
```

All 74 real-shell workloads passed; the eight skipped Python node ids are
unchanged. Full native verification and all builds exited 0:

```text
Build complete! (3.26 secs.)
✔ Test run with 1711 tests passed after 281.812 seconds.
Build complete! (108.87 secs.)
** BUILD SUCCEEDED **
```
No test skip, relaxed security assertion or feature-flag enabling was introduced.
The **62 UI stub markers remain**.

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

## First security pair verification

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

1. Continue with WP0.7/A-15 on a new package branch. Main synchronization is complete.
   A-24 is accepted, implemented and verified; no owner choice is pending.
   Preserve administrator escalation.
2. Then finish P0 WP0.8/A-16 before P1. Use a separate branch for each WP.
   Recheck main from this worktree before continuing.
   Never enter or change `/Users/muhammadabdullah/Developer/ai-agent-codex-audit`.
3. Complete remaining P0 WPs in dependency order, including WP0.7/A-15 and
   WP0.8/A-16, then P1–P8. Read each phase before implementation and recheck its
   cited anchors. Use one branch per WP and real failed-first/full evidence.
4. Only the owner merges into main. Never push or launch the product app.

Shell reads remain an approval boundary, not a kernel read deny. Hard-link
aliases and filesystem changes between classification and execution are not
made impossible by these hotfixes. P3/P4 snapshots,
per-launch token/bind changes, default audit encryption, owner signatures and
all remaining UI features are still assigned to their later WPs. Automated
fixture/native tests do not prove live product behavior; no product app was
launched, and no production-ready/flawless claim is made.
