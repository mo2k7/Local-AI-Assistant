"""A google-genai client wrapper that enforces M11's hard budget (Session 7; runbook
"Owner-supervised M11 run").

Every billed method reserves the call's worst case before anything reaches the network and is
settled to the real cost from the response's usage (the one PriceCatalog). A call that fails, or
whose usage never arrives (an abandoned stream, an embedding with no usage), is charged its full
worst case: it may have been billed. Free reads (``models.list``, ``models.get``,
``models.count_tokens``) pass through. Everything else on the client is refused, so a code path
nobody reviewed can't spend outside the cap. Used only by the benchmark; the app never wraps
its client this way.
"""

from __future__ import annotations

import json
import math
from collections.abc import Iterator
from datetime import date
from decimal import Decimal
from typing import Any, Final

from agent_host.core.accounting.normalize import gemini_quantities
from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
from agent_host.core.evaluation.budget import BudgetExhausted, HardBudget, Ticket, WorstCase, \
    worst_case_cost

DEFAULT_OUTPUT_TOKENS: Final = 65_536        # a model whose output limit isn't known
CHARS_PER_TOKEN: Final = 3                   # deliberately generous (real text is ~4)
_USAGE_KEYS: Final = ("prompt_token_count", "candidates_token_count", "thoughts_token_count",
                      "cached_content_token_count", "tool_use_prompt_token_count",
                      "total_token_count")
_FREE: Final = frozenset({"list", "get", "count_tokens"})


def _text_of(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, str):
        return value
    if isinstance(value, (list, tuple)):
        return "".join(_text_of(item) for item in value)
    dump = getattr(value, "model_dump_json", None)
    if callable(dump):
        try:
            return str(dump(exclude_none=True))
        except Exception:
            pass
    try:
        return json.dumps(value, default=str)
    except Exception:
        return str(value)


class BudgetedClient:
    def __init__(self, inner: Any, budget: HardBudget, *, on: date | None = None) -> None:
        self._inner, self._budget, self._on = inner, budget, on
        self.models = _Models(self, inner.models)
        self.aio = _Aio(self, getattr(inner, "aio", None))

    def __getattr__(self, name: str) -> Any:
        raise BudgetExhausted(f"client.{name} is not reviewed for the benchmark budget")

    # -- costing -----------------------------------------------------------------------

    def worst_case(self, model: str, contents: Any, config: Any = None, *,
                   embedding: bool = False) -> WorstCase:
        text = _text_of(contents)
        if config is not None and not embedding:
            text += _text_of(getattr(config, "system_instruction", None))
            text += _text_of(getattr(config, "tools", None))
        input_tokens = math.ceil(len(text) / CHARS_PER_TOKEN) + 64
        output_tokens = 0 if embedding else self._output_tokens(model, config)
        return worst_case_cost(model, input_tokens=input_tokens, output_tokens=output_tokens,
                               on=self._on)

    @staticmethod
    def _output_tokens(model: str, config: Any) -> int:
        from agent_host.adapters.llm.gemini_capabilities import capabilities_for

        limit = getattr(config, "max_output_tokens", None) if config is not None else None
        if not isinstance(limit, int) or limit <= 0:
            limit = capabilities_for("gemini", model).output_limit or DEFAULT_OUTPUT_TOKENS
        thinking = getattr(getattr(config, "thinking_config", None), "thinking_budget", None)
        # Thinking is billed as output; an unset or dynamic budget may use the whole window again.
        extra = thinking if isinstance(thinking, int) and thinking > 0 else limit
        return limit + extra

    def actual(self, model: str, response: Any) -> Decimal | None:
        usage = getattr(response, "usage_metadata", None)
        if usage is None:
            return None
        envelope = {key: getattr(usage, key, None) for key in _USAGE_KEYS}
        envelope = {k: v for k, v in envelope.items() if v is not None}
        if "prompt_token_count" not in envelope:
            return None
        try:
            quantities, _, _ = gemini_quantities(envelope)
            return DEFAULT_CATALOG.price(quantities, provider="gemini", model=model,
                                         on=self._on or date.today()).total
        except Exception:
            return None

    def reserve(self, model: str, contents: Any, config: Any, *, label: str,
                embedding: bool = False) -> Ticket:
        try:
            worst = self.worst_case(model, contents, config, embedding=embedding)
        except Exception as exc:
            raise BudgetExhausted(f"{label}: its cost can't be estimated ({type(exc).__name__})") \
                from None
        return self._budget.reserve(worst.amount, label=f"{label} {model}")

    def settle(self, ticket: Ticket, cost: Decimal | None) -> None:
        self._budget.settle(ticket, cost)


