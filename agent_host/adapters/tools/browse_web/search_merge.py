"""Bounded parallel discovery and reciprocal-rank fusion across search engines."""

import asyncio
from collections import Counter, defaultdict
from collections.abc import Callable, Sequence
from concurrent.futures import ThreadPoolExecutor
from contextvars import copy_context
from typing import Any
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

ENGINE_TIMEOUT_SECONDS = 6.0
# Parameters that only identify the click/campaign, never the page. Stripped for
# cross-engine dedupe so one page does not take two of the ranked slots.
_TRACKING = frozenset({
    "fbclid", "gclid", "dclid", "msclkid", "yclid", "gbraid", "wbraid", "twclid", "ttclid",
    "li_fat_id", "igshid", "ref_src", "ref_url", "_hsenc", "_hsmi", "s_kwcid", "vero_id",
    "vero_conv", "_ga", "_gl", "spm", "srsltid", "epik", "rb_clickid", "zanpid",
    "irclickid", "mkt_tok", "wickedid", "trk", "trkcampaign", "sc_campaign", "sc_channel",
})
_TRACKING_PREFIXES = ("utm_", "mc_", "oly_", "pk_", "hsa_")


def _is_tracking(key: str) -> bool:
    lowered = key.lower()
    return lowered in _TRACKING or lowered.startswith(_TRACKING_PREFIXES)


def normalize_url(url: str) -> str:
    parsed = urlsplit(url)
    if parsed.scheme.lower() not in {"http", "https"} or not parsed.hostname:
        raise ValueError("Search result must use HTTP(S)")
    if parsed.username or parsed.password:
        raise ValueError("Search result cannot contain credentials")
    host = parsed.hostname.lower()
    if ":" in host:
        host = f"[{host}]"
    if parsed.port and (parsed.scheme.lower(), parsed.port) not in {("https", 443), ("http", 80)}:
        host += f":{parsed.port}"
    query = sorted(
        (key, value)
        for key, value in parse_qsl(parsed.query, keep_blank_values=True)
        if not _is_tracking(key)
    )
    return urlunsplit((parsed.scheme.lower(), host, parsed.path or "/", urlencode(query), ""))


def merge_rankings(
    rankings: Sequence[list[dict[str, Any]]], limit: int = 10
) -> list[dict[str, Any]]:
    """Each engine votes once per URL; repeated domains lose marginal prominence."""
    candidates: dict[str, dict[str, Any]] = {}
    scores: dict[str, float] = defaultdict(float)
    for ranking in rankings:
        seen: set[str] = set()
        for rank, candidate in enumerate(ranking, 1):
            try:
                url = normalize_url(str(candidate.get("url", "")))
            except ValueError:
                continue
            if url in seen:
                continue
            seen.add(url)
            scores[url] += 1.0 / (60 + rank)
            if url not in candidates:
                candidates[url] = {**candidate, "url": url}
    domains: Counter[str] = Counter()
    merged: list[dict[str, Any]] = []
    while candidates and len(merged) < limit:
        url = max(
            candidates,
            key=lambda value: scores[value] / (1 + domains[urlsplit(value).hostname or ""]),
        )
        merged.append(candidates.pop(url))
        domains[urlsplit(url).hostname or ""] += 1
    return merged


async def query_engines(
    engines: Sequence[str], worker: Callable[[str], dict[str, Any]]
) -> list[dict[str, Any]]:
    # Do not use asyncio's default executor: asyncio.run would wait for its
    # shutdown after a timeout, defeating the six-second response deadline.
    pool = ThreadPoolExecutor(max_workers=max(1, len(engines)), thread_name_prefix="web-search")
    loop = asyncio.get_running_loop()

    async def query(engine: str) -> dict[str, Any]:
        try:
            future = loop.run_in_executor(pool, copy_context().run, worker, engine)
            return await asyncio.wait_for(future, timeout=ENGINE_TIMEOUT_SECONDS)
        except Exception as exc:
            return {
                "candidates": [],
                "sources": [],
                "errors": [
                    {
                        "engine": engine,
                        "error": str(exc) or "Search engine timed out",
                        "error_class": "engine_timeout"
                        if isinstance(exc, TimeoutError)
                        else "fetch_exception",
                    }
                ],
            }

    try:
        return await asyncio.gather(*(query(engine) for engine in engines))
    finally:
        pool.shutdown(wait=False, cancel_futures=True)
