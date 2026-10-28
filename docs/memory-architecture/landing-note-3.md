# Session 7 landing note 3: helpers' usage, embedding generations, receipts seam

Branch `feat/memory-arch-helpers`. Verified offline only: no live or paid call, no app launch.

| Item | What | Flag (default) | Tests |
|---|---|---|---|
| Integrator item 1 (owner-visible) | **A chat's total includes its helpers' spend.** Delegated agents (Session 3) run in their own threads. The ledger now resolves each helper thread's lead once, using `RunManager.lead_session_of` (plain reads, safe from a model-call thread), and adds `helpers` and `helper_count` to `usage.chat` and to the lead's `usage.changed`. A helper's call also notifies the lead with `request_id: ""`, which moves the lead's header but never the meter under its reply. `chat` keeps its meaning, so an older app is unchanged. After a restart, the lead finds its helpers in the run records. The header shows the whole cost and "with N helpers", with the split in its tooltip. | n/a | `test_helpers_usage_rollup` (7), wiring, `HelpersUsageTests` (4) |
| ADR-0006 (spec 2.3, 8.10) | **Embedding generations.** A row from another generation is lexical-only on the prompt path, never re-embedded there (that used to be one blocking call per row). A bounded, resumable background pass re-embeds stale rows once, and only rows recall could use: never a forgotten, replaced or secret-looking memory, or one from a chat whose memory is off. If governance can't be read, nothing is sent. Recall falls back to lexical ranking when embeddings are down or slow. | n/a | `test_embedding_generations` (7) |
| CLAUDE.md "the cap counts every model call" | **Embedding calls are counted.** Every embedding request is held under the daily limit and reports its usage (about four characters a token); a failed one is possibly charged. Drafts (Session 6) are held, and their caller still reports them, so they are never counted twice. | n/a | `test_embedding_accounting` (5) |
| ADR-0006 promotion gate | The offline evaluation a new generation must pass: anchor recall@k against today's, zero scope leaks (a broken pre-ranking filter shows up as leaks), at least 20 of the owner's records. Pure code with injected embedders. | n/a | `test_embedding_eval` (5) |
| Spec §23H | **An explicit request to hear it again is honored.** Discourse state no longer says "already explained" when the new message asks for repetition ("again", "repeat", "remind me", "once more"); it says to give it in full. | `discourse_state` (on) | `test_discourse_state` (+1) |
| Session 1's receipts | `request_usage_wire` / `UsageJournal.request_usage(request_id, session_id=)`: one prompt's honest split (measured, estimated, unpriced, possibly charged, per model) for the receipt's Usage tab. | n/a | `test_run_usage_rpc` (+1) |

Edits to other sessions' code (all additive):
- Session 6: `usage_ledger.py`, `UsageModels.swift`, `UsageViews.swift` and `usage-protocol.md` §2.2 and §3; `AppState.refreshChatUsage` reads `chatUsage`.
- Session 1: `run_manager.py` (`lead_session_of`, `helper_sessions_of`).
- Session 4 (memory): `embeddings.py` gets one held and reported request path; `store.stale_semantic_ids`;
  `_retrieve_semantic_hits` gets lexical-only stale rows and the lexical fallback;
  `test_conversation_first_memory`'s reindex test now expects the background pass to re-index.

Not in this landing:
- *Running* the promotion evaluation for `gemini-embedding-2`, and the switch itself. Both cost embedding calls over the owner's records, so they wait for him.
- `gemini-embedding-001` is no longer on Google's pricing page (checked 2026-10-27), so it is priced as an unknown embedding model, at the family's highest rate ($0.20 per million), marked estimated.

Check scope: everything (ui/, Python, protocol docs).
