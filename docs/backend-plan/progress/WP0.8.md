# WP0.8 — Default encrypted audit and keyed integrity

Status: **Done; full verification passed.** Branch
`codex/backend-p0-wp0.8-audit-encryption`, based on integration `9241abe`.
Main was rechecked at `5008be3`; no main merge/push or product app launch occurred.
WP0.7 remains separate and partial, pending PA-25; this independent P0 work does
not authorize starting P1 before all P0 packages are complete.

## Scope and adaptations

Binding requirements: A-16 (default AES-GCM, purpose-separated HMAC, immutable
legacy migration, explicit encryption opt-out), H5 (redaction-safe digests),
A-17 (process-environment security flags), D-22 and the normal WP definition of
done. There is no separate WP0.8 implementation section in the original P0 phase
spec; A-16 explicitly assigns this work to P0.

Preflight verified the current code rather than following stale line numbers:

- Before this WP, `audit_logger.py:133–165` used `sha256-chain-v1`, defaulted to
  plaintext and used the raw master key when encryption was selected.
  `_load_last_entry_hash` skipped malformed records. A fresh process could accept
  a public-SHA recomputation. New writes use `hmac-sha256-chain-v2`; default sealed
  records use `audit-log` purpose encryption and versioned AAD, independently
  from the `audit-chain` key. The old master remains unchanged.
- Main already had strengthened verification, append-only whole-segment rotation
  and retention. Those semantics are preserved; stale P6 rewrite/prune examples
  were not reintroduced. Verification now also runs before appending to an
  externally changed segment and rejects extra/duplicate fields, wrong/mixed
  formats, partial records, invalid types, bad tags and oversized records.
- The original constructor chmodded any audit parent and followed path opens.
  The new code reuses `memory/private_files.py` for held no-follow directories,
  checks regular owned single-link files, leaves existing parents unchanged,
  creates private files and fsyncs acknowledged writes. No security deny was
  removed. Prepared files use the existing always-blocked `<audit-stem>.` family
  even for shared parents.
- The original instance-only RLock did not coordinate app/daemon/CLI writers.
  A bounded directory flock now serializes independent instances/processes.
  Known-tail continuity survives legitimate external rotations only after a
  matching archive verifies cryptographically. No unauthenticated sidecar is
  used. Same-instance appends reuse verified file metadata; external changes
  require a bounded-record scan.
- Legacy plaintext and raw-master encrypted SHA chains are validated, copied
  byte-for-byte, reverified, made read-only and flushed before an atomic switch
  to a prepared new anchor. The anchor identifies the original full-file digest
  and final chain tag, both in H5's public digest format, with counts/format only.
  Current encryption mode changes also archive instead of mixing record formats.
- Making keys mandatory exposed an existing loader defect: every Keychain read
  failure was treated as missing, and `add-generic-password -U` could replace an
  existing/concurrently created key. Reproduced with fake replies and a controlled
  concurrent creation test, then fixed: only item-not-found permits exclusive
  creation; duplicate losers read the winning key. The tool path is fixed,
  execution bounded, exception messages sanitized and key repr hidden. All
  tests replace the Keychain/tool calls; none invokes the real service.
- `KeyPurpose` and derivation moved to `memory/purpose_keys.py` so audit startup
  never opens a memory database merely to obtain a key. Existing nine keys retain
  identical derivation bytes; `audit-log` and `audit-chain` are separate. The
  original `store.KeyPurpose` import remains valid. WP0.7's separate `pairing`
  addition must be retained when that branch later absorbs this work.
- H5 changes only audit producers: CLI shell arguments/errors, chat shell
  decisions/results and computer-use free-text metadata. They call the stdlib
  Ring-0 `audit_digest`. Plan fingerprints, allow rules, guard identities,
  checkpoints and result-parser hashes are untouched. Raw secret-looking hex is
  still redacted, not converted into a digest.
- The offline export CLI now supports both generations, verifies before output,
  never migrates input or creates a Keychain entry, and creates only an exclusive
  private output file. Existing destinations/input/symlinks are not overwritten.
  Errors expose no damaged input. Server and CLI composition return a configuration
  error if the audit key is unavailable, before model/listener initialization.
- Audit timing uses the existing `Clock` port/SystemClock, including bounded lock
  acquisition, generated timestamps and retention. Existing `AuditLogger` public
  operations remain; optional clock injection is documented in the registry.
- Final review refused group/world-writable non-sticky audit parents instead of
  chmodding them, while retaining private files under sticky shared parents. The
  export writer preserves valid JSON surrogate escapes instead of failing UTF-8
  encoding. Both changes followed failing tests.
