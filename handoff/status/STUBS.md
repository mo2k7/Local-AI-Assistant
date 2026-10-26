# Remaining stubs

Generated from the tree on `redesign/main` after the QA fix lanes. Every `STUB(` in `ui/AIAgentUI` names the
`handoff/requests/BACKEND.md` item it waits on; `everyRemainingStubIsBackendBlocked` keeps it that way.
Production views render an honest unavailable/empty state at each one — never fixture data.

| R-item | Count |
|---|---|
| R1 | 0 |
| R2 | 4 |
| R3 | 5 |
| R4 | 8 |
| R5 | 10 |
| R6 | 2 |
| R7 | 9 |
| R8 | 4 |
| R9 | 3 |
| R10 | 11 |
| R11 | 3 |
| R12 | 2 |

| Where | Task | Waits on | Note |
|---|---|---|---|
| `Services/Journal/UndoBackend.swift:36` | T01 | R5 | there is no UI undo IPC yet (BACKEND.md R5 |
| `Services/Permissions/PermissionBackend.swift:12` | T01 | R10 | ` and throw `.unavailable`. |
| `Services/Permissions/PermissionBackend.swift:63` | T01 | R2 | no per-action levels IPC (BACKEND.md R2 `permissions.list`). |
| `Services/Permissions/PermissionBackend.swift:68` | T01 | R2 | no per-action levels IPC (BACKEND.md R2 `permissions.set`). |
| `Services/Permissions/PermissionBackend.swift:83` | T01 | R3 | only shell rules exist in the backend today (BACKEND.md R3). |
| `Services/Permissions/PermissionBackend.swift:93` | T01 | R3 | the allow store has no expiry (BACKEND.md R3 `shell.allow_update`). |
| `Services/Permissions/PermissionBackend.swift:98` | T01 | R10 | folders come from env `allowed_roots` at startup only (BACKEND.md R10 `folders.list`). |
| `Services/Permissions/PermissionBackend.swift:103` | T01 | R10 | no folder IPC (BACKEND.md R10; a mode change would be `folders.add` with the new mode). |
| `Services/Permissions/PermissionBackend.swift:108` | T01 | R10 | no folder IPC (BACKEND.md R10 `folders.add`). |
| `Services/Permissions/PermissionBackend.swift:113` | T01 | R10 | no folder IPC (BACKEND.md R10 `folders.remove`). |
| `Views/Composer/ComposerModel.swift:65` | T02 | R7 | BACKEND.md R7), so the field says so instead of pretending. |
| `Views/Composer/ComposerModel.swift:264` | T02 | R10 | no file index to suggest from (folders.list — BACKEND.md R10). |
| `Views/Composer/ComposerView.swift:238` | T02 | R7 | corrections while it runs — BACKEND.md R7 (`prompt.steer`). The field |
| `Views/DocumentViewer/DocCitationParser.swift:10` | T09 | R9 | nothing sends `result.doc` yet — BACKEND.md R9. The live chat therefore |
| `Views/DocumentViewer/DocumentChatSession.swift:260` | T09 | R9 | nothing calls this until the backend sends `result.doc` — BACKEND.md R9. |
| `Views/DocumentViewer/DocumentViewerModal.swift:39` | T09 | R9 | the host doesn't raise `doc.edit_proposed` yet — BACKEND.md R9. Nothing |
| `Views/History/TaskHistoryModels.swift:6` | T10 | R5 | BACKEND.md R5 `task.list`, so |
| `Views/History/TaskHistoryModels.swift:86` | T10 | R5 | BACKEND.md R5 — there is no `task.list` IPC yet, so |
| `Views/History/TaskHistoryWindow.swift:8` | T10 | R5 | BACKEND.md R5) and says so. |
| `Views/History/TaskHistoryWindow.swift:194` | T10 | R5 | BACKEND.md R5 (`task.list`, `task.receipt`). |
| `Views/Notes/NotesDrawerModel.swift:323` | T08 | R11 | BACKEND.md R11 — notes have no group (course / project) field, so every |
| `Views/Notes/NotesDrawerModel.swift:338` | T08 | R11 | BACKEND.md R11 — no `from_task_id` yet, so the "From:" link stays hidden. |
| `Views/Notes/NotesDrawerView.swift:231` | T08 | R11 | drag to reorder or regroup — notes.update takes no tab_order and |
| `Views/Onboarding/OnboardingModel.swift:81` | T12 | R10 | folder access has no IPC yet — BACKEND.md R10. The backend uses the folders it |
| `Views/Onboarding/OnboardingModel.swift:124` | T12 | R5 | live tasks don't end with a receipt yet — BACKEND.md R5. Until they do, the |
| `Views/Onboarding/OnboardingModel.swift:143` | T12 | R10 | the folder count isn't known to the app — BACKEND.md R10. |
| `Views/Onboarding/OnboardingModel.swift:273` | T12 | R5 | tasks end with a receipt — BACKEND.md R5. |
| `Views/Onboarding/OnboardingView.swift:184` | T12 | R5 | receipts aren't built for live tasks yet — BACKEND.md R5. |
| `Views/Onboarding/OnboardingView.swift:204` | T12 | R10 | folder access has no IPC yet — BACKEND.md R10. The step shows what the |
| `Views/Palette/PaletteLiveCatalog.swift:18` | T03 | R7 | `, BACKEND.md R7 / R10). |
| `Views/Palette/PaletteLiveCatalog.swift:350` | T03 | R7 | normal prompts can't pause after a step — no pause IPC (BACKEND.md R7). |
| `Views/Palette/PaletteLiveCatalog.swift:358` | T03 | R7 | corrections while a task runs need `prompt.steer` (BACKEND.md R7). |
| `Views/Palette/PaletteLiveCatalog.swift:758` | T03 | R7 | "Ask the Agent" becomes a correction while a task runs, which needs |
| `Views/PlanReview/PlanReviewModel.swift:137` | T04 | R4 | BACKEND.md R4); fixtures only. |
| `Views/PlanReview/PlanReviewPanes.swift:38` | T04 | R4 | drag changes onto a folder / rename a folder — BACKEND.md R4. |
| `Views/PlanReview/PlanReviewPanes.swift:222` | T04 | R4 | retarget a change to another folder — BACKEND.md R4. |
| `Views/PlanReview/PlanReviewPanes.swift:457` | T04 | R4 | rename a change — BACKEND.md R4. |
| `Views/PlanReview/PlanReviewPanes.swift:475` | T04 | R4 | pick another folder — BACKEND.md R4. |
| `Views/PlanReview/PlanReviewPlan.swift:271` | T04 | R4 | per-op reasons — BACKEND.md R4 (`plan.ready` ops[].why). |
| `Views/PlanReview/PlanReviewSheets.swift:120` | T04 | R5 | Undo All and Open Receipt for a plan — BACKEND.md R5 (`files.undo`, |
| `Views/PlanReview/PlanReviewStyle.swift:158` | T04 | R4 | per-file and per-folder include/exclude — BACKEND.md R4 (`files.plan_update`). |
| `Views/PlanReview/PlanReviewView.swift:360` | T04 | R4 | revise the plan in words — BACKEND.md R4 (`prompt.plan_ref` intent "revise"). |
| `Views/Receipt/ReceiptPresentation.swift:32` | T10 | R6 | no per-task usage on the wire yet — BACKEND.md R6. The Usage tab |
| `Views/Receipt/ReceiptPresentation.swift:547` | T10 | R6 | model, tokens, steps and mode aren't recorded per task yet — BACKEND.md R6. |
| `Views/Settings/FoldersPane.swift:22` | T11 | R10 | folder access isn't available from the app yet — BACKEND.md R10. |
| `Views/Settings/PrivacySettingsPane.swift:207` | T11 | R12 | receipts and their retention don't exist in the backend — BACKEND.md R5, R12. (Owned by R12: P2 WP2.3 narrows the marker to R12, P6 WP6.10 removes it; see `docs/backend-plan/99-traceability.md`.) |
| `Views/Settings/PrivacySettingsPane.swift:212` | T11 | R12 | live status — BACKEND.md R12 `audit.status`. |
| `Views/Settings/SettingsWindowView.swift:28` | T11 | R3 | no `rules.update` (BACKEND.md R3) or `folders.*` (BACKEND.md R10) IPC yet. |
| `Views/Settings/ToolPermissionsModel.swift:109` | T11 | R2 | the backend doesn't send `max_level` yet (BACKEND.md R2); this is its |
| `Views/Settings/ToolPermissionsPane.swift:24` | T11 | R2 | per-action levels aren't adjustable live — BACKEND.md R2. |
| `Views/Settings/WithoutAskingPane.swift:34` | T11 | R3 | the allow store has no use count or last use — BACKEND.md R3. |
| `Views/Settings/WithoutAskingPane.swift:208` | T11 | R3 | no `rules.update` IPC — BACKEND.md R3. |
| `Views/Shell/TerminalCommandBlock.swift:308` | T06 | R7 | the plan step label ("Step 3 · Clear stale |
| `Views/Shell/TerminalCommandBlock.swift:324` | T06 | R8 | no re-run IPC — BACKEND.md R8 (`shell.rerun`). Disabled; it never runs anything. |
| `Views/Shell/TerminalPanelActions.swift:25` | T06 | R8 | Re-run needs `shell.rerun` — BACKEND.md R8. It must never spawn a process, |
| `Views/Shell/TerminalPanelModel.swift:15` | T06 | R8 | persisted command history needs `shell.history` — BACKEND.md R8. |
| `Views/Shell/TerminalPanelModel.swift:202` | T06 | R8 | Re-run needs `shell.rerun {run_id}` (fresh classification + card) — BACKEND.md R8. |
| `Views/Shell/TerminalPanelView.swift:516` | T06 | R10 | "Allowed folders …" needs the folder list from the backend — BACKEND.md R10. |
| `Views/Timeline/TimelineModel.swift:456` | T02 | R7 | corrections need `prompt.steer` + `step.correction` — BACKEND.md R7. |
| `Views/Timeline/TimelineNodeViews.swift:166` | T02 | R7 | no "of N" total exists — `step.*` events with `total` are BACKEND.md R7. |
| `Views/Timeline/TimelineNodeViews.swift:958` | T13 | R5 | the backend sends no receipt yet — BACKEND.md R5 — so live |

R1 completion (2026-10-26, desktop reliability): host deadlines and audited resolutions now
ship behind `system.approval_events`, with real native consumers and old-backend fallback.
The R1 marker was removed only after combined real-bridge deadline regressions passed.
