"""Search latency and cross-engine ranking use real handler orchestration."""

import time

import pytest

from agent_host.adapters.tools.browse_web import handler
from tests.unit.test_browse_web_compliance import _infra


def run_search():
    return handler._execute_search_query(
        query="sample",
        engines=["duckduckgo", "brave", "google"],
        timeout_seconds=10,
        follow_redirects=True,
        max_redirects=5,
        respect_robots_txt=False,
        use_cache=False,
        custom_headers=None,
        verify_ssl=True,
        browse_profile="standard",
        **_infra(),
    )


def fake_search(monkeypatch, responses, *, delay=0):
    def fetch(**kwargs):
        time.sleep(delay)
        engine = next(
            name
            for name, template in handler._SEARCH_ENGINES.items()
            if kwargs["url"].startswith(template.split("?")[0])
        )
        if responses[engine] is None:
            raise OSError("engine unavailable")
        return {"ok": True, "_raw_body": engine}

    monkeypatch.setattr(handler, "_fetch_url", fetch)
    monkeypatch.setattr(handler, "_parse_search_results", lambda engine, *_: responses[engine])
    monkeypatch.setattr(handler, "_extract_generic_search_candidates", lambda *_: [])
    monkeypatch.setattr(handler, "_discover_domain_candidates", lambda **_: [])
    monkeypatch.setattr(handler, "_process_urls_parallel", lambda **_: [])


def row(url):
    return {"url": url, "title": url, "snippet": "sample"}


def test_runs_engines_concurrently(monkeypatch):
    fake_search(
        monkeypatch,
        {name: [row(f"https://{name}.example/page")] for name in ("duckduckgo", "brave", "google")},
        delay=0.2,
    )
    start = time.monotonic()
    result = run_search()
    assert result["ok"] and len(result["engines_tried"]) == 3
    assert time.monotonic() - start < 0.45


def test_rrf_merge_prefers_agreement():
    from agent_host.adapters.tools.browse_web.search_merge import merge_rankings

    merged = merge_rankings(
        [
            [row("https://one.example/a"), row("https://shared.example/item")],
            [row("https://two.example/b"), row("https://shared.example/item")],
            [row("https://three.example/c"), row("https://shared.example/item")],
        ]
    )
    assert merged[0]["url"] == "https://shared.example/item"


def test_one_engine_down_still_returns(monkeypatch):
    fake_search(
        monkeypatch,
        {
            "duckduckgo": None,
            "brave": [row("https://one.example")],
            "google": [row("https://two.example")],
        },
    )
    result = run_search()
    assert result["ok"] and len(result["search_results"]) == 2
    assert result["engine_errors"][0]["engine"] == "duckduckgo"


def test_dedupe_tracking_params():
    from agent_host.adapters.tools.browse_web.search_merge import merge_rankings

    merged = merge_rankings(
        [
            [row("https://EXAMPLE.com:443/article?x=1&utm_source=a#fragment")],
            [row("https://example.com/article?fbclid=b&x=1")],
        ]
    )
    assert len(merged) == 1
    assert merged[0]["url"] == "https://example.com/article?x=1"


def test_domain_diversity_and_top_ten():
    from agent_host.adapters.tools.browse_web.search_merge import merge_rankings

    merged = merge_rankings(
        [
            [row(f"https://same.example/{i}") for i in range(15)]
            + [row("https://other.example/page")]
        ]
    )
    assert len(merged) == 10
    assert merged[1]["url"] == "https://other.example/page"


def test_engine_deadline_does_not_wait_for_worker_shutdown(monkeypatch):
    import asyncio
    from agent_host.adapters.tools.browse_web import search_merge

    monkeypatch.setattr(search_merge, "ENGINE_TIMEOUT_SECONDS", 0.05)

    def slow(_engine):
        time.sleep(0.3)
        return {"candidates": [], "errors": [], "sources": []}

    start = time.monotonic()
    result = asyncio.run(search_merge.query_engines(["slow"], slow))
    assert time.monotonic() - start < 0.2
    assert result[0]["errors"][0]["error_class"] == "engine_timeout"


@pytest.mark.parametrize("tracker", [
    "igshid=abc", "msclkid=1", "yclid=2", "gbraid=3", "wbraid=4", "twclid=5", "ttclid=6",
    "li_fat_id=7", "mc_cid=8", "mc_eid=9", "mc_tc=10", "ref_src=twsrc", "ref_url=x",
    "_hsenc=p2", "_hsmi=11", "s_kwcid=AL!1", "vero_id=12", "vero_conv=13",
    "oly_anon_id=14", "oly_enc_id=15", "_ga=2.1", "_gl=1*x", "utm_content=z",
    "spm=a2c", "srsltid=AfmB", "epik=dj0", "rb_clickid=16", "zanpid=17", "irclickid=18",
])
def test_common_trackers_merge_across_engines(tracker):
    """Lane B browse M2: the same page under two engines merges, keeping real params."""
    from agent_host.adapters.tools.browse_web.search_merge import merge_rankings

    merged = merge_rankings(
        [
            [row(f"https://example.com/article?id=7&{tracker}")],
            [row("https://example.com/article?id=7")],
        ]
    )
    assert [item["url"] for item in merged] == ["https://example.com/article?id=7"]


@pytest.mark.parametrize("meaningful", ["ref=main", "id=7", "page=2", "q=clid", "source=docs"])
def test_meaningful_params_are_kept(meaningful):
    from agent_host.adapters.tools.browse_web.search_merge import normalize_url

    assert meaningful in normalize_url(f"https://example.com/a?{meaningful}&utm_medium=x")
