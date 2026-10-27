"""Usage normalization and the per-call journal (spec §18, §23G/§23I)."""

from __future__ import annotations

import asyncio
import threading
from decimal import Decimal
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.accounting import (
    BilledOperation, CallOutcome, Charged, UsageStatus, billed_operation, current_operation,
)
from agent_host.contracts.types.usage import ModelCallUsage
from agent_host.core.accounting.normalize import gemini_quantities, quantities_from_call
from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
from agent_host.core.accounting.usage_journal import UsageJournal

DAY_MS = 1_793_000_000_000  # 2026-10-27 local in the fixture clock below


def test_gemini_envelope_becomes_disjoint_quantities():
    quantities, reasons, raw = gemini_quantities({
        "prompt_token_count": 1000, "cached_content_token_count": 600,
        "candidates_token_count": 100, "thoughts_token_count": 50,
        "tool_use_prompt_token_count": 20, "total_token_count": 1170})
    assert (quantities.ordinary_input, quantities.cache_read, quantities.output,
            quantities.reasoning_subset, quantities.tool_use_input,
            quantities.prompt_total) == (400, 600, 150, 50, 20, 1000)
    assert reasons == ()
    assert raw == {"prompt_token_count": 1000, "cached_content_token_count": 600,
                   "candidates_token_count": 100, "thoughts_token_count": 50,
                   "tool_use_prompt_token_count": 20, "total_token_count": 1170}


def test_fields_are_not_assumed_exclusive_a_total_mismatch_is_flagged():
    _, reasons, _ = gemini_quantities({"prompt_token_count": 10, "candidates_token_count": 5,
                                       "total_token_count": 99})
    assert reasons == ("total_mismatch",)


def test_impossible_cached_counts_are_dropped_and_flagged():
    quantities, reasons, _ = gemini_quantities({"prompt_token_count": 100,
                                                "cached_content_token_count": 500,
                                                "candidates_token_count": 1})
    assert quantities.cache_read == 0 and quantities.ordinary_input == 100
    assert "suspect_cached_count" in reasons


@pytest.mark.parametrize("value", [-1, True, "5", 2.5])
def test_non_integer_counts_are_unknown(value):
    quantities, _, raw = gemini_quantities({"prompt_token_count": value,
                                            "candidates_token_count": 3})
    assert quantities.ordinary_input is None and "prompt_token_count" not in raw


def test_missing_candidates_leave_output_unknown_and_no_thoughts_means_none():
    quantities, _, _ = gemini_quantities({"prompt_token_count": 10, "thoughts_token_count": 4})
    assert quantities.output is None and quantities.reasoning_subset == 4
    plain, _, _ = gemini_quantities({"prompt_token_count": 10, "candidates_token_count": 4})
    assert plain.output == 4 and plain.reasoning_subset is None


def test_model_call_usage_maps_to_the_same_quantities():
    call = ModelCallUsage("gemini-2.5-flash", prompt_tokens=200, candidates_tokens=10,
                          thoughts_tokens=5)
    quantities, reasons = quantities_from_call(call)
    assert (quantities.ordinary_input, quantities.output, quantities.reasoning_subset) == \
        (200, 15, 5)
    assert reasons == ()


def test_billed_operation_context_is_scoped():
    assert current_operation() is None
    with billed_operation(BilledOperation.COMPACTION):
        assert current_operation() == BilledOperation.COMPACTION
        with billed_operation(BilledOperation.VALIDATION):
            assert current_operation() == BilledOperation.VALIDATION
        assert current_operation() == BilledOperation.COMPACTION
    assert current_operation() is None


@pytest.fixture
def journal(tmp_path: Path) -> UsageJournal:
    store = ArchStore(tmp_path / "mem", key=b"k" * 32)
    return UsageJournal(store, DEFAULT_CATALOG, clock_ms=lambda: DAY_MS,
                        local_day=lambda _ms: "2026-10-27",
                        attribution=lambda: ("s1", "req-1"))


def _call(model: str = "gemini-2.5-flash", **extra: object) -> ModelCallUsage:
    call = ModelCallUsage(model, prompt_tokens=1_000_000, candidates_tokens=1_000_000,
                          thoughts_tokens=0)
    return SimpleNamespace(**{**call.__dict__, **extra})  # type: ignore[return-value]


