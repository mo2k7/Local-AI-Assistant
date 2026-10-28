"""The budget-enforcing Gemini client M11 runs behind: every billed method reserves its worst case
before the network call and settles to the real cost; anything not reviewed is refused."""

from __future__ import annotations

import asyncio
from decimal import Decimal
from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host.adapters.llm.budget_client import BudgetedClient
from agent_host.core.evaluation.budget import BudgetExhausted, HardBudget

MODEL = "gemini-3.6-flash"


def _response(prompt: int, out: int, thoughts: int = 0, cached: int = 0) -> SimpleNamespace:
    return SimpleNamespace(text="ok", usage_metadata=SimpleNamespace(
        prompt_token_count=prompt, candidates_token_count=out, thoughts_token_count=thoughts,
        cached_content_token_count=cached, tool_use_prompt_token_count=None,
        total_token_count=prompt + out + thoughts))


class _Inner:
    def __init__(self) -> None:
        self.calls: list[str] = []
        self.models = SimpleNamespace(
            generate_content=self._generate, generate_content_stream=self._stream,
            embed_content=self._embed, list=lambda **_kw: ["m1"], delete=lambda **_kw: None)
        self.aio = SimpleNamespace(models=SimpleNamespace(generate_content=self._agenerate))
        self.caches = SimpleNamespace(create=lambda **_kw: None)

    def _generate(self, *, model, contents, config=None):
        self.calls.append("generate")
        return _response(1_000, 200, thoughts=50)

    async def _agenerate(self, *, model, contents, config=None):
        self.calls.append("agenerate")
        return _response(2_000, 100)

    def _stream(self, *, model, contents, config=None):
        self.calls.append("stream")
        yield SimpleNamespace(text="o", usage_metadata=None)
        yield _response(1_000, 300)

    def _embed(self, *, model, contents, config=None):
        self.calls.append("embed")
        return SimpleNamespace(embeddings=[SimpleNamespace(values=[0.1] * 8)])


def _config(max_out: int | None = 1_024) -> types.GenerateContentConfig:
    return types.GenerateContentConfig(max_output_tokens=max_out)


def test_a_call_is_settled_to_its_real_cost_not_its_reservation():
    budget = HardBudget(Decimal("15"))
    client = BudgetedClient(_Inner(), budget)
    client.models.generate_content(model=MODEL, contents="hello", config=_config())
    status = budget.status()
    assert status.calls == 1 and status.open_calls == 0 and status.reserved == 0
    # 1,000 input + 250 output-billed tokens on 3.6 Flash, from the one catalog.
    from agent_host.core.accounting.normalize import gemini_quantities
    from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
    from datetime import date
    quantities, _, _ = gemini_quantities({"prompt_token_count": 1_000,
                                          "candidates_token_count": 200,
                                          "thoughts_token_count": 50})
    expected = DEFAULT_CATALOG.price(quantities, provider="gemini", model=MODEL,
                                     on=date.today()).total
    assert status.spent == expected and expected > 0


def test_a_call_that_does_not_fit_never_reaches_the_network():
    inner = _Inner()
    budget = HardBudget(Decimal("0.0001"))
    client = BudgetedClient(inner, budget)
    with pytest.raises(BudgetExhausted):
        client.models.generate_content(model=MODEL, contents="x" * 40_000, config=_config(8_192))
    assert inner.calls == [] and budget.status().spent == 0 and budget.status().refused == 1


def test_no_output_limit_reserves_the_models_whole_output_window():
    budget = HardBudget(Decimal("15"))
    client = BudgetedClient(_Inner(), budget)
    small = client.worst_case(MODEL, "hello", _config(1_024))
    unlimited = client.worst_case(MODEL, "hello", _config(None))
    assert unlimited.amount > small.amount * 10


def test_streams_settle_when_they_end_and_an_abandoned_stream_is_charged_its_worst_case():
    budget = HardBudget(Decimal("15"))
    client = BudgetedClient(_Inner(), budget)
    chunks = list(client.models.generate_content_stream(model=MODEL, contents="hi",
                                                        config=_config()))
    assert len(chunks) == 2 and budget.status().open_calls == 0
    finished = budget.status().spent
    stream = client.models.generate_content_stream(model=MODEL, contents="hi", config=_config())
    next(stream)
    stream.close()                                  # abandoned before its usage arrived
    worst = client.worst_case(MODEL, "hi", _config()).amount
    assert budget.status().spent == finished + worst and budget.status().open_calls == 0


def test_async_calls_and_embeddings_are_budgeted_too():
    budget = HardBudget(Decimal("15"))
    inner = _Inner()
    client = BudgetedClient(inner, budget)
    asyncio.run(client.aio.models.generate_content(model=MODEL, contents="a", config=_config()))
    client.models.embed_content(model="gemini-embedding-001", contents=["one", "two"])
    assert inner.calls == ["agenerate", "embed"] and budget.status().calls == 2
    assert budget.status().spent > 0          # the embedding has no usage: a size estimate
    assert budget.status().unknown_cost_calls == 0   # an estimate, not an unknown cost


def test_free_reads_pass_and_anything_unreviewed_is_refused():
    budget = HardBudget(Decimal("15"))
    client = BudgetedClient(_Inner(), budget)
    assert client.models.list() == ["m1"]
    for refused in (lambda: client.caches, lambda: client.models.delete,
                    lambda: client.files, lambda: client.aio.live):
        with pytest.raises(BudgetExhausted, match="not reviewed"):
            refused()
    assert budget.status().calls == 0


def test_a_provider_error_settles_at_the_worst_case():
    budget = HardBudget(Decimal("15"))
    inner = _Inner()

    def boom(**_kw):
        raise RuntimeError("503")

    inner.models.generate_content = boom
    client = BudgetedClient(inner, budget)
    with pytest.raises(RuntimeError, match="503"):
        client.models.generate_content(model=MODEL, contents="x", config=_config())
    worst = client.worst_case(MODEL, "x", _config()).amount
    assert budget.status().spent == worst      # it may have been billed: never assumed free
