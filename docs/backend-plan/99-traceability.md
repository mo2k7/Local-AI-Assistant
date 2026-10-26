# 99 · Traceability

What implements what, and in which order. Names and shapes are in `90-interfaces.md`; the
decisions are in `00-architecture.md`. A row here that disagrees with a phase spec is a bug in
this file: the phase spec wins.

---

## 1. Stubs → R-item → phase / WP

All 62 `STUB(Txx)` markers in `handoff/status/STUBS.md` (paths under `ui/AIAgentUI/`). Each is
removed by exactly one WP. "Edited" marks a WP that only rewrites a marker another WP removes.

| # | File:line | Task | R | Removed in | Edited by |
|---|---|---|---|---|---|
| 1 | `Services/Journal/UndoBackend.swift:36` | T01 | R5 | P2 WP2.5 | – |
| 2 | `Services/Permissions/PermissionBackend.swift:12` | T01 | R10 | P3 WP3.8 | P4 WP4.5/4.7 rewrite the header's R2/R3 wording |
| 3 | `Services/Permissions/PermissionBackend.swift:63` | T01 | R2 | P4 WP4.5 | – |
| 4 | `Services/Permissions/PermissionBackend.swift:68` | T01 | R2 | P4 WP4.5 | – |
| 5 | `Services/Permissions/PermissionBackend.swift:83` | T01 | R3 | P4 WP4.7 | – |
| 6 | `Services/Permissions/PermissionBackend.swift:93` | T01 | R3 | P4 WP4.7 | – |
| 7 | `Services/Permissions/PermissionBackend.swift:98` | T01 | R10 | P3 WP3.8 | – |
| 8 | `Services/Permissions/PermissionBackend.swift:103` | T01 | R10 | P3 WP3.8 | – |
| 9 | `Services/Permissions/PermissionBackend.swift:108` | T01 | R10 | P3 WP3.8 | – |
| 10 | `Services/Permissions/PermissionBackend.swift:113` | T01 | R10 | P3 WP3.8 | – |
| 11 | `Views/Approval/ApprovalCard.swift:93` | T05 | R1 | P1 WP1.3 | – |
| 12 | `Views/Composer/ComposerModel.swift:65` | T02 | R7 | P5 WP5.2 | – |
| 13 | `Views/Composer/ComposerModel.swift:264` | T02 | R10 | P3 WP3.8 | – |
| 14 | `Views/Composer/ComposerView.swift:238` | T02 | R7 | P5 WP5.2 | – |
| 15 | `Views/DocumentViewer/DocCitationParser.swift:10` | T09 | R9 | P7 WP7.5 | – |
| 16 | `Views/DocumentViewer/DocumentChatSession.swift:260` | T09 | R9 | P7 WP7.5 | – |
| 17 | `Views/DocumentViewer/DocumentViewerModal.swift:39` | T09 | R9 | P7 WP7.5 | – |
| 18 | `Views/History/TaskHistoryModels.swift:6` | T10 | R5 | P2 WP2.3 | – |
| 19 | `Views/History/TaskHistoryModels.swift:86` | T10 | R5 | P2 WP2.3 | – |
| 20 | `Views/History/TaskHistoryWindow.swift:8` | T10 | R5 | P2 WP2.3 | – |
| 21 | `Views/History/TaskHistoryWindow.swift:194` | T10 | R5 | P2 WP2.3 | – |
| 22 | `Views/Notes/NotesDrawerModel.swift:323` | T08 | R11 | P6 WP6.4 | – |
| 23 | `Views/Notes/NotesDrawerModel.swift:338` | T08 | R11 | P6 WP6.4 | – |
| 24 | `Views/Notes/NotesDrawerView.swift:231` | T08 | R11 | P6 WP6.4 | – |
| 25 | `Views/Onboarding/OnboardingModel.swift:81` | T12 | R10 | P3 WP3.8 | – |
| 26 | `Views/Onboarding/OnboardingModel.swift:124` | T12 | R5 | P2 WP2.3 | – |
| 27 | `Views/Onboarding/OnboardingModel.swift:143` | T12 | R10 | P3 WP3.8 | – |
| 28 | `Views/Onboarding/OnboardingModel.swift:273` | T12 | R5 | P2 WP2.3 | – |
| 29 | `Views/Onboarding/OnboardingView.swift:184` | T12 | R5 | P2 WP2.3 | – |
| 30 | `Views/Onboarding/OnboardingView.swift:204` | T12 | R10 | P3 WP3.8 | – |
| 31 | `Views/Palette/PaletteLiveCatalog.swift:18` | T03 | R7 | P5 WP5.3 | P3 WP3.8 drops its "/ R10" mention |
| 32 | `Views/Palette/PaletteLiveCatalog.swift:350` | T03 | R7 | P5 WP5.3 | – |
| 33 | `Views/Palette/PaletteLiveCatalog.swift:358` | T03 | R7 | P5 WP5.2 | – |
| 34 | `Views/Palette/PaletteLiveCatalog.swift:758` | T03 | R7 | P5 WP5.2 | – |
| 35 | `Views/PlanReview/PlanReviewModel.swift:137` | T04 | R4 | P5 WP5.4 | – |
| 36 | `Views/PlanReview/PlanReviewPanes.swift:38` | T04 | R4 | P5 WP5.6 | – |
| 37 | `Views/PlanReview/PlanReviewPanes.swift:222` | T04 | R4 | P5 WP5.6 | – |
| 38 | `Views/PlanReview/PlanReviewPanes.swift:457` | T04 | R4 | P5 WP5.6 | – |
| 39 | `Views/PlanReview/PlanReviewPanes.swift:475` | T04 | R4 | P5 WP5.6 | – |
| 40 | `Views/PlanReview/PlanReviewPlan.swift:271` | T04 | R4 | P5 WP5.4 | – |
| 41 | `Views/PlanReview/PlanReviewSheets.swift:120` | T04 | R5 | P2 WP2.5 | – |
| 42 | `Views/PlanReview/PlanReviewStyle.swift:158` | T04 | R4 | P5 WP5.6 | – |
| 43 | `Views/PlanReview/PlanReviewView.swift:360` | T04 | R4 | P5 WP5.7 | – |
| 44 | `Views/Receipt/ReceiptPresentation.swift:32` | T10 | R6 | P1 WP1.5 | – |
| 45 | `Views/Receipt/ReceiptPresentation.swift:547` | T10 | R6 | P1 WP1.5 | – |
| 46 | `Views/Settings/FoldersPane.swift:22` | T11 | R10 | P3 WP3.8 | – |
| 47 | `Views/Settings/PrivacySettingsPane.swift:207` | T11 | **R12** (marker names R5 and R12) | P6 WP6.10 | P2 WP2.3 makes the row read-only-live and narrows the marker to R12 |
| 48 | `Views/Settings/PrivacySettingsPane.swift:212` | T11 | R12 | P6 WP6.10 | – |
| 49 | `Views/Settings/SettingsWindowView.swift:28` | T11 | R3 | P4 WP4.7 | P3 WP3.8 drops its `folders.*` mention |
| 50 | `Views/Settings/ToolPermissionsModel.swift:109` | T11 | R2 | P4 WP4.5 | – |
| 51 | `Views/Settings/ToolPermissionsPane.swift:24` | T11 | R2 | P4 WP4.5 | – |
| 52 | `Views/Settings/WithoutAskingPane.swift:34` | T11 | R3 | P4 WP4.7 | – |
| 53 | `Views/Settings/WithoutAskingPane.swift:208` | T11 | R3 | P4 WP4.7 | – |
| 54 | `Views/Shell/TerminalCommandBlock.swift:308` | T06 | R7 | P5 WP5.1 | – |
| 55 | `Views/Shell/TerminalCommandBlock.swift:324` | T06 | R8 | P6 WP6.6 | – |
| 56 | `Views/Shell/TerminalPanelActions.swift:25` | T06 | R8 | P6 WP6.6 | – |
| 57 | `Views/Shell/TerminalPanelModel.swift:15` | T06 | R8 | P6 WP6.6 | – |
| 58 | `Views/Shell/TerminalPanelModel.swift:202` | T06 | R8 | P6 WP6.6 | – |
| 59 | `Views/Shell/TerminalPanelView.swift:516` | T06 | R10 | P3 WP3.8 | – |
| 60 | `Views/Timeline/TimelineModel.swift:456` | T02 | R7 | P5 WP5.2 | – |
| 61 | `Views/Timeline/TimelineNodeViews.swift:166` | T02 | R7 | P5 WP5.5 | – |
| 62 | `Views/Timeline/TimelineNodeViews.swift:958` | T13 | R5 | P2 WP2.3 | – |