class _Models:
    def __init__(self, owner: BudgetedClient, inner: Any) -> None:
        self._owner, self._inner = owner, inner

    def __getattr__(self, name: str) -> Any:
        if name in _FREE:
            return getattr(self._inner, name)
        raise BudgetExhausted(f"models.{name} is not reviewed for the benchmark budget")

    def generate_content(self, *, model: str, contents: Any, config: Any = None,
                         **kwargs: Any) -> Any:
        ticket = self._owner.reserve(model, contents, config, label="generate")
        try:
            response = self._inner.generate_content(model=model, contents=contents,
                                                    config=config, **kwargs)
        except BaseException:
            self._owner.settle(ticket, None)
            raise
        self._owner.settle(ticket, self._owner.actual(model, response))
        return response

    def generate_content_stream(self, *, model: str, contents: Any, config: Any = None,
                                **kwargs: Any) -> Iterator[Any]:
        ticket = self._owner.reserve(model, contents, config, label="stream")
        inner = self._inner

        def chunks() -> Iterator[Any]:
            last: Any = None
            finished = False
            try:
                for chunk in inner.generate_content_stream(model=model, contents=contents,
                                                           config=config, **kwargs):
                    if getattr(chunk, "usage_metadata", None) is not None:
                        last = chunk
                    yield chunk
                finished = True
            finally:
                cost = self._owner.actual(model, last) if finished and last is not None \
                    else None
                self._owner.settle(ticket, cost)

        return chunks()

    def embed_content(self, *, model: str, contents: Any, config: Any = None,
                      **kwargs: Any) -> Any:
        ticket = self._owner.reserve(model, contents, None, label="embed", embedding=True)
        try:
            response = self._inner.embed_content(model=model, contents=contents, config=config,
                                                 **kwargs)
        except BaseException:
            self._owner.settle(ticket, None)
            raise
        # Embeddings report no usage; input-only, so the size-based estimate is their cost
        # (an estimate, not an unknown: the report says so).
        self._owner.settle(ticket, ticket.amount)
        return response


class _Aio:
    def __init__(self, owner: BudgetedClient, inner: Any) -> None:
        self._owner, self._inner = owner, inner
        self.models = _AioModels(owner, getattr(inner, "models", None))

    def __getattr__(self, name: str) -> Any:
        raise BudgetExhausted(f"aio.{name} is not reviewed for the benchmark budget")


class _AioModels:
    def __init__(self, owner: BudgetedClient, inner: Any) -> None:
        self._owner, self._inner = owner, inner

    def __getattr__(self, name: str) -> Any:
        if name in _FREE and self._inner is not None:
            return getattr(self._inner, name)
        raise BudgetExhausted(f"aio.models.{name} is not reviewed for the benchmark budget")

    async def generate_content(self, *, model: str, contents: Any, config: Any = None,
                               **kwargs: Any) -> Any:
        if self._inner is None:
            raise BudgetExhausted("aio.models is not available on this client")
        ticket = self._owner.reserve(model, contents, config, label="generate")
        try:
            response = await self._inner.generate_content(model=model, contents=contents,
                                                          config=config, **kwargs)
        except BaseException:
            self._owner.settle(ticket, None)
            raise
        self._owner.settle(ticket, self._owner.actual(model, response))
        return response
