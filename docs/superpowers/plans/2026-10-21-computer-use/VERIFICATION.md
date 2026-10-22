# First-nine implementation — verification record

Date: 2026-10-22. Items 01–09 are implemented; items 10–23 have designs only.
The product app, backend and browser were **not launched**. No real input, real purchases,
provider calls or production Keychain access were used. Tests use fake screens, native
accessibility doubles, invisible layout fixtures, temporary files and test encryption keys.

## Completed checks

| Check | Result | Evidence |
|---|---|---|
| Integrated Python computer-use, controls, schema, audit, IPC bridge and architecture | **1329 passed, 4 skipped**, exit 0, 37.87 s | [Log](evidence/python-integrated.log) |
| Final checkpoint, scope, recovery, sequence and protocol regressions after small cleanup changes | **68 passed**, exit 0 | [Log](evidence/python-final-regressions.log) |
| Final schema, tool catalog and protocol documentation checks | **40 passed**, exit 0 | [Log](evidence/schema-documentation-final.log) |
| Native documents and navigation provenance | **11 passed**, exit 0 | [Log](evidence/native-00.log) |
| Native fake AX trees | **8 passed**, exit 0 | [Log](evidence/native-01.log) |
| Native overlay/approval model | **136 passed**, exit 0 | [Log](evidence/native-02.log) |
| Native handback/session glue | **34 passed**, exit 0 | [Log](evidence/native-03.log) |
| Native control bar and approval-card layout | **4 tests passed** with parameterized cases, exit 0 | [Log](evidence/native-04.log) |
| Native screen/redaction/provider logic | **76 passed**, exit 0 | [Log](evidence/native-05.log) |
| Ruff on touched production modules and new regression files | Passed, exit 0 | [Log](evidence/ruff.log) |
| Mypy on computer-use package and new contracts/adapter | **21 source files clean**, exit 0 | [Log](evidence/mypy-computer-use.log) |
| Native compilation/linking | Passed as part of native tests; product binary was not launched | [Build and test log](evidence/native-00.log) |
| Whitespace validation | `git diff --check`, exit 0 | Run in final checkout |

The selected native batches total **269 tests**. Counts in different Python rows overlap and
must not be added together. The four Python skips are schema meta-schemas which intentionally
do not have an execution tier.

## Reproduction

Use the repository Poetry environment, not an inherited environment from another project:

```sh
env -u VIRTUAL_ENV -u CONDA_PREFIX poetry run pytest \
  tests/unit/test_cu*.py tests/unit/test_computer_use*.py \
  tests/unit/test_architecture_rules.py tests/unit/test_ipc_bridge.py \
  tests/integration/test_cu_live_e2e.py tests/unit/test_agent_graph_tool_pipeline.py \
  tests/unit/test_schema_validator.py tests/unit/test_schema_security_tier.py \
  tests/unit/test_audit_logger_integrity.py -q --no-cov

env -u VIRTUAL_ENV -u CONDA_PREFIX poetry run mypy \
  agent_host/computer_use agent_host/contracts/types/computer_scope.py \
  agent_host/contracts/ports/computer_checkpoints.py agent_host/adapters/computer_checkpoints.py

python3 docs/superpowers/plans/2026-10-21-computer-use/evidence/native-verification-command.py
git diff --check
```

The native command builds in `.build/cu-handoff-swift`, disables opt-in real AX tests,
selects fake/local suites, bounds each batch and rejects a zero-test result. It never starts
the product app. Its logs go to `/private/tmp`; the recorded results above are copied here.

## Review fixes verified

- Undo now checks the original window and approved scope, saves an in-flight marker and
  blocks repeat input/completion after an unknown outcome.
- Forward document chunks count as progress; repeating the same chunk still trips loop bounds.
- Expiry wording matches actual cleanup: resume expires after seven days, with file removal
  on the next storage access rather than an implied background deletion promise.
- Resume retains denied target identities, including nearby points and alternate click forms;
  approval grants do not survive. Raw labels/commands are not persisted as denial identity.
- Native reading rejects offsets inside surrogate pairs and keeps combining characters intact.
  The new test exposed an incorrect Foundation range conversion; explicit UTF-16-to-String
  index validation fixed it.