Totals by phase: P1 3 · P2 10 · P3 11 · P4 9 · P5 17 · P6 9 · P7 3 = 62. P0 and P8 remove none.
R-item counts after each phase (STUBS.md): P1 → R1 0, R6 0 · P2 → R5 0 (R12 2) · P3 → R10 0 ·
P4 → R2 0, R3 0 · P5 → R4 0, R7 0 · P6 → R8 0, R11 0, R12 0 · P7 → R9 0.

---

## 2. Decisions and amendments → WPs

| Id | Implemented in |
|---|---|
| D-01 | P0 WP0.5 (port, `AssertedOwnerAuth`, T0 `tool.confirm`); call sites P3 WP3.6, P4 WP4.5 / 4.7, P5 WP5.7; P8 WP8.1–8.7 (signed mode, default in WP8.7) |
| D-02 | P1 WP1.1 (window), WP1.2 (deadline, `approval.resolved`), WP1.3 (app) |
| D-03 | P2 WP2.1 (`task_id`, X-6); P5 WP5.7 (`plan_ref` parent task); P6 WP6.5 (`shell_rerun` tasks) |
| D-04 | P2 WP2.2 (sealed receipts, purge), WP2.3 (wire, app); P6 WP6.7 (owner retention) |
| D-05 | P2 WP2.4 (engine), WP2.5 (wire, app); P3 WP3.3 (write roots per check); P7 WP7.3 (edited copies undoable) |
| D-06 | P6 WP6.1 (migration, library key), WP6.2 (`notes.list_all`, `keep_notes`) |
| D-07 | P0 WP0.1 (always-blocked set); P3 WP3.1–WP3.8 (provider, folder store, consumers, IPC, app) |
| D-08 | P4 WP4.1–WP4.5 (catalogue, gate, shell, CU, IPC); P6 WP6.5 (re-run through the gate); P7 WP7.3 (`edit_copy` → `files.change`) |
| D-09 | P0 WP0.2 (`SealedDocument`, purpose keys); stores in P2 WP2.2, P3 WP3.2, P4 WP4.1 / 4.6, P6 WP6.7, P8 WP8.2 |
| D-10 | P0 WP0.4 (helpers); P1 WP1.2; P2 WP2.1 (`TaskJournal.emit`); P3 WP3.6; P4 WP4.5 / 4.7; P5 WP5.1 / 5.4; P6 WP6.2 / 6.7; P7 WP7.2 / 7.3; P8 WP8.2 |
| D-11 | P0 WP0.6 (Swift feature set); each phase's Swift WP gates on its keys (`90-interfaces.md` §9) |
| D-12 | P5 WP5.4 (structured plans), WP5.6 (exclusion), WP5.7 (pre-approval, `plan_ref`) |
| D-13 | P5 WP5.1 (steps), WP5.2 (corrections), WP5.3 (pause), WP5.5 (plan-op totals) |
| D-14 | P6 WP6.5 (backend), WP6.6 (app); the gate sits in the plugin per P4 WP4.3 |
| D-15 | P4 WP4.6 (rules v2, migration, "always" via the port), WP4.7 (IPC, restore token) |
| D-16 | P1 WP1.4 (meter, `result.usage`), WP1.5 (app); P2 WP2.1 (task usage on `task.finished`) |
| D-17 | P6 WP6.7 (`privacy.*`), WP6.8 (`history.delete_all`), WP6.9 (`audit.status`), WP6.10 (app) |
| D-18 | P6 WP6.1 (columns, backfill), WP6.2 (wire), WP6.3 (model path), WP6.4 (app) |
| D-19 | P7 WP7.1 (matching, evidence), WP7.2 (doc mode, `doc_answer`, `result.doc`), WP7.5 (app) |
| D-20 | P7 WP7.3 (text copies), WP7.4 (PDF annotations), WP7.5 (app) |
| D-21 | P0 WP0.3 (X-9); extended by P2 WP2.3 / 2.5, P3 WP3.6, P4 WP4.5 / 4.7, P5 WP5.2 / 5.3 / 5.6 / 5.7, P6 WP6.2 / 6.5 / 6.7 / 6.8 / 6.9, P8 WP8.2; model surface additions P5 WP5.4 (`why`), P7 WP7.2 / 7.3 |
| D-22 | P0 conventions; P1 WP1.2; P2 WP2.4 / 2.5; P3 WP3.6; P4 WP4.2 / 4.5 / 4.6 / 4.7; P5 WP5.2 / 5.3 / 5.6 / 5.7; P6 WP6.1 / 6.2 / 6.5 / 6.7 / 6.8; P7 WP7.3; P8 WP8.2 / 8.3 |
| D-23 | P0 WP0.3 (doc and doc test); every WP that changes the wire |
| D-24 | P0 WP0.4 (backend reasons), WP0.6 (Swift `IPCRequestError.refused`) |
| A-1 | P1 WP1.1 (one window for `request_permission` and the CU task approval, no wire change) |
| A-2 | P0 WP0.1 (install root and `.env` in the set, P0-D15) |
| A-3 | P0 WP0.1 (`liftable` / `lifted` mechanism; cloud drives stay blocked); P3 WP3.1 (`cloud_drive_root`, snapshot lift), WP3.2 (store builds `lifted`), WP3.6 (`folders.add` recognises the two shapes), WP3.8 (picker) |
| A-4 | P0 WP0.1b (review C1: blocked arguments, globs, directory changes and recursive entries are one-time sensitive reads); P4 WP4.3 swaps in P3's snapshot (P4-D22) |
| A-5 | P3 WP3.1 / 3.2 (`withheld`, five-field `RootsSnapshot`) |
| A-6 | P3 WP3.2 (store commit for narrowing), WP3.6 (P3-D25); P4 WP4.5 (levels), WP4.6 (rule store), WP4.7 (rules IPC) (P4-D21) |
| A-7 | P2 WP2.4 (folder fingerprint, `interrupted`, `cap`) |
| A-8 | P0 WP0.3 (`prompt.pause` / `prompt.resume` in `UI_ONLY_METHODS`); P5 WP5.3 |
| A-9 | P1 WP1.2 (`via` vocabulary); P5 WP5.4 (`requires_owner_auth` on high-risk apply cards), WP5.6 (full exclusion set), WP5.7 (`via: plan_review`) |
| A-10 | P0 WP0.2 (`notes-library` purpose key); P6 WP6.1 (`keep_notes`, library key), WP6.2 (wire), WP6.5 (`shell.rerun {run_id, session_id}`, `shell.history` params) |
| A-11 | P4 WP4.7 (restore needs owner auth, connection-bound token); P8 WP8.4 / 8.6 (signed) |
| A-12 | P0 WP0.5 (`OwnerAuthClaim` with `connection_id`, `mode`); P8 WP8.2 (nonces bound to it) |
| A-13 | This consistency pass: every spec uses the owning phase's names (`90-interfaces.md`) |
| A-34 | P0 WP0.1 (administrator scope disclosure; exact-command approval and native exception tests); P8 signs the same high-risk card |

