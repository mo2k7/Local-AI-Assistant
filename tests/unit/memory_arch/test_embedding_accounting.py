"""ADR-0006 / CLAUDE.md "the daily spend cap counts every model call": embedding calls report
their usage (estimated from characters: the API returns no counts) and pass the spend hold, so
the meter, the daily cap and the journal see them. A cached embedding costs nothing and reports
nothing; ``embed_uncached`` (drafts while typing) is held but reported by its caller (Session 6),
so it is never counted twice. A failed call is possibly charged, never free."""

from __future__ import annotations

import contextlib
from types import SimpleNamespace

import pytest

from agent_host.contracts.types import usage as usage_mod
from agent_host.memory.embeddings import MODEL, EmbeddingService


class _Models:
    def __init__(self, fail: bool = False) -> None:
        self.calls: list[list[str]] = []
        self.fail = fail

    def embed_content(self, *, model, contents, config):
        self.calls.append(list(contents))
        if self.fail:
            raise ConnectionError("network down")
        return SimpleNamespace(embeddings=[SimpleNamespace(values=[0.1] * 768) for _ in contents])


@pytest.fixture
def seen():
    reports, attempts, holds = [], [], []

    @contextlib.contextmanager
    def hold(model, contents, config):
        holds.append((model, list(contents)))
        yield

    usage_mod.add_usage_observer(reports.append)
    usage_mod.add_attempt_observer(attempts.append)
    usage_mod.install_model_call_reserver(hold)
    yield SimpleNamespace(reports=reports, attempts=attempts, holds=holds)
    usage_mod.install_model_call_reserver(None)
    usage_mod.remove_attempt_observer(attempts.append)
    usage_mod.remove_usage_observer(reports.append)


def test_an_embedding_reports_its_estimated_usage_once_and_is_held(seen):
    models = _Models()
    service = EmbeddingService(SimpleNamespace(models=models))
    text = "The owner prefers answers in British English. " * 4          # 188 characters
    service.embed(text)
    service.embed(text)                                               # cached: free, silent
    assert len(models.calls) == 1 and len(seen.holds) == 1 and seen.holds[0][0] == MODEL
    [call] = seen.reports
    assert call.model == MODEL and call.prompt_tokens == len(text) // 4
    assert call.candidates_tokens == 0 and call.call_id


def test_a_batch_reports_only_what_it_sent(seen):
    models = _Models()
    service = EmbeddingService(SimpleNamespace(models=models))
    service.embed("already here", task_type="RETRIEVAL_DOCUMENT")
    seen.reports.clear()
    service.embed_batch(["already here", "a" * 400, "b" * 80])
    assert models.calls[-1] == ["a" * 400, "b" * 80]
    [call] = seen.reports
    assert call.prompt_tokens == 120


def test_a_draft_embedding_is_held_but_left_to_its_caller_to_report(seen):
    service = EmbeddingService(SimpleNamespace(models=_Models()))
    service.embed_uncached("a draft the owner is typing")
    assert len(seen.holds) == 1 and seen.reports == []


def test_a_failed_embedding_is_possibly_charged_and_still_a_runtime_error(seen):
    service = EmbeddingService(SimpleNamespace(models=_Models(fail=True)))
    with pytest.raises(RuntimeError):
        service.embed("anything")
    with pytest.raises(RuntimeError):
        service.embed_batch(["x", "y"])
    assert seen.reports == [] and len(seen.attempts) == 2
    assert {a.outcome for a in seen.attempts} == {"failed"} and seen.attempts[0].model == MODEL


def test_at_the_spend_limit_no_request_is_sent(seen):
    from agent_host.contracts.types.errors import SpendLimitReachedError

    @contextlib.contextmanager
    def refuse(model, contents, config):                 # a hold refuses when entered
        raise SpendLimitReachedError("Today's spending limit is reached.")
        yield

    usage_mod.install_model_call_reserver(refuse)
    models = _Models()
    service = EmbeddingService(SimpleNamespace(models=models))
    with pytest.raises(RuntimeError):                    # recall skips; the prompt's own call
        service.embed("anything")                        # meets the cap with its own error
    assert models.calls == [] and seen.attempts == []


def test_a_spending_cap_refusal_pauses_embeddings_quietly(seen):
    """Owner's log, 21:03: batchEmbedContents got the same spending-cap 429 as the chat. After
    one, embeddings (recall, drafts, re-embedding) send nothing for a few minutes."""
    from google.genai import errors as genai_errors

    from agent_host.contracts.types import provider_limits

    provider_limits.clear_provider_pause()
    body = {"error": {"code": 429, "status": "RESOURCE_EXHAUSTED", "message": (
        "Your project has exceeded its monthly spending cap. Please go to AI Studio at "
        "https://ai.studio/spend to manage your project spend cap.")}}

    class Capped:
        def __init__(self):
            self.calls = 0

        def embed_content(self, *, model, contents, config):
            self.calls += 1
            raise genai_errors.APIError(429, body)

    models = Capped()
    service = EmbeddingService(SimpleNamespace(models=models))
    try:
        with pytest.raises(RuntimeError):
            service.embed("first")
        assert provider_limits.provider_paused() and models.calls == 1
        for call in (lambda: service.embed("second"), lambda: service.embed_batch(["a", "b"]),
                     lambda: service.embed_uncached("a draft")):
            with pytest.raises(RuntimeError):
                call()
        assert models.calls == 1                             # nothing sent while paused
    finally:
        provider_limits.clear_provider_pause()
