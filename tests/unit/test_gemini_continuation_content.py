"""Continuation data must survive mixed visible text and signed tool parts."""

from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host.gemini_client import GeminiClient


@pytest.mark.parametrize("wrapped", [False, True])
def test_mixed_reply_preserves_all_model_parts_and_signatures(wrapped):
    content = types.Content(
        role="model",
        parts=[
            types.Part(text="Private thought fixture", thought=True),
            types.Part(text="Inspecting the project."),
            types.Part(
                function_call=types.FunctionCall(name="files", args={"action": "find"}),
                thought_signature=b"fixture-signature-A",
            ),
            types.Part(
                function_call=types.FunctionCall(name="files", args={"action": "info"}),
                thought_signature=b"fixture-signature-B",
            ),
        ],
    )
    original = content.model_dump()
    if wrapped:

        class Wrapped:
            def model_dump(self, **_):
                return content.model_dump()

        response = SimpleNamespace(
            text="Inspecting the project.",
            function_calls=[SimpleNamespace(name="files", args={"action": "find"})],
            candidates=[SimpleNamespace(content=Wrapped())],
        )
    else:
        response = types.GenerateContentResponse(candidates=[types.Candidate(content=content)])
    parsed = GeminiClient.__new__(GeminiClient)._parse_response(response)
    assert parsed["text"] == "Inspecting the project."
    assert parsed["function_call"] == {"name": "files", "args": {"action": "find"}}
    assert isinstance(parsed["model_content"], types.Content)
    assert parsed["model_content"].model_dump() == original
    assert content.model_dump() == original
    if not wrapped:
        assert parsed["model_content"] is response.candidates[0].content


def test_text_only_model_content_is_also_kept_for_continuation():
    content = types.Content(role="model", parts=[types.Part(text="Done.")])
    response = types.GenerateContentResponse(candidates=[types.Candidate(content=content)])
    parsed = GeminiClient.__new__(GeminiClient)._parse_response(response)
    assert parsed["text"] == "Done."
    assert parsed["function_call"] is None
    assert parsed["model_content"] is response.candidates[0].content