---

## 3. Threats (00 §6) → tests

| Threat | Test file::test (owning WP) |
|---|---|
| The model loosens its own permissions | `tests/regression/test_ui_only_methods_unreachable.py::test_validator_rejects_ui_only_names`, `::test_no_model_function_declaration_is_ui_only` (P0 WP0.3; extended per phase); `tests/regression/test_policy_never_blocks_execution.py::test_request_permission_grant_never_satisfies_gate` (P4 WP4.2) |
| A local process forges owner approval | `tests/unit/test_owner_auth_signed.py::test_signed_mode_refuses_asserted_boolean`, `::test_nonce_is_single_use`, `::test_nonce_bound_to_connection`, `::test_expired_nonce_refused_with_expired`, `::test_signature_binds_exact_params` (P8 WP8.2); `tests/unit/test_cu_owner_auth_signed.py::test_owner_auth_guard_requires_signature` (P8 WP8.4); asserted-mode baseline `tests/unit/test_owner_auth_port.py::test_only_literal_true_verifies` (P0 WP0.5) |
| Path escape via folder changes or symlinks | `tests/regression/test_always_blocked.py::test_symlink_dir_into_blocked_refused`, `::test_dotdot_escape_refused`, `::test_install_root_and_env_refused` (P0 WP0.1); `tests/regression/test_readonly_roots.py::test_symlink_into_readonly_write_refused` (P3 WP3.3); `tests/unit/test_roots_provider_propagation.py::test_removed_folder_refuses_next_read_without_restart` (P3 WP3.3); `tests/regression/test_no_captured_roots.py::test_guard_catches_planted_captures` (P3 WP3.5); `tests/unit/test_folders_ipc.py::test_other_library_paths_still_refused` (P3 WP3.6, A-3) |
| A stale undo clobbers newer data (24 h) | `tests/regression/test_undo_sandbox.py::test_occupied_original_is_never_overwritten`, `::test_parent_swapped_for_symlink_after_check_is_refused`; `tests/regression/test_undo_fingerprint.py::test_edited_file_is_changed` (P2 WP2.4); `tests/regression/test_readonly_roots.py::test_files_undo_into_readonly_refused` (P3 WP3.3) |
| Receipt or summary spoofing by the model | `tests/regression/test_receipt_no_model_text.py::test_model_reply_never_changes_counts`, `::test_note_title_never_reaches_sentence_fields` (P2 WP2.2) |
| A plan is changed between review and apply | `tests/unit/test_plan_preapproval.py::test_other_digest_gets_card`, `::test_single_use` (P5 WP5.7); `tests/unit/test_files_plan_update.py::test_root_fingerprints_kept`, `::test_cannot_add_or_retarget` (P5 WP5.6) |
| Re-run bypasses review | `tests/regression/test_shell_rerun_forces_card.py::test_rerun_never_card_free`, `::test_rerun_allow_store_hit_still_cards` (P6 WP6.5); `tests/unit/test_shell_policy.py::test_gate_is_in_run_path_without_orchestrator` (P4 WP4.3) |
| Rule restore used as a covert "add rule" | `tests/unit/test_rules_restore.py::test_restore_reinstates_exact_record_only`, `::test_restore_rejects_rule_fields`, `::test_token_single_use`, `::test_other_connection_refused`, `::test_restore_needs_owner_auth` (P4 WP4.7); `tests/regression/test_rules_no_ui_add.py::test_no_method_adds_or_widens` (P4 WP4.7) |
| Audit tampering or leakage | `tests/unit/test_audit_redesign_records.py::test_files_undo_records_have_no_paths` (P2 WP2.4 creates the file), `::test_p4_records_have_no_command_text` (P4 WP4.6), `::test_prompt_steer_record_has_no_text` (P5 WP5.2), `::test_phase5_records_before_reply` (P5 WP5.7), `::test_p6_records_have_no_text` (P6); `tests/unit/test_approval_deadline.py::test_audit_record_written_before_event_and_without_text` (P1 WP1.2); `tests/unit/test_owner_auth_signed.py::test_audit_never_contains_signature_key_or_nonce` (P8 WP8.2); `tests/regression/test_delete_history_keeps_audit.py::test_chain_verifies_after_and_entries_grow` (P6 WP6.8) |
| Document citations fabricated | `tests/unit/test_doc_citations_verify.py::test_fabricated_quote_dropped` (P7 WP7.1) |
| Damaged or tampered stores | `tests/unit/test_sealed_file.py::test_invalid_ciphertext_is_damaged[tampered_byte]` (P0 WP0.2); `tests/unit/test_receipt_store.py::test_tampered_task_file_is_unreadable_not_crash` (P2 WP2.2); `tests/unit/test_folder_store.py::test_tampered_store_is_damaged_and_grants_nothing` (P3 WP3.2); `tests/unit/test_permission_store.py::test_damaged_store_is_safe_mode` (P4 WP4.1); `tests/unit/test_rule_store.py::test_damaged_v2_is_moved_aside_and_store_restarts_empty` (P4 WP4.6); `tests/unit/test_privacy_store.py::test_tampered_ciphertext_is_damaged` (P6 WP6.7); `tests/unit/test_owner_key_store.py::test_tampered_record_is_damaged` (P8 WP8.2) |
| Sealed-store shared parents, symlink swaps and failed writes (M7/M9) | `tests/unit/test_sealed_file.py` shared-home/root refusal, parent-swap, precommit/crash/close failure, exclusive-temp collision and concurrent-writer tests; `tests/unit/test_blocked_paths_composition.py::test_dedicated_sealed_store_folders_are_blocked_under_shared_parent` (P0 WP0.2) |

