"""The one authoritative price catalog (Session 7, spec §18; ADR-0003).

Decimal US dollars. Rows are dated rate versions; the version in force on the call's local day
prices it, so an old call reprices identically forever. A model with no row bills at the
highest rates in force for its family (text or embedding) and is an estimate: an unknown or
renamed model must never count as free against the owner's limit (Session 3).

``core/mission/pricing.call_cost`` is the float facade the run board, the daily cap and the
usage meter call; it delegates here.
"""

from __future__ import annotations

from collections.abc import Iterable
from dataclasses import dataclass
from datetime import date
from decimal import ROUND_HALF_EVEN, Decimal
from typing import Final

from agent_host.contracts.types.accounting import (
    MILLION, ZERO, BillingQuantities, PricedCost, RateCard, UsageStatus,
)

MICRO_USD: Final = Decimal("0.000001")


def quantize_usd(value: Decimal) -> Decimal:
    """Round to micro-dollars (half-even) at the display/wire edge only."""
    return value.quantize(MICRO_USD, rounding=ROUND_HALF_EVEN)


def normalize_model(model: str) -> str:
    return (model or "").strip().lower().removeprefix("models/")


def _family(name: str) -> str:
    return "embedding" if "embedding" in name else "text"


@dataclass(frozen=True)
class _Rates:
    input: Decimal
    cached: Decimal | None
    output: Decimal
    long_context: bool