def test_observed_calls_are_priced_and_flushed_once(journal: UsageJournal):
    journal.observe(_call(call_id="c1"))
    journal.observe(_call(call_id="c1"))           # a duplicate usage event
    assert asyncio.run(journal.flush()) == 1
    [entry] = journal.entries(local_day="2026-10-27")
    assert entry.cost.total == Decimal("2.80") and entry.status == UsageStatus.ACTUAL
    assert entry.session_id == "s1" and entry.request_id == "req-1"
    assert entry.operation == BilledOperation.CHAT and entry.outcome == CallOutcome.COMPLETED


def test_run_prompts_are_attributed_to_their_run(tmp_path: Path):
    store = ArchStore(tmp_path / "mem", key=b"k" * 32)
    run_id = "run-" + "f" * 32
    journal = UsageJournal(store, DEFAULT_CATALOG, clock_ms=lambda: DAY_MS,
                           local_day=lambda _ms: "2026-10-27",
                           attribution=lambda: ("s9", f"{run_id}.2"))
    journal.observe(_call(call_id="c9"))
    asyncio.run(journal.flush())
    [entry] = journal.entries(run_id=run_id)
    assert entry.operation == BilledOperation.RUN_STEP and entry.request_id == f"{run_id}.2"


def test_maintenance_operations_are_billed_like_any_other(journal: UsageJournal):
    with billed_operation(BilledOperation.EMBEDDING):
        journal.observe(_call(model="gemini-embedding-2", call_id="e1"))
    asyncio.run(journal.flush())
    [entry] = journal.entries(local_day="2026-10-27")
    assert entry.operation == BilledOperation.EMBEDDING
    assert entry.cost.total == Decimal("0.20")


def test_a_lost_response_is_recorded_as_possibly_charged_not_free(journal: UsageJournal):
    journal.record_attempt(call_id="lost-1", model="gemini-2.5-flash",
                           outcome=CallOutcome.INDETERMINATE, estimated_input_tokens=4_000)
    journal.record_attempt(call_id="fail-1", model="gemini-2.5-flash",
                           outcome=CallOutcome.FAILED, estimated_input_tokens=None)
    asyncio.run(journal.flush())
    by_id = {entry.call_id: entry for entry in journal.entries(local_day="2026-10-27")}
    lost, failed = by_id["lost-1"], by_id["fail-1"]
    assert lost.charged == Charged.POSSIBLE and lost.status == UsageStatus.ESTIMATE
    assert lost.cost.total == Decimal("0.0012")          # 4k input at $0.30/M, output unknown
    assert failed.status == UsageStatus.UNKNOWN and failed.charged == Charged.POSSIBLE
    summary = journal.summary(local_day="2026-10-27")
    assert summary.unknown_calls == 1 and summary.estimate_usd == Decimal("0.0012")


def test_a_late_actual_count_reconciles_an_unknown_attempt(journal: UsageJournal):
    journal.record_attempt(call_id="c5", model="gemini-2.5-flash",
                           outcome=CallOutcome.INDETERMINATE, estimated_input_tokens=None)
    asyncio.run(journal.flush())
    journal.observe(_call(call_id="c5"))
    asyncio.run(journal.flush())
    [entry] = journal.entries(local_day="2026-10-27")
    assert entry.status == UsageStatus.ACTUAL and entry.outcome == CallOutcome.COMPLETED


def test_observe_is_thread_safe_and_never_raises(journal: UsageJournal):
    def burst(prefix: str) -> None:
        for n in range(200):
            journal.observe(_call(call_id=f"{prefix}-{n}"))
    threads = [threading.Thread(target=burst, args=(f"t{i}",)) for i in range(4)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    journal.observe(object())  # type: ignore[arg-type]   # garbage never raises
    assert asyncio.run(journal.flush()) == 800
    assert journal.summary(local_day="2026-10-27").calls == 800


def test_summary_separates_actual_estimate_and_unknown(journal: UsageJournal):
    journal.observe(_call(call_id="a"))
    journal.observe(_call(model="gemini-9-ultra", call_id="b"))
    journal.record_attempt(call_id="u", model="gemini-2.5-flash", outcome=CallOutcome.CANCELLED,
                           estimated_input_tokens=None)
    asyncio.run(journal.flush())
    summary = journal.summary(local_day="2026-10-27")
    assert summary.actual_usd == Decimal("2.80")
    assert summary.estimate_usd == Decimal("22.00")    # 1M × $4.00 + 1M × $18.00
    assert summary.unknown_calls == 1 and summary.calls == 3
    assert summary.total_usd == Decimal("24.80")