Added by the amendments (not rows of 00 §6, listed for completeness): A-6 narrowing
(`tests/unit/test_folders_ipc.py::test_narrowing_write_failure_applies_in_memory_and_next_start_is_damaged`,
P3 WP3.6; `tests/unit/test_permissions_ipc.py::test_tighten_save_failure_applies_and_next_start_is_safe_mode`,
P4 WP4.5); A-4 shell reads (`tests/unit/test_shell_classifier.py::test_blocked_path_argument_is_sensitive_read`,
P4 WP4.3).

---

## 4. UI-only methods → the X-9 constant

`tests/regression/test_ui_only_methods_unreachable.py` `UI_ONLY_METHODS` (P0 WP0.3) and
`docs/redesign-protocol.md` §6 list exactly these entries, in this order (`.*` = the family):

| Entry | Covers | Added |
|---|---|---|
| `permissions.*` | `permissions.list`, `.set`, `.reset` | P0 WP0.3 (D-21) |
| `rules.*` | `rules.list`, `.update`, `.remove`, `.restore` | P0 WP0.3 |
| `folders.*` | `folders.list`, `.add`, `.set_mode`, `.remove` | P0 WP0.3 |
| `task.*` | `task.list`, `.receipt` | P0 WP0.3 |
| `files.undo` | – | P0 WP0.3 |
| `files.plan_update` | – | P0 WP0.3 |
| `plan.approve` | – | P0 WP0.3 |
| `prompt.steer` | – | P0 WP0.3 |
| `prompt.pause`, `prompt.resume` | – | P0 WP0.3 (A-8) |
| `shell.rerun`, `shell.history` | – | P0 WP0.3 |
| `privacy.*` | `privacy.get`, `.set` | P0 WP0.3 |
| `history.*` | `history.delete_all` | P0 WP0.3 |
| `audit.status` | – | P0 WP0.3 |
| `owner_auth.*` | `owner_auth.status`, `.challenge`, `.register` | P0 WP0.3 |
| `tool.confirm`, `shell.allow_list`, `shell.allow_remove` | existing app-only methods | P0 WP0.3 |
| `notes.list_all`, `notes.reorder` | – | P6 WP6.2 appends |