- Fake AX traversal/window tests now inject display bounds. Production defaults still read
  actual display geometry; no test-only bypass was added to the application flow.

One fresh-context read-only review identified the first four review concerns (Undo uncertainty,
Undo scope, long reads and retention wording). Fixes were exercised by regressions. Additional
self-review and native tests found the resume-denial and Unicode defects above.

## Broader checks that are not green

The complete repository is **not certified green**:

- Full `mypy agent_host` reports three errors in unchanged files:
  `adapters/langchain/tools.py:80`, `adapters/tools/read_screen/handler.py:49` and
  `adapters/tools/generate_image/handler.py:347`. A diff check confirms those files were not
  changed by this work. [Full output](evidence/mypy-full-repository.log).
- Four socket-framing integration tests fail because the sandbox refuses local socket binding
  with `PermissionError: Operation not permitted`. No permissions were relaxed to run them.
  [Recorded errors](evidence/socket-framing-limits.log).
- A broader native attempt found `CGEventSource` unavailable and four older batches timed out
  (executor rounds, agent routing/control rounds and input-monitor tests). These are unverified,
  not passes; the timeouts were bounded and stopped. The earlier Unicode and fake-display
  failures in that attempt were subsequently fixed and retested in the selected green suites.
  [Original attempt](evidence/native-broad-attempt.log).
- A full Swift package attempt was cancelled after stalling in unrelated backend-startup tests.
  It is not counted as a successful check. The native build retains an existing unused-local
  warning in `typeText`; it is not a build failure.

## Live behavior still to verify later

Real Touch ID/HID approval, macOS permissions, browser/provider latency, same-titled document
windows, actual Save/reopen, rich formatting and application-specific behavior need the
[on-device checklist](../../../computer-use-live-checklist.md). Running that checklist was
explicitly outside this task because the owner said not to start the app.

Document editing currently covers supported native text controls. Window scope uses bundle ID
and exact title, not a persistent document ID. Secret-pattern blocking is not comprehensive
DLP. These limits are also recorded in the individual implementation files.

## 2026-10-22 live approval-startup regression

The owner-run request at 12:19–12:21 received successful Gemini responses, but no
computer-use session started. The backend's IPC outbox recorded six failed
`computer_use` calls before the request was cancelled. The first research scope
incorrectly included `apps: ["Safari"]`; a second used `com.apple.Safari` (still
invalid in research scope), and subsequent requests correctly omitted `apps`.
Every attempt was presented as "Not approved" without an approval request.

Root cause: `ComputerTaskRequest.from_mapping` failures were stored in the same
request-wide refusal variable as actual owner denials. Corrected arguments could
never recover. The fix routes malformed task options through normal validation
feedback instead, logs the reason, and allows a corrected request to reach fresh
owner approval. Real denials, timeouts and unsupported-model refusals stay binding.
Schema descriptions now distinguish research hosts from document app/window scope.

Verification:

- Both new allow/deny regression cases failed before the fix because the corrected
  request never produced an approval prompt. Both pass after the fix.
- **70 passed**: task approval, task scope, long-task features, review regressions,
  tool wrapper and live IPC integration suites. Nothing launches before approval;
  exactly the approved scope is handed to the session; denial blocks further prompts.
- **101 passed, 4 expected skips**: schema validator, security tiers and permission schemas.
- Changed-code Ruff and `mypy agent_host/core/orchestrator.py` passed. Diff checks passed.
- Full Python suite with `--maxfail=1 --no-cov`: **225 passed, 4 skipped, 1 failed**,
  stopping at `tests/unit/test_browse_web_security.py::test_fetch_url_respects_redirect_policy_callback`.
  It received `redirect_security_violation` instead of `robots_txt_blocked`; those
  browser implementation/test files were unchanged. This is not a green full suite.
  [Full attempt](evidence/python-scope-recovery-full-attempt.log).

Commands used `env -u VIRTUAL_ENV poetry run` to avoid an inherited virtualenv from
another project. Tests used isolated fake provider/desktop boundaries and temporary
storage. The product app was not started or restarted. Restart its backend before
retesting: `core.orchestrator` is not in the hot-reload module list. Live verification
of the corrected flow remains outstanding.
