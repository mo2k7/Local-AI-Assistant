"""Adaptive compaction (spec §10; test matrix §23D) on real Gemini Contents."""

from __future__ import annotations

import json
from decimal import Decimal
from pathlib import Path

import pytest
from google.genai import types

from agent_host.adapters.llm.gemini_capabilities import capabilities_for
from agent_host.adapters.llm.gemini_compaction import STUB_KEY, GeminiNativeHistory
from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.memory_arch import (
    CompactionOutcome, CompactionTrigger, EvidenceKind, RunIdentity,
)
from agent_host.core.context.compaction import (
    CompactionRequest, CompactionService, Economics, remaining_calls_forecast,
)

SIG = b"\x07" * 48
PROMPT = "Summarise every invoice, but NEVER include the ones from Acme. Keep amounts in EUR."
BIG = {"ok": True, "output": [{"row": n, "vendor": f"V{n}", "amount": n * 3.5}
                              for n in range(600)]}


def exchange(n: int, payload: dict) -> list[types.Content]:
    return [types.Content(role="model", parts=[types.Part(
                function_call=types.FunctionCall(id=f"c{n}", name="files",
                                                 args={"action": "read", "path": f"/r{n}.csv"}),
                thought_signature=SIG)]),
            types.Content(role="user", parts=[types.Part(function_response=types.FunctionResponse(
                id=f"c{n}", name="files", response=payload))])]


def history(exchanges: int = 4, payload: dict = BIG) -> list[types.Content]:
    out = [types.Content(role="user", parts=[types.Part.from_text(text=PROMPT)])]
    for n in range(exchanges):
        out += exchange(n, payload)
    return out


@pytest.fixture
def store(tmp_path: Path) -> ArchStore:
    return ArchStore(tmp_path / "mem", key=b"c" * 32)


def service(store: ArchStore) -> CompactionService:
    return CompactionService(GeminiNativeHistory(), lambda data: store.put(
        scope="general", kind=EvidenceKind.COMPACTION_INPUT, data=data))


def econ(remaining: float = 12, hit: float = 0.0) -> Economics:
    return Economics(input_rate=Decimal("0.75"), cached_rate=Decimal("0.075"),
                     cache_hit_ratio=hit, remaining_calls=remaining)


def request(h, *, remaining=12, hit=0.0, limit=None, revision=lambda: 3, length=None):
    return CompactionRequest(identity=RunIdentity("owner", "general", "run-x", state_version=1,
                                                  intent_revision=3),
                             snapshot_event_seq=9, history=h,
                             capabilities=capabilities_for("gemini", "gemini-3.6-flash"),
                             economics=econ(remaining, hit), input_limit_tokens=limit,
                             current_revision=revision, current_length=length)


def test_old_finished_results_are_archived_exactly_and_everything_protected_stays(store):
    h = history()
    result = service(store).compact_context(request(h))
    assert result.decision.outcome == CompactionOutcome.COMPACTED and result.decision.committed
    new = result.history
    # The first two exchanges are archived; the newest two (protected tail) are verbatim.
    stubbed = [i for i, c in enumerate(new) if c.parts[0].function_response is not None
               and STUB_KEY in (c.parts[0].function_response.response or {})]
    assert stubbed == [2, 4]
    assert new[0].parts[0].text == PROMPT                       # the owner's words, untouched
    for before, after in zip(h, new):
        if before.role == "model":
            assert before.model_dump() == after.model_dump()    # signatures untouched
            assert after.parts[0].thought_signature == SIG
    native = GeminiNativeHistory()
    before_parts = {(p.turn, p.index): p.tokens for p in native.view(h).parts}
    after_parts = {(p.turn, p.index): p.tokens for p in native.view(new).parts}
    saved = sum(before_parts[k] - after_parts[k] for k in ((2, 0), (4, 0)))
    assert result.decision.tokens_before - result.decision.tokens_after == saved > 12_000
    assert result.decision.tokens_after == native.view(new).total_tokens
    assert all(check.passed for check in result.decision.validation)
    # Exactly recoverable: the archive holds the original part byte for byte.
    ref_id = new[2].parts[0].function_response.response[STUB_KEY]
    original = json.loads(store.get(ref_id, scopes=("general",)))
    assert original["response"] == BIG and original["name"] == "files" and original["id"] == "c0"


def test_rehydrate_restores_the_originals_exactly(store):
    h = history()
    result = service(store).compact_context(request(h))
    payloads = {ref_id: store.get(ref_id, scopes=("general",))
                for ref_id in result.archived_payloads}
    back = GeminiNativeHistory().rehydrate(result.history, payloads)
    assert [c.model_dump(exclude_none=True) for c in back] == \
        [c.model_dump(exclude_none=True) for c in h]


def test_a_warm_prefix_is_kept_when_rewriting_it_costs_more(store):
    # Cache hits on 95 % of the prefix and few calls left: the rebuild costs more than it saves.
    result = service(store).compact_context(request(history(), remaining=1, hit=0.95))
    assert result.decision.outcome == CompactionOutcome.KEEP
    assert Decimal(result.decision.cost_after_usd) > Decimal(result.decision.cost_before_usd)
    assert result.history is not None and STUB_KEY not in json.dumps(
        [c.model_dump(mode="json") for c in result.history])