Each owning WP adds a `test_<phase>_methods_unreachable` case (P2 WP2.3 / 2.5, P3 WP3.6, P4 WP4.5 /
4.7, P5 WP5.2 / 5.3 / 5.6 / 5.7, P6 WP6.2 / 6.5 / 6.7 / 6.8 / 6.9, P8 WP8.2). The prompt params
`plan_ref` (P5 WP5.7) and `doc_context` (P7 WP7.2) are proven absent from every schema the same
way; P7's `test_doc_model_surface_is_exactly_edit_copy_and_doc_answer` proves the only new
model-facing names are `files edit_copy` and `doc_answer` (D-21).

---

## 5. Phase dependencies and WP order

### 5.1 Phase graph

```text
P0 ─┬─ P1 ─┬─ P2 ─┬─ P3 ─┬─ P4 ─┬─ P6 (terminal track: WP6.5, WP6.6)
    │      │      │      │      └─ P8 (WP8.2 on; WP8.6 also needs P3 WP3.8 and P5 WP5.7)
    │      │      │      └─ P7 (WP7.1 on P3 WP3.3; WP7.3 also on P2 WP2.4 and P4 WP4.2)
    │      │      ├─ P5 (WP5.1 and WP5.4 on P2 WP2.1; WP5.7 on P1 WP1.2)
    │      │      └─ P6 (notes track WP6.1–6.4 and privacy track WP6.7–6.10 on P2)
    │      └─ (P1 WP1.2 and WP1.4 precede P2 WP2.1: the outcome sink, the approval-event
    │         branch and the usage meter are P2's hand-offs)
    └─ P8 WP8.1 (canonical vectors, independent)
```

