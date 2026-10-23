"""Ruling 81c (final review C I2): the per-domain rate limit counts top-level navigations
and their redirects, never a render's sub-resources.

Rendering one JavaScript page used to record every JS chunk, stylesheet and image against
the domain's 30-per-minute budget, so the next browse of the same site was refused.
"""

from __future__ import annotations

from agent_host.adapters.tools.browse_web import handler
from agent_host.adapters.tools.browse_web.rate_limiter import DomainRateLimiter
from agent_host.adapters.tools.browse_web.render import RenderedPage
from tests.unit.test_browse_extract import process_html

PAGE = "<article>" + ("Rendered body text. " * 40) + "</article>"
SPA = '<div id="root"></div><script src="/app.js"></script>'


def _fake_render(assets: int, redirects: tuple[dict[str, str], ...] = ()):
    def render(url, *, check_policy, **_kw):
        # What render_page does: a policy check for every distinct routed URL.
        check_policy(url)
        for index in range(assets):
            check_policy(f"https://example.com/static/chunk-{index}.js")
        return RenderedPage(PAGE, url, assets + 1, (), redirects)

    return render


def test_an_asset_heavy_render_then_a_second_call_succeeds(monkeypatch):
    limiter = DomainRateLimiter()  # production default: 30 per 60 s
    monkeypatch.setattr(handler, "_render_for_extraction", _fake_render(40))
    first = process_html(monkeypatch, SPA, rate_limiter=limiter)
    assert first["ok"]
    assert limiter.get_domain_usage("example.com")["requests_in_window"] == 1
    second = process_html(monkeypatch, "<article>" + "Plain page. " * 50 + "</article>",
                          rate_limiter=limiter)
    assert second["ok"], second.get("error")


def test_render_navigations_still_count(monkeypatch):
    limiter = DomainRateLimiter()
    hops = ({"from": "https://example.com/page", "to": "https://example.com/next",
             "type": "javascript_navigation"},
            {"from": "https://example.com/next", "to": "https://example.com/next#x",
             "type": "same_document_navigation"})
    monkeypatch.setattr(handler, "_render_for_extraction", _fake_render(5, hops))
    assert process_html(monkeypatch, SPA, rate_limiter=limiter)["ok"]
    # The page itself and its one real navigation; the in-page hash change is not a request.
    assert limiter.get_domain_usage("example.com")["requests_in_window"] == 2


def test_an_exhausted_domain_still_refuses_sub_resources(monkeypatch):
    limiter = DomainRateLimiter(max_requests=2)
    limiter.record("cdn.example.net")
    limiter.record("cdn.example.net")
    asked: list[str] = []

    def render(url, *, check_policy, **_kw):
        check_policy(url)
        try:
            check_policy("https://cdn.example.net/lib.js")
        except handler.RenderError as exc:
            asked.append(str(exc))
        return RenderedPage(PAGE, url, 2, ())

    monkeypatch.setattr(handler, "_render_for_extraction", render)
    process_html(monkeypatch, SPA, rate_limiter=limiter)
    assert asked and "Rate limit" in asked[0]
    assert limiter.get_domain_usage("cdn.example.net")["requests_in_window"] == 2


def test_fetch_redirect_hops_count_as_navigations(monkeypatch):
    limiter = DomainRateLimiter()
    monkeypatch.setattr(handler, "_resolve_and_validate_hostname",
                        lambda *_, **__: ["93.184.216.34"])
    body = "<article>" + "Plain page. " * 50 + "</article>"
    monkeypatch.setattr(handler, "_fetch_url", lambda **_: {
        "ok": True, "final_url": "https://www.example.org/page", "status_code": 200,
        "content_type": "text/html", "_raw_body": body, "response_size_bytes": len(body),
        "response_headers": {}, "resolved_ips": ["93.184.216.34"],
        "redirect_chain": [{"from": "https://example.com/page",
                            "to": "https://www.example.org/page", "cross_origin": True}],
    })
    from tests.unit.test_browse_web_compliance import _infra

    infra = {**_infra(), "rate_limiter": limiter}
    result = handler._process_single_url(
        url="https://example.com/page", timeout_seconds=5, follow_redirects=True,
        max_redirects=5, include_raw_html=False, respect_robots_txt=False, use_cache=False,
        custom_headers=None, verify_ssl=True, **infra)
    assert result["ok"]
    assert limiter.get_domain_usage("example.com")["requests_in_window"] == 1
    assert limiter.get_domain_usage("www.example.org")["requests_in_window"] == 1
