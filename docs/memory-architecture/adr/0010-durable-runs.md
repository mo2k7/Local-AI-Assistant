# ADR-0010: Durable runs extend Session 1's RunControl; restart never re-grants access

Status: accepted (2026-10-27; additive hook agreed with Session 1)

- Each `RunControl` checkpoint commits an L2 `TaskCheckpoint` (CAS on `state_version`), with the
  native history in L4. Effects are recorded as intents before dispatch and as receipts after.
- At startup, runs that were working come back as Stopped, reason "The app closed while this agent was
  working", resumable with their exact history. A tool call without a recorded response is
  INDETERMINATE: resume shows it to the model as "outcome unknown, check before repeating"; it is
  never re-executed automatically.
- Persisted state never carries access: Full Access, one-time host tickets, approvals and grants reset
  as they do today; a resumed run asks again.