### 5.2 Hard WP edges that cross phases

| WP | Needs |
|---|---|
| P1 WP1.2 | P0 WP0.4 (`send_task_event`, `is_request_cancelled`), WP0.5 (`Clock`), WP0.3 (doc) |
| P1 WP1.3, WP1.5 | P0 WP0.4 (`advertise_feature`) |
| P2 WP2.1 | P0 WP0.4, WP0.5; P1 WP1.2 (outcome sink, approval emit), WP1.4 (usage meter) |
| P2 WP2.2 | P0 WP0.2 (sealed file, purpose keys) |
| P2 WP2.3 | P0 WP0.3, WP0.6 (Swift features) |
| P2 WP2.4 | P0 WP0.1 (blocked set) |
| P3 WP3.1 | P0 WP0.1 (`BlockedSet`, `liftable`), WP0.4 / 0.5 |
| P3 WP3.3 | P2 WP2.4 (undo engine to rewire) |
| P3 WP3.6 | P0 WP0.5 (owner auth) |
| P4 WP4.1 | P0 WP0.2, WP0.5 |
| P4 WP4.2 | P1 WP1.2, P2 WP2.1 |
| P4 WP4.3 | P3 WP3.4 (per-run snapshot for A-4) |
| P4 WP4.6 | P1 WP1.2 (`ApprovalOutcome.rule_id`) |
| P4 WP4.7 | P2 WP2.2 (`TaskJournal.task_title`) |
| P5 WP5.1 | P2 WP2.1 (`next_step`, `TaskContext.events`) |
| P5 WP5.7 | P1 WP1.2, P2 WP2.2 (receipt row via the sink) |
| P6 WP6.4 | P2 WP2.3 (receipt window, `WireID`) |
| P6 WP6.5 | P2 WP2.2 (`find_command`, `list_commands`, `CommandEntry` fields), P3 WP3.4, P4 WP4.3 |
| P6 WP6.7 / 6.8 | P2 WP2.2 (`purge`, `suspended`, `count_receipts`, `delete_all`) |
| P7 WP7.1 | P3 WP3.3 (`normalize_user_path(access=…)`) |
| P7 WP7.2 | P2 WP2.1 (`TaskContext.events`), P1 WP1.4 (`_final_result`) |
| P7 WP7.3 | P2 WP2.4 (`record_direct("edit_copy")`, tokens), P4 WP4.2 (catalogue row) |
| P8 WP8.2 | P0 WP0.5 (claim, port), P4 WP4.5 / 4.7 (call sites to cover) |
| P8 WP8.4 | P3 WP3.6, P4 WP4.7, P5 WP5.7 (handlers registered, so coverage is enforced) |
| P8 WP8.6 | P8 WP8.5, WP8.4; the Swift builders of P3 WP3.8, P4 WP4.5 / 4.7, P5 WP5.7 |

