# Memory architecture protocol (backend ↔ Mac app)

Session 7. JSON-RPC 2.0 over the existing WebSocket. Every method here is UI-only
([redesign-protocol.md](../redesign-protocol.md) §6): no schema, no model tool, no device route.
Replies are `result` messages whose `result.content` is a JSON string. Errors carry
`data.reason` (`invalid_params`, `not_found`, `store_unavailable`).

## 1. `context.manifest`

What one prompt's context held for the model, and why (spec §8). Counts, labels and digests
only: the context text itself is never stored in the manifest.

| Param | Type | Meaning |
|---|---|---|
| `request_id` | string | The prompt's request id (1–160 characters). |

Reply:

```json
{"request_id": "…", "manifest": {
  "policy_version": "ctx-1", "token_estimate": 18234, "token_uncertainty": 4558,
  "coverage": "complete", "items": 31, "verbatim_items": 4,
  "by_reason": {"mandatory_instruction": 2, "active_dependency": 1, "optional": 28},
  "omitted": [{"label": "session_summary", "why": "duplicate_of_recent_turns"}],
  "evidence_gaps": [], "cache_prefix_id": "sha256:…", "scope": "general"}}
```

- `coverage` is `partial` when direct evidence didn't fit or a source was unavailable
  (`evidence_gaps` says which), never because optional context was left out.
- The newest 500 manifests are kept, in the always-blocked memory root (`arch.db`, encrypted).

## 2. `arch.flags` and `arch.flags_set`

The independent optimization switches (spec §25). Reply to both: `{"flags": [{"name", "label",
"why", "enabled", "default", "set", "forced_off", "stopped_reason"}]}`.

`arch.flags_set {name, enabled}` stores the choice (encrypted, in `arch.db`). Turning an
optimization on or off never changes a permission, so it needs no owner authentication.
`forced_off` means the launch environment turned it off (`AI_AGENT_ARCH_DISABLE`);
`stopped_reason` means it failed in this session and fell back to plain work with the same model
and effort. Names: `structured_context`, `provider_caching`, `adaptive_compaction`,
`semantic_reuse`, `procedures`, `incremental_recompute`, `prefix_scheduling`,
`artifact_capture`, `durable_runs`.
