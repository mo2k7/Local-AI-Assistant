# WP0.2 — Shared sealed documents and purpose keys

Status: **Done and integrated** into `codex/backend-plan` through `d17be12`.
Verified implementation commit: `ebafe04`. Branch
`codex/backend-p0-wp0.2-sealed-documents`, based on integration `8d3bb74` after
the verified WP0.1/WP0.1b pair. No UI stub belongs to this WP. While the final
backend run was executing, the owner merged infra-audit into main (`5008be3`).
The subsequent main synchronization is recorded in `MAIN-SYNC-2026-10-25.md`;
its full matrix must pass before another package starts.

## Implementation and adaptations

- Added the stdlib-only `StoreState` contract and frozen `SealedLoad`. The shared
  `SealedDocument` reads a private, owned regular file through held no-follow
  parent descriptors, caps both stat size and actual reads, verifies AES-GCM/AAD,
  and returns an immutable top-level JSON object or a typed problem. It rereads
  every time, never logs contents, and contains descriptor-close failures too.
  Only an absent parent/file during open reports `missing`; a later read/stat/
  close failure reports damage, even if its exception is `FileNotFoundError`.
- Saving serializes finite JSON, enforces the encrypted byte cap, creates or
  tightens only a dedicated owned store directory, writes a private exclusive
  temporary file, fsyncs, atomically replaces through the held descriptor, and
  fsyncs the directory. Cleanup is registered only after a successful exclusive
  open; a name collision never removes another writer's file. All ordinary
  failures, including cleanup/close failures, stay inside the `AdapterError`
  boundary.
- M7/M9 require stronger parent handling than the old pseudocode. Extracted the
  already implemented P0-D4 shared-parent check from `_path_security.py` and the
  no-follow directory walk from `files/io.py` into `memory/private_files.py`.
  Files re-exports the same helper. Added creation support and fixed a child-fd
  leak if closing its predecessor fails; no parallel path-safety implementation.
- `shared_roots` is an optional constructor keyword so composition can supply
  the actual configured roots for M7. Both HOME/account-home spellings, their
  ancestors, shared system locations and configured-root ancestors are refused.
  Only macOS's fixed `/tmp`, `/var`, `/etc` aliases are normalized for operations;
  user-controlled parent symlinks are refused even after construction.
- Listed dedicated `permissions`, `rules`, `folders`, `privacy`, `owner_auth`
  directories alongside `shell`/`receipts` in `SEALED_STORE_NAMES`. Retained all
  original flat names and damaged-copy denies. `90-interfaces.md` section 10 is
  the canonical M7 storage layout for later WPs; none of those future stores is
  implemented here and no existing data is silently migrated.
- Migrated `ExactCommandAllowStore` onto the primitive, preserving its lock,
  public API, normalization, parser, size cap, path, AAD and JSON format. Its
  existing three required test files have zero diff. Composition passes roots.
- Added the nine named HMAC purpose keys. Existing shell and checkpoint methods
  delegate with byte-identical keys, verified against the original derivations
  and a legacy encrypted checkpoint. Contracts/core do not import infrastructure.

## Source anchors rechecked

The spec's old `_read_file`/`_private_directory` and inline derivations existed at
this WP's base. No changes to these files were present in `7f15ef0..main` when
checked. The current `main` ref was `b2a8e34`; the advancing infra-audit branch
had not been merged into it. Existing stronger parent-descriptor handling from
WP0.1 was reused instead of the spec's path-based parent open. Current entry
points are `memory/sealed_file.py:58`, `memory/private_files.py:24,39`,
`memory/store.py:491,498,502`, `shell/allow_store.py:42`, and `composition.py`'s
existing `register_shell` wiring. The old line numbers are not implementation
authority.

## Tests first and corrections

Raw output is preserved under `.build/backend-evidence/wp0.2-*.log` (local,
ignored artifacts). Initial import-red run, exit 2 (`wp0.2-red.log`):

