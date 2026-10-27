# ADR-0011: Live benchmarks are blocked until a budget is authorized

Status: accepted (2026-10-27)

Spec §24 requires credentials and an explicitly authorized benchmark budget for live runs. None is
authorized (owner, via the integrator). The benchmark runner supports `--live --budget-usd N` and
refuses without both; offline replay (deterministic fake model with recorded usage envelopes) runs in
CI. Reports label replay numbers as replay, never as live quality evidence.
