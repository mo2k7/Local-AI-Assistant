# Local main integration — 2026-10-25

Status: combined-tree verification complete. This report accompanies the local integration merge.

The owner explicitly requested “merge to main” after Task 14 completed. This authorizes
the local integration described here and supersedes the earlier no-merge instruction for
this action. No push, application launch, external-network test or production Keychain
access is part of this integration.

## Inputs and preservation

- Main before integration: `b2a8e342a61e8932dfd397ab91f918e319d9c2fa`.
- Completed terminal audit: `4f5947791e463df464d9e3bb6c3828bc127a538b`.
- Common ancestor: `7f15ef00765abee16517802d8f02b7fee9fb550b`.
- Candidate prepared in the existing audit worktree on a temporary integration branch,
  with main as first parent and the completed audit as second parent. Main is updated only
  after verification of the combined tree.
- Main's four later commits remain: Terminal-tab navigation/⌘J (`b7d82d5`), correct app
  resource/Info.plist packaging (`2b76471`), stable timeline identity across approval cards
  (`12c4d61`), and exact-path Finder opening (`b2a8e34`).
- The main checkout's three modified backend-plan documents and one untracked Phase 9
  document are user work. Their paths, status and SHA-256 hashes were recorded before
  integration. They are not staged, stashed, restored or included in the merge.
- The separate backend worktree is not edited. The completed audit branch and local raw
  evidence are retained.

## Conflict resolution

There was one textual conflict, in `scripts/run_frontend.sh`. The combined assignment is:

```bash
APP_BUNDLE="${AI_AGENT_APP_BUNDLE:-${AI_AGENT_CHECKOUT_CACHE_ROOT}/AIAgent.app}"
```

This preserves the audit's checkout-specific default bundle, so rebuilding one checkout
does not replace another's executable/resources, and main's explicit bundle override for
isolated packaging. Main's resource placement in `Contents/Resources`, source Info.plist,
product-directory discovery, verification and `--assemble-only` behavior are retained.
CLAUDE.md and AGENTS.md now describe those same cache and bundle paths.

The existing independent-checkout regression failed with main's shared default path
(`merge-launcher-contract-red`: 1 failed, 4 passed). The explicit-override control also
proves that the main behavior survives the resolution. All 25 launcher path/process
ownership tests pass after resolution. The tests evaluate setup/path logic with temporary
homes and fake process inventories; they do not build, sign, launch or stop a real app.

`scripts/start_latest_app.sh` and the Xcode project merged automatically and were inspected.
Both branches' Swift source entries are retained. No terminal classification, approval,
network, path-sandbox or C23/C24 rules were changed by conflict resolution. The known
app-private-data read finding remains assigned to the separate backend P0 work.

## Fresh combined-tree verification

Command receipts, full logs, JUnit and workload metrics are retained in
`.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`, using the `merge-` evidence stems.
Tests use the same isolated native home, offline dependencies and local fixture origins
as the [Task 14 handoff](handoff.md).

| Gate | Result | Wall seconds | Evidence stem |
| --- | --- | ---: | --- |
| Full pytest; fatal resource/unraisable warnings | **5,967 passed, 8 existing skips; 84% coverage** (598.02 s suite) | 599.870 | `merge-full-pytest` |
| Mypy | Zero errors in 194 source files | 1.282 | `merge-mypy` |
| Repository-wide Ruff | Clean | 0.503 | `merge-ruff` |
| Launcher ownership regression suite | 25 passed | 1.807 | `merge-launcher-contract-green` |
| Both launcher scripts, parse only | Passed | 0.005 / 0.006 | `merge-launcher-syntax-green`, `merge-startup-syntax` |
| Swift build | Passed (15.41 s reported build time) | 17.956 | `merge-swift-build` |
| Full serial Swift tests | 1,698 reported tests, zero issues; 10 existing opt-in skips (266.294 s suite) | 373.891 | `merge-swift-tests` |
| Xcode macOS build; code signing/network disabled | BUILD SUCCEEDED | 15.594 | `merge-xcode-build` |

The frozen source manifest is `merge-tested-source-sha256.json` (1,163 files). Its hashes
are checked again before the merge commit. The earlier Task 14 measurements describe the
completed feature tip; the table above describes the combined result.

Full pytest includes all 74 real backend/native shell workloads, 25 architecture tests,
10 computer-use protocol documentation tests and 3 shell protocol documentation tests.
All passed. Workload teardown reports harness exit 0, zero leftover processes and no
refused app RPCs. The eight skips are the same pre-existing golden-fixture/meta-schema
cases documented in the Task 14 handoff.

Swift reported zero issues, and the AXElementMap suite passed. The ten existing skips
cover opt-in Keychain, live AX/disclaimed-child, and live-render checks; they remain opt-in.
Existing compiler warnings were not suppressed. These build and automated-test results do
not constitute a live application launch or interactive UI verification.

`merge-fidelity.json` additionally confirms that all 204 audit-only and 10 main-only
changed files remain byte-for-byte identical to their respective branch versions,
excluding the intentional launcher-test and synchronized instruction-document edits.

## Final local update

The prepared merge has main `b2a8e34` as first parent and the completed audit `4f59477`
as second parent. Main advances with `git merge --ff-only <verified-merge-commit>`;
no uncommitted backend-plan work is included. Before that update, the four document
hashes/status entries and empty main index are checked against `merge-main-preflight.json`.
After the update, main's commit, both parents' ancestry, the 1,163 tested-source hashes,
and the preserved user-document state are checked again. The completion receipt is written
to the audit worktree's ignored evidence directory as `merge-main-completed.json` only after
those checks succeed. The original `codex/infra-audit` branch remains at `4f59477`.

No remote update is requested or performed.
