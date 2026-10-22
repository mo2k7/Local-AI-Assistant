# Computer-use improvement task list

**Completed:** all 23 ordered design files; implementation of 01–09 only. Items 10–23 remain design-only.

**Owner authorization:** create 23 files in chat order, implement only the first nine, work independently, test, and do not start the app. Work stays in the existing checkout because git writes are unavailable. Prior uncommitted fixes are preserved.

## Deliverables

- [x] Inspect the handoff, current implementation and baseline changes.
- [x] Write 23 separate numbered design/implementation documents and this task list.
- [x] 01 [Accurate safety classifier](01-accurate-safety-classifier.md) — implemented and verified offline
- [x] 02 [Clear task permissions](02-clear-task-permissions.md) — implemented and verified offline
- [x] 03 [Full task memory](03-full-task-memory.md) — implemented and verified offline
- [x] 04 [Resumable long runs](04-resumable-long-runs.md) — implemented and verified offline
- [x] 05 [Reliable document editing](05-reliable-document-editing.md) — implemented and verified offline
- [x] 06 [Complex-app support](06-complex-app-support.md) — implemented and verified offline
- [x] 07 [Faster execution](07-faster-execution.md) — implemented and verified offline
- [x] 08 [Smarter recovery](08-smarter-recovery.md) — implemented and verified offline
- [x] 09 [Trustworthy controls](09-trustworthy-controls.md) — implemented and verified offline
- [x] 10 [App-specific playbooks](10-app-specific-playbooks.md) — design complete; implementation deferred
- [x] 11 [Reading coverage](11-reading-coverage.md) — design complete; implementation deferred
- [x] 12 [Spreadsheet understanding](12-spreadsheet-understanding.md) — design complete; implementation deferred
- [x] 13 [Focus protection](13-focus-protection.md) — design complete; implementation deferred
- [x] 14 [Multi-monitor support](14-multi-monitor-support.md) — design complete; implementation deferred
- [x] 15 [Live task changes](15-live-task-changes.md) — design complete; implementation deferred
- [x] 16 [Safe parallel work](16-safe-parallel-work.md) — design complete; implementation deferred
- [x] 17 [Conflict detection](17-conflict-detection.md) — design complete; implementation deferred
- [x] 18 [Download management](18-download-management.md) — design complete; implementation deferred
- [x] 19 [Multilingual safety](19-multilingual-safety.md) — design complete; implementation deferred
- [x] 20 [Better research judgment](20-better-research-judgment.md) — design complete; implementation deferred
- [x] 21 [Startup self-check](21-startup-self-check.md) — design complete; implementation deferred
- [x] 22 [Honest completion receipt](22-honest-completion-receipt.md) — design complete; implementation deferred
- [x] 23 [Realistic stress tests](23-realistic-stress-tests.md) — design complete; implementation deferred

## Verification tasks

- [x] Exercise the active session, both launcher paths, schema boundary, architecture rules, audit and owner controls with fake IO.
- [x] Run integrated Python checks: 1329 passed, 4 expected meta-schema skips.
- [x] Run final focused Python regressions after cleanup: 68 passed (overlaps the integrated run).
- [x] Build the native target and run 269 selected native tests across document, provenance, overlay, handback, layout and capture logic.
- [x] Run Ruff, focused mypy (21 clean source files) and git diff --check.
- [x] Run a fresh-context review; fix Undo scope/uncertainty, false read loops and retention wording. Verify additional denial-resume and Unicode fixes.
- [x] Update runbook, wire protocol, future live checklist and host budget examples.
- [x] Save [verification evidence and limits](VERIFICATION.md). Broader checks are not represented as green.
- [x] Keep the product app, backend, browser, real input and production Keychain unstarted/unused.

## Deliberate boundaries

No implementation of 10–23. No model/thinking downgrade. No default step cap; host budgets remain configurable. No weakening of sandbox paths, tool validation, audit history, owner authentication or uncertain-outcome protection. No new purchase/site allowlist.

Exact text editing supports native text controls and verifies in-app readback. Actual disk saving, rich formatting, real HID/Touch ID and arbitrary application compatibility remain live verification items. Window scope uses exact titles, not persistent document IDs; secret detection is bounded.

Full-repository mypy still has three errors in unchanged modules. Socket-framing tests cannot bind in this sandbox, and broader legacy native batches include an unavailable event source and bounded timeouts. See the evidence record for exact distinctions.

## Preserved baseline

Earlier IPC sender binding, quiet handback, Safari root handling, simple approval cards, cursor visibility, control-bar movement and unlimited-step changes were already in the working tree. They were preserved and covered where applicable by the new focused checks. Historical test counts were not used as evidence of this implementation.