### 5.3 Recommended merge order

One reviewable WP at a time, in this order (items on one line may run in parallel):

1. **P0 WP0.1 + WP0.1b** (the first security pair, per review C1; both verified before other WPs).
2. P0 WP0.2 · WP0.3 · WP0.6 → WP0.4 → WP0.5.
3. P1 WP1.1 → WP1.2 → WP1.3; WP1.4 → WP1.5. P8 WP8.1 may land here.
4. P2 WP2.1 → WP2.2 → WP2.3 ∥ WP2.4 → WP2.5.
5. P3 WP3.7 (Swift, any time from here) · WP3.1 → WP3.2 → WP3.3 → WP3.4 → WP3.5 → WP3.6 → WP3.8.
   In parallel after P2: P5 WP5.1 → 5.2 → 5.3 and WP5.4 → 5.6 → 5.7, then WP5.5; P6 notes track
   WP6.1 → 6.2 → 6.3 → 6.4 and privacy track WP6.7 → 6.8, WP6.9, then WP6.10.
6. P4 WP4.1 → WP4.2 → (WP4.3 after P3 WP3.4) ∥ WP4.4 → WP4.5; WP4.6 → WP4.7.
7. P6 WP6.5 → WP6.6 (after P4 WP4.3). P7 WP7.1 → 7.2, 7.3 → 7.4, then 7.5.
8. P8 WP8.2 → (WP8.3 ∥ WP8.4) → WP8.5 → WP8.6 → **WP8.7 last** (only after WP8.6 ships in the
   released app).

### 5.4 Critical path

The longest chain of hard edges, which sets the earliest finish:

```text
P0 WP0.3 → WP0.4 → WP0.5 → P1 WP1.1 → WP1.2 → P2 WP2.1 → WP2.2 → WP2.4
  → P3 WP3.1 → WP3.2 → WP3.3 → WP3.4 → P4 WP4.3 → WP4.5 → P8 WP8.2 → WP8.4 → WP8.6 → WP8.7
```

P3 WP3.5 → WP3.6 → WP3.8 and P5 WP5.4 → 5.6 → 5.7 run beside it and must finish before P8
WP8.4 / WP8.6. Everything else (P1 usage, P5 steps, P6, P7) is off the critical path.
