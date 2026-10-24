# Orchestration

## 1. Waves and agents

| Wave | Task | Agent | Depends on | Can stub |
|---|---|---|---|---|
| 0 | [T00](tasks/00-foundations.md) | `foundations` | — | — |
| 0 | [T01](tasks/01-core-models.md) | `core-models` | — | — |
| 1 | [T05](tasks/05-approval-card.md) | `approval` | T00, T01 | — |
| 1 | [T02](tasks/02-timeline-composer.md) | `timeline` | T00, T01 | T05, T10 placeholders |
| 1 | [T10](tasks/10-receipt.md) | `receipt` | T00, T01 | — |
| 1 | [T11](tasks/11-settings.md) | `settings` | T00, T01 | — |
| 2 | [T03](tasks/03-palette.md) | `palette` | T00, T01, T02 | — |
| 2 | [T04](tasks/04-plan-review.md) | `plan-review` | T00, T01, T05 | T05 (use contract + placeholder frame) |
| 2 | [T06](tasks/06-terminal.md) | `terminal` | T00, T01, T05 | T05 (use contract + placeholder frame) |
| 2 | [T07](tasks/07-computer-use.md) | `computer-use` | T00, T01, T05 | T05 (use contract + placeholder frame) |
| 2 | [T08](tasks/08-notes.md) | `notes` | T00, T01, T02 | — |
| 2 | [T09](tasks/09-document-viewer.md) | `documents` | T00, T01, T05 | T05 (use contract + placeholder frame) |
| 2 | [T12](tasks/12-onboarding.md) | `onboarding` | T00, T01, T11 | — |
| 3 | [T13](tasks/13-integration-qa.md) | `integrator` | T02, T03, T04, T05, T06, T07, T08, T09, T10, T11, T12 | — |

```text
wave 0   T00 foundations ─┬─ T01 core-models
                          │
wave 1   T05 approval · T02 timeline+composer · T10 receipt · T11 settings      (parallel)
                          │
wave 2   T03 palette · T04 plan · T06 terminal · T07 computer use · T08 notes · T09 documents · T12 onboarding   (parallel)
                          │
wave 3   T13 integrator (wiring + QA + visual diff)
```

Run with Claude Code: `/build-wave 0`, review, merge; then `/build-wave 1`, etc. Single task: `/build-task T05`.

## 2. File ownership
Each task's "Owns" paths are exclusive. Two agents never edit the same file. Shared files (`MainPanelView.swift`, app entry) belong to T02 and T13 respectively; others request changes.

## 3. Branches and merge order
One branch per task: `redesign/<task-file>`. Merge order inside a wave: the order listed above. T00 and T01 merge before any wave-1 branch is rebased.

## 4. Status protocol
- `handoff/status/<TaskID>.md`: Shipped · Deviations (anatomy line, reason) · Stubs left · Open questions.
- `handoff/requests/<TaskID>.md`: change needed in someone else's files, with exact diff proposal.
The orchestrator resolves requests between waves.

## 5. Changing a contract
Only T01's owner edits `contracts/models.md` + the Swift models, between waves, with a note at the bottom of this file: date, change, affected tasks.

## 6. Definition of done (whole project)
- All 13 status files present, no `STUB(` left (`grep -r "STUB(" ui/` empty).
- T13 visual-diff reports for 01–12 show no unexplained deviation.
- Shared rules covered by UI tests.

## Change notes
(none yet)

### 2026-10-23 · pre-wave-0 · orchestrator
- **Renamed** to avoid collisions in the single `AIAgentApp` module (and with `AIAgentCore.AgentEvent`):
  `ToolCall` → `StepToolCall`, `Flashcard` → `NoteFlashcard`, `Note` → `NoteItem`,
  `AgentEvent` → `RunEvent` (`AgentEventStream` → `RunEventStream`). Affects T01, T02, T08, T13.