def test_steering_during_compaction_discards_the_candidate(store):
    revisions = iter([3, 4])            # the owner steered while the candidate was built
    h = history()
    result = service(store).compact_context(request(h, revision=lambda: next(revisions)))
    assert result.decision.outcome == CompactionOutcome.DEFER
    assert "no_change_since_snapshot" in result.decision.reason
    assert result.history is h                       # nothing lost, nothing half-applied


def test_a_tool_result_arriving_during_compaction_discards_the_candidate(store):
    h = history()
    lengths = iter([len(h) + 1])
    result = service(store).compact_context(request(h, length=lambda: next(lengths)))
    assert result.decision.outcome == CompactionOutcome.DEFER and result.history is h


def test_never_through_an_unfinished_tool_exchange(store):
    h = history()[:-1]                  # the newest call has no response yet
    result = service(store).compact_context(request(h))
    assert result.decision.outcome == CompactionOutcome.DEFER and result.history is h


def test_results_holding_undo_tokens_stay_verbatim_for_rewind(store):
    payload = {"ok": True, "output": {"undo_token": "u-77", "rows": ["x" * 40] * 300}}
    h = history(payload=payload)
    result = service(store).compact_context(request(h))
    assert result.decision.outcome == CompactionOutcome.KEEP
    assert "u-77" in json.dumps([c.model_dump(mode="json") for c in result.history])


def test_capacity_compaction_and_mandatory_context_too_large(store):
    h = history()
    total = GeminiNativeHistory().view(h).total_tokens
    fits = service(store).compact_context(request(h, remaining=0, hit=0.99, limit=total - 10))
    assert fits.decision.outcome == CompactionOutcome.COMPACTED
    assert fits.decision.trigger == CompactionTrigger.CAPACITY
    small = [types.Content(role="user", parts=[types.Part.from_text(text="x" * 40_000)])]
    stuck = service(store).compact_context(request(small, limit=100))
    assert stuck.decision.outcome == CompactionOutcome.CANNOT_VALIDATE and stuck.history is small


def test_a_broken_candidate_fails_validation_and_keeps_the_original(store):
    class Broken(GeminiNativeHistory):
        def with_stubs(self, history, stubs):
            out = super().with_stubs(history, stubs)
            out[0] = types.Content(role="user", parts=[types.Part.from_text(text="summary")])
            return out     # an "invented" replacement for the owner's prompt

    h = history()
    svc = CompactionService(Broken(), lambda d: store.put(scope="general",
                                                          kind=EvidenceKind.COMPACTION_INPUT,
                                                          data=d))
    result = svc.compact_context(request(h))
    assert result.decision.outcome == CompactionOutcome.CANNOT_VALIDATE
    assert "unchanged_parts_identical" in result.decision.reason and result.history is h


def test_crash_before_commit_leaves_the_original_and_after_commit_is_recoverable(store, tmp_path):
    h = history()
    calls = {"n": 0}

    def flaky_archive(data: bytes):
        calls["n"] += 1
        if calls["n"] == 2:
            raise OSError("crash while archiving")
        return store.put(scope="general", kind=EvidenceKind.COMPACTION_INPUT, data=data)

    with pytest.raises(OSError):
        CompactionService(GeminiNativeHistory(), flaky_archive).compact_context(request(h))
    assert all(STUB_KEY not in json.dumps(c.model_dump(mode="json")) for c in h)  # untouched
    done = service(store).compact_context(request(h))
    reopened = ArchStore(tmp_path / "mem", key=b"c" * 32)          # after a restart
    payloads = {r: reopened.get(r, scopes=("general",)) for r in done.archived_payloads}
    assert all(payloads.values())
    assert GeminiNativeHistory().rehydrate(done.history, payloads)[2].model_dump() == \
        h[2].model_dump()


def test_small_results_never_pay_for_a_stub(store):
    result = service(store).compact_context(request(history(payload={"ok": True, "output": "a"})))
    assert result.decision.outcome == CompactionOutcome.KEEP


def test_the_forecast_comes_from_observed_runs_not_a_constant():
    few, why = remaining_calls_forecast(steps_so_far=4, finished_run_steps=[9, 12],
                                        max_steps=30)
    assert few == 4.0 and "own pace" in why
    many, why = remaining_calls_forecast(steps_so_far=4, finished_run_steps=[6, 8, 10, 14, 20],
                                         max_steps=30)
    assert many == 6.0 and "median of 5" in why
    capped, _ = remaining_calls_forecast(steps_so_far=28, finished_run_steps=[50] * 6,
                                         max_steps=30)
    assert capped == 2.0


def test_compact_now_overrides_the_economics_but_never_the_protections(store):
    h = history()
    warm = request(h, remaining=1, hit=0.95)
    assert service(store).compact_context(warm).decision.outcome == CompactionOutcome.KEEP
    forced = CompactionRequest(**{**warm.__dict__, "trigger_hint": CompactionTrigger.RECOVERY})
    result = service(store).compact_context(forced)
    assert result.decision.outcome == CompactionOutcome.COMPACTED
    assert result.decision.trigger == CompactionTrigger.RECOVERY
    assert result.history[0].parts[0].text == PROMPT
    pending = CompactionRequest(**{**forced.__dict__, "history": history()[:-1]})
    assert service(store).compact_context(pending).decision.outcome == CompactionOutcome.DEFER