class PriceCatalog:
    def __init__(self, cards: Iterable[RateCard]) -> None:
        self.cards: tuple[RateCard, ...] = tuple(cards)
        self._check_overlaps()
        # Longest prefix first, so "gemini-2.5-flash-lite" never matches "gemini-2.5-flash".
        self._prefixes = sorted({(c.provider, c.model_prefix) for c in self.cards},
                                key=lambda pair: len(pair[1]), reverse=True)

    def _check_overlaps(self) -> None:
        groups: dict[tuple[str, str, str, str], list[RateCard]] = {}
        for card in self.cards:
            key = (card.provider, card.model_prefix, card.endpoint, card.service_tier)
            groups.setdefault(key, []).append(card)
        for key, cards in groups.items():
            ordered = sorted(cards, key=lambda c: c.effective_from)
            for earlier, later in zip(ordered, ordered[1:]):
                if earlier.effective_until is None or earlier.effective_until > later.effective_from:
                    raise ValueError(f"rate rows overlap for {'/'.join(key)}")

    # -- lookup ---------------------------------------------------------------

    def _prefix_for(self, provider: str, model: str) -> str | None:
        name = normalize_model(model)
        return next((prefix for prov, prefix in self._prefixes
                     if prov == provider and name.startswith(prefix)), None)

    def history(self, provider: str, model: str, *, tier: str = "standard",
                endpoint: str = "generateContent") -> list[RateCard]:
        prefix = self._prefix_for(provider, model)
        return sorted((c for c in self.cards if c.provider == provider
                       and c.model_prefix == prefix and c.service_tier == tier
                       and c.endpoint == endpoint), key=lambda c: c.effective_from)

    def rate_for(self, provider: str, model: str, *, on: date, tier: str = "standard",
                 endpoint: str = "generateContent") -> tuple[RateCard | None, tuple[str, ...]]:
        """The row in force, or ``(None, reasons)``. A day before a model's first verified row
        uses that first row, flagged (old calls stay priceable)."""
        versions = self.history(provider, model, tier=tier, endpoint=endpoint)
        if not versions:
            return None, ("unknown_model",)
        for card in versions:
            if card.in_force(on):
                return card, ()
        if on < versions[0].effective_from:
            return versions[0], ("before_verified_rate",)
        return versions[-1], ("after_last_rate",)

    def fallback_rates(self, provider: str, model: str, *, on: date) -> RateCard:
        """The highest input and output rates in force on ``on`` for this model's family,
        across Standard rows (never a discounted tier)."""
        family = _family(normalize_model(model))
        in_force = [c for c in self.cards if c.provider == provider and c.service_tier == "standard"
                    and _family(c.model_prefix) == family and c.in_force(on)]
        if not in_force:  # nothing dated for that day: the highest rows ever listed
            in_force = [c for c in self.cards if c.provider == provider
                        and c.service_tier == "standard" and _family(c.model_prefix) == family]
        if not in_force:
            raise LookupError(f"no {family} rates for provider {provider!r}")
        top_in = max(max(c.input_per_m, c.long_input_per_m or ZERO) for c in in_force)
        top_out = max(max(c.output_per_m, c.long_output_per_m or ZERO) for c in in_force)
        newest = max(c.verified_on for c in in_force)
        return RateCard(provider=provider, model_prefix="unknown", effective_from=on,
                        input_per_m=top_in, output_per_m=top_out,
                        source_url=in_force[0].source_url, verified_on=newest,
                        note=f"highest {family} rates in force")

    # -- pricing --------------------------------------------------------------

    def price(self, quantities: BillingQuantities, *, provider: str, model: str, on: date,
              tier: str = "standard", endpoint: str = "generateContent") -> PricedCost:
        card, reasons = self.rate_for(provider, model, on=on, tier=tier, endpoint=endpoint)
        known = card is not None
        if card is None:
            card = self.fallback_rates(provider, model, on=on)
        reason_list = list(reasons)
        rates = self._rates(card, quantities, known)
        if known and quantities.cache_read and rates.cached is None:
            reason_list.append("no_cached_rate")
        components: dict[str, Decimal] = {}

        def bill(name: str, tokens: int | None, rate: Decimal) -> None:
            if tokens:
                components[name] = Decimal(tokens) * rate / MILLION

        bill("input", quantities.ordinary_input, rates.input)
        bill("cache_read", quantities.cache_read,
             rates.cached if rates.cached is not None else rates.input)
        if quantities.cache_write:
            write_rate = card.cache_write_per_m
            if write_rate is None:
                write_rate = rates.input
                reason_list.append("cache_write_at_input_rate")
            bill("cache_write", quantities.cache_write, write_rate)
        bill("tool_use_input", quantities.tool_use_input, rates.input)
        bill("output", quantities.output, rates.output)
        if quantities.cache_storage_token_hours:
            if card.cache_storage_per_m_hour is None:
                reason_list.append("no_storage_rate")
            else:
                components["cache_storage"] = (quantities.cache_storage_token_hours
                                               * card.cache_storage_per_m_hour / MILLION)
        for unit, amount in quantities.other_units.items():
            rate = card.other_units.get(unit)
            if rate is None:
                reason_list.append(f"no_rate_for_{unit}")
            else:
                components[unit] = amount * rate

        counts = (quantities.ordinary_input, quantities.cache_read, quantities.output,
                  quantities.tool_use_input, quantities.cache_write)
        if all(value is None for value in counts) and not quantities.cache_storage_token_hours:
            status = UsageStatus.UNKNOWN
            reason_list.append("no_usage_reported")
        else:
            if quantities.ordinary_input is None:
                reason_list.append("missing_input")
            if quantities.output is None:
                reason_list.append("missing_output")
            status = UsageStatus.ESTIMATE if (reason_list or not known) else UsageStatus.ACTUAL
        if not known and "unknown_model" not in reason_list:
            reason_list.insert(0, "unknown_model")
        total = sum(components.values(), ZERO)
        return PricedCost(total=total, status=status, rate_version=card.rate_version
                          if known else f"{provider}/unknown/{on.isoformat()}",
                          components=components, reasons=tuple(dict.fromkeys(reason_list)))

    @staticmethod
    def _rates(card: RateCard, quantities: BillingQuantities, known: bool) -> _Rates:
        prompt = quantities.prompt_total
        if prompt is None:
            prompt = sum(v or 0 for v in (quantities.ordinary_input, quantities.cache_read,
                                          quantities.cache_write))
        long_context = card.long_threshold is not None and prompt > card.long_threshold
        input_rate = (card.long_input_per_m if long_context else None) or card.input_per_m
        output_rate = (card.long_output_per_m if long_context else None) or card.output_per_m
        cached = (card.long_cached_input_per_m if long_context else card.cached_input_per_m) \
            if known else None   # an unknown model bills every input token at the top rate
        return _Rates(input_rate, cached, output_rate, long_context)

    @property
    def verified_on(self) -> date:
        return max(card.verified_on for card in self.cards)


def _default() -> PriceCatalog:
    from agent_host.core.accounting.gemini_rates import ALL_ROWS

    return PriceCatalog(ALL_ROWS)


DEFAULT_CATALOG: Final = _default()
