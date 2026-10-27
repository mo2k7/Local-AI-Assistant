"""The dry run's stand-in for google-genai (no network, no key, no spend): recorded answers per
case, realistic response objects, and usage counted from the request (implicit caching is
simulated by the longest prefix shared with the previous request). Costs in a dry-run report
are therefore simulated, and the report says so."""

from __future__ import annotations

import threading
from collections.abc import Iterator
from types import SimpleNamespace
from typing import Any

from google.genai import types

from agent_host.core.evaluation.cases import sales_totals

# The newest owner message decides the recorded answer (first match wins).
RECORDED: tuple[tuple[str, str], ...] = (
    ("When does the second leg arrive", "The second leg arrives at 16:20."),
    ("launch date, its approved budget", "Heron launches on 14 March 2027, its approved budget "
                                         "is 418,250 EUR and Dana Okafor leads it."),
    ("total([3, 4, 5])", "As written it returns 9, because the loop uses values[1:] and skips "
                         "the first value. Loop over values instead."),
    ("Which month did I say", "May."),
    ("Suggest one museum", "Serralves Museum of Contemporary Art."),
    ("my favourite city is Porto", "Noted: Porto, travelling in May."),
    ("Which day was warmest", "Day 9 was warmest at 25°C; day 6 was coldest at 9°C."),
    ("average temperature", "The average temperature is 16.7°C."),
    # Recorded once, on the original data: the changed-data refresh gets stale totals (the
    # grader must catch that).
    ("total amount per region", "| Region | Total |\n|---|---|\n" + "\n".join(
        f"| {region} | {total:,} |" for region, total in sales_totals().items())),
)


def _text(value: Any) -> str:
    if isinstance(value, str):
        return value
    if isinstance(value, (list, tuple)):
        return "\n".join(_text(v) for v in value)
    dump = getattr(value, "model_dump_json", None)
    return str(dump(exclude_none=True)) if callable(dump) else str(value)


def _latest_user_text(contents: Any) -> str:
    if isinstance(contents, str):
        return contents
    for content in reversed(list(contents or [])):
        if getattr(content, "role", "") == "user":
            texts = [p.text for p in (content.parts or []) if getattr(p, "text", None)]
            if texts:
                return "\n".join(texts)
    return _text(contents)


class MockGenAI:
    """Constructed like ``genai.Client(**kwargs)``."""

    def __init__(self, *, answers: dict[str, str] | None = None, prompt_floor: int = 2_000,
                 **_kwargs: Any) -> None:
        self.calls: list[str] = []
        self._previous = ""
        self._lock = threading.Lock()
        self._answers = answers or {}
        self._floor = prompt_floor
        self.models = SimpleNamespace(
            list=self._list, get=lambda **_kw: None, generate_content=self._generate,
            generate_content_stream=self._stream, embed_content=self._embed)
        self.aio = SimpleNamespace(models=SimpleNamespace(generate_content=self._agenerate))

    # -- catalog -----------------------------------------------------------------------

    @staticmethod
    def _list(**_kwargs: Any) -> list[SimpleNamespace]:
        def model(name: str, actions: list[str]) -> SimpleNamespace:
            return SimpleNamespace(name=f"models/{name}", display_name=name, description="",
                                   supported_actions=actions, input_token_limit=1_048_576,
                                   output_token_limit=65_536)
        return [model("gemini-3.6-flash", ["generateContent", "countTokens"]),
                model("gemini-3.1-pro", ["generateContent", "countTokens"]),
                model("gemini-embedding-001", ["embedContent"])]

    # -- answers -----------------------------------------------------------------------

    def _answer(self, contents: Any) -> str:
        latest = _latest_user_text(contents)
        for needle, answer in tuple(self._answers.items()) + RECORDED:
            if needle in latest:
                return answer
        return "I can't tell from the benchmark folder."

    def _usage(self, contents: Any, config: Any, answer: str) -> types.GenerateContentResponseUsageMetadata:
        # Gemini's implicit cache runs from the start of the request: system, tools, contents.
        text = (_text(getattr(config, "system_instruction", None))
                + _text(getattr(config, "tools", None)) + _text(contents))
        with self._lock:
            shared = 0
            for a, b in zip(self._previous, text):
                if a != b:
                    break
                shared += 1
            self._previous = text
        prompt = max(self._floor, len(text) // 4)
        cached = shared // 4 if shared // 4 >= 1_024 else 0
        out = max(1, len(answer) // 4)
        return types.GenerateContentResponseUsageMetadata(
            prompt_token_count=prompt, candidates_token_count=out, thoughts_token_count=out,
            cached_content_token_count=min(cached, prompt), total_token_count=prompt + 2 * out)

    def _response(self, answer: str, usage: Any) -> types.GenerateContentResponse:
        return types.GenerateContentResponse(
            candidates=[types.Candidate(content=types.Content(
                role="model", parts=[types.Part.from_text(text=answer)]),
                finish_reason=types.FinishReason.STOP)],
            usage_metadata=usage)

    def _generate(self, *, model: str, contents: Any, config: Any = None,
                  **_kw: Any) -> types.GenerateContentResponse:
        self.calls.append("generate")
        answer = self._answer(contents)
        return self._response(answer, self._usage(contents, config, answer))

    async def _agenerate(self, *, model: str, contents: Any, config: Any = None,
                         **_kw: Any) -> types.GenerateContentResponse:
        return self._generate(model=model, contents=contents, config=config)

    def _stream(self, *, model: str, contents: Any, config: Any = None,
                **_kw: Any) -> Iterator[types.GenerateContentResponse]:
        self.calls.append("stream")
        answer = self._answer(contents)
        usage = self._usage(contents, config, answer)
        half = max(1, len(answer) // 2)
        yield types.GenerateContentResponse(candidates=[types.Candidate(
            content=types.Content(role="model", parts=[types.Part.from_text(text=answer[:half])]))])
        yield self._response(answer[half:], usage)

    def _embed(self, *, model: str, contents: Any, config: Any = None, **_kw: Any) -> Any:
        self.calls.append("embed")
        items = contents if isinstance(contents, list) else [contents]
        return SimpleNamespace(embeddings=[SimpleNamespace(values=[0.5] * 768) for _ in items])
