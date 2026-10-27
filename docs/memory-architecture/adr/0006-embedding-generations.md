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
