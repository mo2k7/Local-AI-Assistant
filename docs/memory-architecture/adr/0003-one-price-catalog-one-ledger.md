# ADR-0003: One PriceCatalog, one UsageLedger (two views)

Status: accepted (2026-10-27; agreed with Sessions 3 and 6)

## Decision
- `core/accounting/price_catalog.py` is the only place rates live: Decimal USD per million tokens,
  rows keyed by provider, model prefix, endpoint and service tier, with effective-from/until dates,
  context-length tiers, cached-input, cache-write and cache-storage (per M tokens per hour) prices,
  source URL and verification date. Old versions stay, so an old call reprices identically.
- `core/mission/pricing.call_cost(ModelCallUsage) -> CallCost(usd: float, estimated)` keeps its
  signature and becomes a facade (Session 1's run cost, Session 3's cap, Session 6's ledger call it).
  Unknown models still bill every input token at the highest full input rate and every output token at
  the highest output rate in force, marked estimated (Session 3's cap condition).
- The UsageLedger is Session 6's aggregate ledger (`usage.json`, day/model/chat) **plus** a per-call
  journal (`usage_calls` in `arch.db`), fed by the same `report_model_usage` event and idempotent on
  `call_id`. Normalized disjoint quantities: ordinary input = prompt − cached; cache read = cached;
  output = candidates + thoughts (thoughts kept as a reported subset, never added twice); tool-use
  prompt tokens billed as input. Missing counts make the entry `unknown` (never zero) or `estimate`.
- Money on the wire stays float (`cost_usd`, `spent_usd`), rounded from Decimal at the edge.

## Consequences
Every consumer agrees by construction; a reconciliation test pins it for fixture days.