```text
ModuleNotFoundError: No module named 'agent_host.memory.sealed_file'
ImportError: cannot import name 'KeyPurpose' from 'agent_host.memory.store'
2 errors in 0.37s
```

First focused run, exit 1 (`wp0.2-focused-first.log`):

```text
======================== 2 failed, 227 passed in 9.63s =========================
```

Both failures were new fixture assumptions: `python -I` deliberately excludes
the checkout import path, and this Python's JSON decoder accepted the selected
nesting depth. The crash subprocess now receives the checkout path explicitly
while retaining `-I`; its expected forced exit and old-file assertion remain.
The parser-resource test injects an actual `RecursionError` at the plaintext
parser, rather than guessing a platform's decoder depth limit. Existing tests
were neither skipped nor loosened.

Self-review added failing cleanup, collision, descriptor-walk and dedicated
folder regressions before fixing the implementation. The intermediate run
(`wp0.2-cleanup-red.log`, exit 1) had `5 failed, 40 passed in 0.91s`, including
the still-incorrect nesting fixture. After that fixture correction, the actual
implementation failures were (`wp0.2-boundaries-red.log`, exit 1):

```text
FAILED tests/unit/test_sealed_file.py::test_load_close_failure_is_typed[file]
FAILED tests/unit/test_sealed_file.py::test_load_close_failure_is_typed[directory]
FAILED tests/unit/test_sealed_file.py::test_save_close_failure_is_wrapped
FAILED tests/unit/test_sealed_file.py::test_exclusive_temp_collision_does_not_delete_unowned_file
FAILED tests/unit/test_sealed_file.py::test_parent_walk_closes_child_if_previous_close_fails
FAILED tests/unit/test_blocked_paths_composition.py::test_dedicated_sealed_store_folders_are_blocked_under_shared_parent
========================= 6 failed, 53 passed in 0.94s =========================
```

Focused command, exit 0 (`wp0.2-focused.log`):

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX HOME="$PWD/.build/test-home" \
  CFFIXED_USER_HOME="$PWD/.build/test-home" poetry run pytest \
  tests/unit/test_sealed_file.py tests/unit/test_purpose_keys.py \
  tests/unit/test_shell_allow_store.py tests/unit/test_shell_ipc_handlers.py \
  tests/unit/test_shell_tool.py tests/regression/test_files_parent_nofollow.py \
  tests/unit/test_blocked_paths_composition.py tests/unit/test_blocked_set.py \
  tests/unit/test_architecture_rules.py
