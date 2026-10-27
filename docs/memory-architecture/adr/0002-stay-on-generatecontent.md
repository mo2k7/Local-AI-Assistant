# ADR-0002: Stay on GenerateContent; preserve native continuation exactly

Status: accepted (2026-10-27)

## Context
The app calls Gemini through google-genai 1.62.0 `models.generate_content[_stream]`. Google now calls
GenerateContent "legacy" but "fully supported"; the Interactions API (GA June 2026) keeps server-side
state (`previous_interaction_id`), stores interactions 55 days by default on the paid tier and offers
no compaction. Spec §7 forbids migrating to a managed service merely to obtain compaction, and the
owner's privacy ruling allows provider retention but not unrelated provider migrations (§2).

## Decision
- Keep GenerateContent. The capability registry records it as the endpoint, with the page dates.
- Native continuation = the complete `types.Content` list, including `thought_signature` bytes and
  function-call parts, exactly as the SDK returned them. The codec serializes with the SDK's own
  pydantic JSON (`model_dump(mode="json", exclude_none=True)`) and validates a byte-exact round trip
  of every signature before a checkpoint commits. It never decodes, rewrites or shows a signature.
- A stored continuation is stamped with provider, model and SDK major version. Resuming on another
  provider or model starts a new continuation from text-level state (prompts, checkpoints, evidence),
  never passing the old opaque objects.
- The documented dummy strings that skip signature validation are never produced; a test scans the
  code base for them.
- The Interactions API's `store`/retention controls are recorded as capabilities "not used".

## Consequences
Long runs keep their native history across restart. Compaction must work at the structural level of
GenerateContent history (ADR-0005).