- A second failure during archive creation is also covered: if the original
  disappears after copying and archive fsync fails, cleanup preserves the
  remaining copy. This originally bypassed the outer rotation/migration cleanup
  guard because the copy helper had not returned. The helper now checks the
  unchanged original before deleting an incomplete archive too; failed copies
  remain evidence and are never automatically promoted.
- The full run exposed a real pre-start prompt cancellation race: registered tasks
  could be cancelled before the orchestrator's cancellation handler ever entered,
  leaving no terminal reply. A deterministic fixture parks those coroutines before
  entry and reproduced the failure. InfrastructureHandlers now tracks which task
  bodies entered and sends the existing cancellation triplet for the unstarted
  requests, after the same owner/connection checks. Started prompts keep their
  existing handler. Both variants require exactly one cancellation error and one
  complete status for each request; no longer sleep or relaxed assertion was used.

The detailed local format and recovery contract is in `docs/audit-storage.md`;
the environment example and interface registry are updated. No IPC wire method,
feature flag, Swift source, approval policy or UI stub is changed. `audit.status`
and its report/UI remain P6 work. All 62 UI stubs still remain.

## Tests first and review fixes

Every command below ran inside this worktree with the isolated Poetry/Python 3.13
environment, fake HOME/CFFIXED_USER_HOME and test Keychain injection. Logs are
under ignored `.build/backend-evidence/wp0.8-*`. Real terminal summary output:

Keychain loader reproduction (`keychain-red-final`, exit 1):

```text
========================= 13 failed, 1 passed in 0.36s =========================
```

Default encryption/HMAC/migration/H5 reproduction (`audit-defaults-red`, exit 1):

```text
============================== 19 failed in 0.42s ==============================
```

Private storage, independent writers and purpose separation (`storage-red`, exit 1):

```text
========================= 12 failed, 3 passed in 0.95s =========================
```

Offline export and sanitized decoding failure (`export-red`, exit 1):

```text
========================= 8 failed, 15 passed in 0.29s =========================
```

Self-review added regressions before fixing silent incomplete/corrupt archive
copies and constructor retention of historical archives (`failure-review-red`):

```text
================== 3 failed, 9 passed, 30 deselected in 0.38s ==================
```

Key failure at composition and canonical clock (`startup-red`, exit 1):

```text
======================= 3 failed, 17 deselected in 0.80s =======================
```

Invalid typed payloads could previously create a record the verifier itself
would reject; the writer now refuses before mutation (`payload-red`, exit 1):

```text
================== 4 failed, 3 passed, 43 deselected in 0.41s ==================
```

Concurrent removal of the original during copying exposed an unsafe cleanup of
the now-only verified archive. Cleanup now requires the unchanged original name
to remain present (`race-red`, exit 1):

```text
======================= 2 failed, 26 deselected in 0.35s =======================
```

Focused intermediate green runs (exit 0; later full verification supersedes them):

```text
============================== 37 passed in 0.56s ==============================
============================= 223 passed in 5.59s ==============================
============================== 90 passed in 1.93s ==============================
============================== 41 passed in 1.37s ==============================
```

Final directory/export edge cases (`final-review-red`, exit 1):

```text
================== 3 failed, 1 passed, 32 deselected in 0.50s ==================
```

Cancel-all originally passed in isolation (`cancel-isolated`, exit 0), but the
forced pre-start window failed (`cancel-prestart-red`, exit 1), proving it could
not simply be dismissed as a timing flake:

```text
============================== 1 passed in 2.15s ===============================
============================== 1 failed in 9.00s ===============================
```

After fixes, cancellation/lifecycle/storage/export and native shell workload
audit inspections respectively passed (`cancel-and-review-focused`,
`workload-audit-focused`, both exit 0):

```text
============================== 47 passed in 5.05s ==============================
============================== 22 passed in 9.59s ==============================
```

Final copy/flush review (`archive-flush-red`, exit 1) reproduced the only-copy
deletion for both migration and ordinary rotation. The corrected archive,
migration, storage, retention and export tests then passed (`archive-flush-focused`,
exit 0):

```text
======================= 2 failed, 28 deselected in 0.43s =======================
============================== 74 passed in 0.77s ==============================
```

Existing tests were adapted only where the intentional format or IO boundary
changed: redaction is asserted on decoded data and ciphertext on disk; producer
hash expectations use the public prefix; failure injection targets actual
fd-relative open/unlink; expiry fixtures write authenticated old timestamps
rather than replacing live history with an unkeyed forgery. No skip, security
assertion or failure-preservation expectation was weakened.

## Full verification

