# ADR-0006: Embedding index generations; lexical retrieval always works

Status: accepted (2026-10-27)

## Context
`semantic_index.embedding_model` defaults to `text-embedding-004` (shut down 2026-01-14). The service
uses `gemini-embedding-001` at 768 dims (truncated from 3,072; Google says truncated 001 outputs need
manual normalization). Mismatched rows are re-embedded one at a time on the prompt path; embedding calls
report no usage and skip the spend guard; retrieval fails closed when embeddings are down.

## Decision
- `embedding_generations(generation_id, provider, model, dims, normalized, task_mode, state, created,
  promoted, evaluation)`; every vector row names its generation. Ranking compares only vectors of the
  active generation and the query's; anything else is lexical-only for that row.
- Legacy rows: generation `legacy:<label>`; never mixed. A bounded, resumable, costed rebuild pass
  re-embeds them from their content (content hash unchanged → never re-embedded twice).
- A replacement generation (for example `gemini-embedding-2`) is promoted only after an offline
  evaluation over the owner's own records passes (recall of known lexical anchors and no scope leaks).
- Lexical retrieval (token overlap + exact identifiers) ranks every candidate even with no embeddings.
- Embedding calls report usage (`operation=embedding`, estimated from characters when the API returns
  no counts) and pass the spend guard.

## Status check (2026-10-27, deprecations page updated 2026-10-22)
- `text-embedding-004`: shut down 2026-01-14. Rows still labelled with it are re-embedded with the
  current model before any comparison (existing behaviour in `_retrieve_semantic_hits`), so vectors
  are never mixed.
- `gemini-embedding-001` (what the app uses): earliest shutdown 2028-05-14; replacement
  `gemini-embedding-2`. Not urgent.
- Built (2026-10-27, Session 7):
  - generation tracking by each index row's `embedding_model` label (today's generation keeps
    the label rows already carry, so nothing is re-embedded just for the change);
  - a row from another generation is lexical-only on the prompt path, never re-embedded there
    (it used to be one blocking call per row) and never compared with today's vectors;
  - a bounded, resumable background pass (`memory/generations.py`, 32 rows per 20 s while
    there's work, 5 min otherwise) re-embeds them, once; a secret-looking memory is never sent
    again (its row becomes lexical-only);
  - lexical recall (`retriever.rank_lexical`) when embeddings are down or the query embedding
    is slow, after the same scope, memory-mode and governance filters;
  - every embedding request is held under the daily limit and reports its usage (about four
    characters a token), and a failed one is possibly charged. `gemini-embedding-001` is no longer
    on Google's pricing page (checked 2026-10-27), so the catalog prices it as an unknown
    embedding model, at the family's highest rate in force ($0.20 per million, `gemini-embedding-2`'s),
    marked estimated.
- The promotion gate (`core/knowledge/embedding_eval.py`): each of the owner's records gets a
  lexical anchor query (its rarest words). Both generations rank the anchors among what the
  production pre-ranking filter offers, and every result is re-checked against the read rule.
  The gate passes only with at least 20 anchors, recall@k no worse than today's beyond 2 points,
  and zero leaks.
- Waits for the owner: *running* it (it costs embedding calls over his records) and then
  switching the model. Nothing promotes a generation without a passing evaluation.
