import pytest

from agent_host.core.services.response_delivery import AnswerDeliveryBuffer, needs_live_web_audit


@pytest.mark.parametrize("prompt", [
    "Hello", "Did you finish the initial task?", "Rewrite the previous message",
    "Recall Cedar Lantern using saved memory only", "Do not use tools. Explain recursion.",
    "A question with unclear intent", "Help me figure out a puzzle",
    "Recommend something from our conversation only", "Without tools, explain the weather",
    "Recommend a book but don't use any tools", "Suggest a title without browsing",
    "Use only our conversation to suggest a title", "Don’t use tools: summarize today’s news",
])
def test_local_conversation_does_not_need_a_second_model_call(prompt):
    assert not needs_live_web_audit(prompt)


@pytest.mark.parametrize("prompt", [
    "Which model tops the latest leaderboard?", "Recommend a restaurant",
    "Summarize today's news", "Who is the president?", "What is the current version?",
    "Any updates today?", "News about the railway", "What are the prices?",
    "How is the weather in Toronto?", "How are stocks doing?", "Search for trail maps",
    "Look up the bus timetable", "Read https://example.org/trails", "Which laptop is best?",
    "Suggest one museum in Porto", "Any recommendations for dinner?",
])
def test_explicit_external_requests_keep_audit(prompt):
    assert needs_live_web_audit(prompt)


def test_answer_arrives_before_completion_without_internal_prefix():
    buffer = AnswerDeliveryBuffer()
    assert buffer.push("FINAL_ANSWER_") == ""
    assert buffer.push("READY: Hello") == "Hello"
    assert buffer.push(" world") == " world"
    assert buffer.emitted == "Hello world"


@pytest.mark.parametrize("chunks", [["{", '"secret":123}'], ["`", '``json\n{"a":1}\n```']])
def test_structured_output_waits_for_complete_response_sanitization(chunks):
    buffer = AnswerDeliveryBuffer()
    assert all(buffer.push(chunk) == "" for chunk in chunks)
    assert buffer.emitted == ""


def test_unicode_chunks_preserve_exact_answer():
    buffer = AnswerDeliveryBuffer()
    assert "".join(buffer.push(chunk) for chunk in ["Hello", " 🌿", " — ", "こんにちは"]) == "Hello 🌿 — こんにちは"