The first complete Python run (`full-python`, exit 1) found the obsolete plaintext
audit reader in the shell workload fixture and the pre-start cancellation race:

```text
TOTAL                                                      29203   4522    85%
FAILED tests/integration/shell_workload/test_approval_workloads.py::test_once_deny_and_retry
FAILED tests/unit/test_ipc_regression_flows.py::test_cancel_without_request_id_cancels_all_client_prompts
============ 2 failed, 6646 passed, 8 skipped in 728.79s (0:12:08) =============
```

The workload helper now verifies and decodes through its actual live fixture
logger; it does not instantiate another writer. Secret-leak assertions now check
both encrypted disk bytes and decoded records, preserving their original privacy
coverage. The race fix is described above. Both failing checks pass in focused
verification. Four later review tests and the deterministic cancellation variant
will also be included in the final full run.

The second full run (`full-python-final`, exit 1; started before the last
archive-flush fix) passed both cancellation variants and all shell workloads.
Only wall-time limits failed: `send_form` in the unchanged benchmark measured
95.41 ms/turn against 80 ms, and three of the existing huge-label guard cases
exceeded 200 ms. The benchmark uses an in-memory audit callback, not this writer.
The raw log retains the full parameter ids and diagnostics:

```text
TOTAL                                                      29217   4543    84%
============ 4 failed, 6649 passed, 8 skipped in 864.59s (0:14:24) =============
```

The benchmark and all four huge-label cases passed alone (`performance-isolated`,
exit 0), with the same coverage, warning policy and thresholds. Neither test nor
measured implementation was changed:

```text
============================== 5 passed in 4.14s ===============================
```

The final full Python run includes the archive-flush fix (`full-python-complete`,
exit 0), with ResourceWarning and PytestUnraisableExceptionWarning elevated to
errors:

```text
TOTAL                                                      29217   4522    85%
================= 6655 passed, 8 skipped in 655.07s (0:10:55) ==================
```

The benchmark, all huge-label cases, both cancellation variants and all 74 shell
workloads passed in this full run. No Python warnings were reported; the eight
skipped node ids exactly match WP0.5. Final lint
and type checks (`ruff-complete`, `mypy-complete`, both exit 0):

```text
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 210 source files
```

Native debug build and the complete serial test run passed (exit 0):

```text
Build complete! (17.24 secs.)
✔ Test run with 1722 tests passed after 309.130 seconds.
```

CoreGraphics reported one active display and `Main display asleep: False` before
the run. `AXElementMapTests` passed in full (1.521 seconds); no display-asleep
exception is used for this WP. Existing native opt-in skip messages exactly
match WP0.5. The remaining-stub invariant passed, with all 62 markers retained.
Release and Xcode builds also passed (exit 0):

```text
Build complete! (144.64 secs.)
** BUILD SUCCEEDED **
```

Native commands ran serially through the existing isolated verification wrapper:
fake HOME/CFFIXED_USER_HOME, separate Swift/module caches and scratch path,
`swift test --no-parallel`, release build and unsigned `xcodebuild build` with
package resolution disabled. `xcodebuild test` and the product app were never
launched. The real Keychain/AX opt-ins stayed unset. Raw command argv, exit codes
and durations are in `wp0.8-native-results.json`; logs remain beside it.

Final self-review checked A-16, H5, current rotation/preservation behavior,
CLAUDE's rings/privacy rules and the full staged diff. The copy/flush cleanup
defect found during that review was reproduced and fixed before the final full
run. Existing purpose derivations, audit producer privacy tests, approval policy,
shell engine/classifier, IPC wire methods and all UI stubs are preserved.
`git diff --check` passed. No weakened security assertion, new skip or lowered
performance threshold was introduced. Integration is only into
`codex/backend-plan`; the handoff records its commit ids.

## Limits and remaining work

- A local HMAC chain without an external trusted checkpoint cannot detect
  replacement by a complete earlier valid history across restart. Known tails
  within a live writer are checked. Legacy public SHA records are not retroactively
  authenticated by migration.
- Unsupported, corrupt, unchained or wrong-key history refuses startup instead of
  being repaired/deleted. Crash leftovers can include duplicates/prepared files;
  they are never automatically promoted. Ordinary retention archives rather than
  reclaiming disk space. Archives and large directories need eventual P6 reporting.
- No real owner data, login Keychain, app launch, live UI, physical Touch ID or
  actual power-loss validation has been used. Automated fixture and build evidence
  must not be described as those checks or as completion of the full backend.
- PA-25 (WP0.7 pairing app/daemon lifecycle) remains unanswered. P1–P8 remain.