```

```text
============================= 236 passed in 8.84s ==============================
```

Final self-review found that the missing-file exception handler also covered
read/stat/close errors after open. This could incorrectly signal first use to a
future consuming store. Added a failing `FileNotFoundError` read fixture before
narrowing the exception handler to the open operations
(`wp0.2-read-state-red.log`, exit 1):

```text
FAILED tests/unit/test_sealed_file.py::test_load_read_failure_is_typed[FileNotFoundError]
================== 1 failed, 1 passed, 45 deselected in 0.52s ==================
```

The same focused command after that fix (`wp0.2-focused-final.log`, exit 0):

```text
============================= 237 passed in 9.02s ==============================
```

Also verified `git diff --exit-code -- tests/unit/test_shell_allow_store.py
tests/unit/test_shell_ipc_handlers.py tests/unit/test_shell_tool.py`: empty,
exit 0. The suite covers FIFO/owner/mode/tamper/AAD/key/size failures, parser and
I/O errors, read growth after stat, failed precommit writes, a killed subprocess,
8 concurrent writers with 50 saves each, and parent-directory swaps.

## Full verification

All required checks exited 0. The first full backend matrix passed before the
final read-state correction; the complete backend matrix then passed again on
the final implementation. All native tests/builds passed. All commands
run from the assigned worktree, with `VIRTUAL_ENV`/`CONDA_PREFIX` unset and both
`HOME` and `CFFIXED_USER_HOME` set to `$PWD/.build/test-home`.

`poetry run pytest` also used
`PLAYWRIGHT_BROWSERS_PATH="$PWD/.build/playwright"`. Output
(`wp0.2-full-pytest.log`, exit 0):

```text
TOTAL                                                      27268   4727    83%
=========== 5723 passed, 8 skipped, 11 warnings in 465.29s (0:07:45) ===========
```

Final complete run after the read-state correction
(`wp0.2-full-pytest-final.log`, exit 0):

```text
TOTAL                                                      27269   4727    83%
=========== 5724 passed, 8 skipped, 11 warnings in 471.89s (0:07:51) ===========
```

This adds 55 passing tests over the verified WP0.1b baseline (5,669), with the
same eight skips and eleven warnings. No new skip or relaxed security assertion.

`poetry run ruff check .` and `poetry run mypy agent_host`
(`wp0.2-ruff.log`, `wp0.2-mypy.log`, both exit 0):

```text
All checks passed!
agent_host/ipc/streaming.py:197: note: By default the bodies of untyped functions are not checked, consider using --check-untyped-defs  [annotation-unchecked]
Success: no issues found in 195 source files
```

Ruff/mypy were repeated after the read-state correction, both exit 0 with the
same output (`wp0.2-ruff-final.log`, `wp0.2-mypy-final.log`).

Native commands also unset `AIAGENT_UI_KEYCHAIN_TESTS` and `AIAGENT_UI_AX_TESTS`,
and set both `CLANG_MODULE_CACHE_PATH` and `SWIFTPM_MODULECACHE_OVERRIDE` to
`$PWD/.build/module-cache`. The following Swift options applied to every command:

```sh
--package-path ui --scratch-path .build/codex --cache-path .build/swift-cache \
--config-path .build/swift-config --security-path .build/swift-security \
--disable-automatic-resolution
```

`swift build` (`wp0.2-swift-build.log`, exit 0):

```text
Build complete! (11.37 secs.)
```

`swift test --no-parallel` (`wp0.2-swift-test.log`, exit 0):

```text
✔ Test run with 1658 tests passed after 287.012 seconds.
```

`swift build -c release` (`wp0.2-swift-release.log`, exit 0):

```text
Build complete! (99.20 secs.)
```

Xcode command (`wp0.2-xcode-build.log`, exit 0):

```sh
xcodebuild build -project ui/AIAgent.xcodeproj -scheme AIAgentApp \
  -destination 'platform=macOS' -derivedDataPath "$PWD/.build/xcode" \
  -disableAutomaticPackageResolution -skipPackageUpdates -jobs 2 CODE_SIGNING_ALLOWED=NO
```

```text
** BUILD SUCCEEDED **
```

The serial native runner records exact argv/exit statuses in
`wp0.2-native-results.json`. Existing resource/Swift warnings are in the raw
logs; no Swift source changed. Existing Keychain/AX opt-in skips remain disabled.

## Self-review and residual limits

Reviewed against D-09, M7/M9, WP0.2 and the repository ring/security rules. No
wire shape, model tool, approval path, Swift source or stub changed. A-24's
administrator policy is unchanged. Test values, databases, HOME and native
caches are isolated; no real Keychain, owner data or product app is used.

Atomic replacement prevents a partial document from becoming the target. An
error after replacement (directory fsync or close) can still leave the complete
new document present; the module and canonical interface document this, and
tests verify it. Schema/version/rollback policy and failed-narrowing recovery
belong to the consuming stores in later WPs. The mapping proxy is intentionally
top-level only, as specified. Abrupt process termination may leave an encrypted
private pending file; subsequent saves work, and this primitive does not delete
another process's pending files. Automated fixtures do not establish live app
readiness; the overall P0–P8 goal remains incomplete.
