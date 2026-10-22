# 12. Spreadsheet understanding — Design and Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans for task-by-task inline execution. User authorized independent implementation of items 01–09 only on 2026-10-21; items 10–23 remain design-only.

**Goal:** Edit and verify formulas, references, filters and charts.

**Architecture:** Introduce workbook/sheet/range identity, typed cell values, formula-aware patches and recalculation checks through supported application interfaces. Preserve styles and formulas outside the target range, validate references and compare computed outputs.

**Tech stack:** Python 3.13, immutable contracts, existing validated tool execution, Swift/AppKit accessibility, SwiftUI, pytest and Swift Testing.

**Spec:** [Approved scope and task list](TASKS.md). This file preserves item 12 from the chat in the same order.

**Status:** Design only — do not implement in this run.

## Constraints

- Never launch the app, backend, browser, simulator or real computer input during this run.
- Preserve existing workspace edits, selected model/thinking level, sandbox paths, input validation and append-only audit.
- The model and observed page/document text cannot create permissions or authenticate approval.
- Tests use fake screens, fake input, temporary files and test keys; never production Keychain.
- Every executed UI action must retain owner cancellation, fresh validation and audit-before-execute.

## Implementation boundary

- `Future spreadsheet adapter`
- `document revision checks`
- `range verifier`

## Implementation sequence

1. Add typed workbook/sheet/range references and a capability port for native spreadsheet reads, formulas and recalculation state.
2. Implement supported-app adapters that read formulas separately from displayed values and build bounded range patches against the current revision.
3. Apply only the requested cells while preserving surrounding formulas/styles. Verify recalculated results and references; refuse unsupported workbook features.
4. Test relative/absolute references, hidden/filter rows, locale numbers, merged cells, recalculation errors and chart-source changes using disposable workbooks.

## Work and verification

- [ ] Define versioned interfaces and conservative defaults before changing callers.
- [ ] Add focused failing regressions: Relative/absolute references, filtered rows, merged cells, dates, errors, calculation mode and unsupported workbook features.
- [ ] Implement the behavior above and wire it into the active execution path.
- [ ] Run focused regressions and relevant existing security/control tests; record actual command, exit and test count.
- [ ] Review unsafe fallbacks, stale state, malformed input and cancellation; fix evidence-backed defects.
- [ ] Update protocol/runbook and implementation evidence. Keep unverified live behavior explicit.

## Acceptance

Relative/absolute references, filtered rows, merged cells, dates, errors, calculation mode and unsupported workbook features.

The implementation is intentionally deferred. This document specifies the next authorized package when the owner chooses it.

## Evidence

Design complete. No implementation or tests were executed for this package; it remains outside this run's authorized first-nine implementation scope.