- **`NoteBlock.checklist`** takes `[NoteChecklistItem]` (ordered) instead of `[String: Bool]`. Affects T01, T08.
- **`ApprovalRequest`** matches the backend T0 approval contract: `id: String` (the backend's
  `approval_id`), `deadline: Date?` (the host doesn't send one yet; it times out at 60 s), plus
  `offersAlways` and `requiresOwnerAuth`. `RunEvent.approvalResolved` takes the `String` id.
  Affects T01, T04, T05, T06, T07, T09, T13. See `handoff/status/CONFLICTS.md` C1–C4 and C16.
- **Owns** remapped to the real tree, and each task's tests go in `ui/Tests/AIAgentUITests/Redesign/<TaskID>/`.

### 2026-10-23 · after T01 · orchestrator (accepts handoff/requests/T01.md Q2)
- `RunEvent` gains `assistantText(delta:isDone:)` (stream deltas had no case),
  `planProposed(planID: String)` (backend plan ids are `plan-<hex>` and carry no change
  count) and `runCompleted` (a final result with no receipt data, so no fake `.finished`).
  `.finished(TaskReceipt)` is emitted only when a real receipt exists (BACKEND.md R5).
  Affects T02, T04, T10, T13.
- `ToolActionCatalog.all` (18 actions from `reference/Settings.logic.md`) is the UI catalogue
  until the backend serves one (R2). Loosening **any** level or folder needs owner auth (C14).
- `PermissionStore`, `Journal` and `RunEventStream` are view/read models over IPC. Live
  backends are `LivePermissionBackend` and `UnavailableUndoBackend`; `InMemory*` and
  `RedesignFixtures` are `#if DEBUG` only and must never be reachable from production paths.

### 2026-10-23 · before wave 1 · orchestrator
- Existing tests that cover a surface's views are owned by that surface: T05 `ApprovalTests/*`,
  T11 `SettingsSnapshotTests.swift`, T06/T07 the view-level tests in `ShellTests/` and
  `ComputerUseTests/`. Copy and layout assertions may change with the design. **Security
  assertions may never be deleted or weakened**; each changed test is listed in the status file.

### 2026-10-23 · after wave 1 · orchestrator (request resolution)
- **F1 follow-up lane** (runs alongside wave 2, branch `redesign/f1-followups`):
  - owns T00's and T01's paths plus `State/AppState.swift` (accessor only) and `Views/Components/ResponseBubble.swift`;
  - applies T02 Q1 (`Theme.info`), T11 Q4 (tile colours and knob shadow), T10's `SegmentedPill` options, T05's per-button accessibility ids, T10's T01 asks (`CreatedItem.kind`, `TaskReceipt.undoneAt`), T11 Q3 (`AppState.memoryService`) and T02 Q3 (`ResponseBubble` timeline presentation);
  - then updates the finished wave-1 call sites that the requests name.
- T05 Q5: `ShellAllowListRows` stays (iOS settings use it).
- T13 owns all remaining wiring requests: T01 Q1, T02 Q2/Q5/Q6, T05 → T13, T10 → T13, T11 Q1/Q2.

### 2026-10-23 · F1 follow-ups · F1 (accepts T10 → T01, T02 Q1/Q3, T05 → T00, T10 → T00, T11 Q3/Q4)
- **Contract (additive):** `TaskReceipt.undoneAt: Date?` (default nil; `ReceiptBuilder` copies
  `ReceiptFacts.undoneAt`) and `CreatedItem.kind: note | folder | file` (BACKEND.md R5
  `created[].kind`). `ReceiptBuilder.noteCount(in:)` counts notes only, so "The note stays." and
  "Saved … as a note." ignore created folders and files. `ReceiptView` / `ReceiptModel` lose their
  `undoneAt:` parameter: the band reads the receipt's own `undoneAt`. Affects T10, T13.
- **Theme:** `Theme.info` (#5856D6 / #5E5CE6), `Theme.Tile.*` (seven fixed tile colours + `glyph`)
  and `Theme.knobShadow`. Affects T02, T11, and any wave-2 surface that wants Deep Think indigo.
- **Controls (additive, defaults unchanged):** `SegmentedPill(…, metrics: .regular | .tall,
  fillsWidth:)` and `Segment(…, badge:)`; `EqualButtonRow` gives each button its item id as its
  accessibility identifier and is an accessibility container.
- **`AppState.memoryService: any MemoryListing`** (the IPC client), next to `shellAllowListService`.
- **`ResponseBubble(…, presentation: .chat | .timeline)`**, default `.chat`. The live log's reply
  uses `.timeline` (text only, 400 14 pt on a 1.5 line). Affects T02, T13.
