"""Projects (Session 4): agents check relevant past chats, never across a project boundary.

`search_past_chats` ranks past chats by relevance. A chat or run in project P searches P's chats
only; a normal chat searches normal chats only. The model can't choose the scope: it is the
caller's (a run's workspace, else its chat's signed project). The audit never gets the query.
"""

from __future__ import annotations

import base64
import json
from pathlib import Path

import pytest

from agent_host.adapters.tools.past_chats.plugin import PastChatsPlugin
from agent_host.audit_logger import _audit_arguments
from agent_host.contracts.types.projects import GENERAL_SCOPE, MemoryScope
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode
from agent_host.observability import set_request_context
from agent_host.system_prompt import build_system_prompt

_SCHEMA = Path(__file__).resolve().parents[2] / "schemas" / "search_past_chats.json"


@pytest.fixture
def memory(tmp_path, monkeypatch) -> MemoryManager:
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"s" * 32).decode("ascii"))
    return MemoryManager(tmp_path / "memory")


def _chat(memory: MemoryManager, title: str, project: str | None, *turns: str) -> str:
    session = memory.create_session(title=title, project_id=project)
    for index, text in enumerate(turns):
        memory.store.append_message(session.session_id, role="user" if index % 2 == 0 else "assistant",
                                    content=text, message_key=f"k{index}")
    return session.session_id


@pytest.fixture
def chats(memory: MemoryManager) -> dict[str, str]:
    return {
        "a_budget": _chat(memory, "Q3 budget review", "ledger-app",
                          "Let's review the Q3 marketing budget", "The marketing budget is $40k"),
        "a_other": _chat(memory, "Invoice export", "ledger-app", "Export the invoices to CSV", "Done"),
        "b_budget": _chat(memory, "Thesis budget", "thesis", "My research budget for the marketing study"),
        "g_budget": _chat(memory, "Holiday budget", None, "Plan a holiday marketing budget for the family"),
        "g_off": _chat(memory, "Private budget", None, "marketing budget secret plan"),
    }


def test_a_project_search_finds_its_own_relevant_chat_first_and_nothing_else(memory, chats) -> None:
    hits = memory.search_past_chats(scope=MemoryScope("ledger-app"), query="marketing budget")
    assert [hit["session_id"] for hit in hits] == [chats["a_budget"]]
    assert hits[0]["title"] == "Q3 budget review"
    assert "marketing budget" in hits[0]["snippet"].lower()


def test_another_project_and_normal_chats_are_never_searched(memory, chats) -> None:
    ids = {hit["session_id"] for hit in memory.search_past_chats(scope=MemoryScope("thesis"), query="marketing budget")}
    assert ids == {chats["b_budget"]}
    memory.set_session_mode(chats["g_off"], memory_mode=MemoryMode.OFF)
    general = {hit["session_id"] for hit in memory.search_past_chats(scope=GENERAL_SCOPE, query="marketing budget")}
    assert general == {chats["g_budget"]}


def test_the_current_chat_and_empty_queries_return_nothing(memory, chats) -> None:
    assert memory.search_past_chats(scope=MemoryScope("ledger-app"), query="marketing budget",
                                    exclude_session_id=chats["a_budget"]) == []
    assert memory.search_past_chats(scope=MemoryScope("ledger-app"), query="  ") == []


def test_more_relevant_chats_rank_first_and_the_limit_holds(memory) -> None:
    weak = _chat(memory, "Notes", "ledger-app", "budget")
    strong = _chat(memory, "Marketing budget plan", "ledger-app", "marketing budget for the launch campaign")
    hits = memory.search_past_chats(scope=MemoryScope("ledger-app"), query="marketing budget launch", limit=1)
    assert [hit["session_id"] for hit in hits] == [strong]
    assert weak != strong


# ---- the tool: the scope is the caller's ---------------------------------------------------


def _plugin(memory: MemoryManager, *, run_workspace: str | None = None, chat: str | None = None) -> PastChatsPlugin:
    return PastChatsPlugin(memory=memory,
                           run_for=lambda _request: (run_workspace, "task") if run_workspace else None,
                           session_for=lambda _request: chat)


def _search(plugin: PastChatsPlugin, **arguments) -> dict:
    set_request_context(correlation_id=None, request_id="req-1", method="prompt")
    result = plugin.execute(arguments)
    assert result.is_ok, result
    return result.unwrap()


def test_a_project_chat_searches_its_project(memory, chats) -> None:
    out = _search(_plugin(memory, chat=chats["a_other"]), query="marketing budget")
    assert out["scope"] == "project:ledger-app"
    assert [hit["title"] for hit in out["results"]] == ["Q3 budget review"]


def test_a_run_searches_its_workspaces_project(memory, chats) -> None:
    out = _search(_plugin(memory, run_workspace="thesis"), query="marketing budget")
    assert out["scope"] == "project:thesis"
    assert [hit["title"] for hit in out["results"]] == ["Thesis budget"]


def test_a_normal_chat_or_an_unknown_caller_searches_normal_chats(memory, chats) -> None:
    assert _search(_plugin(memory, chat=chats["g_budget"]), query="marketing budget")["scope"] == "general"
    out = _search(_plugin(memory), query="marketing budget")
    assert out["scope"] == "general"
    assert {hit["title"] for hit in out["results"]} <= {"Holiday budget", "Private budget"}


def test_the_model_cant_choose_the_scope(memory, chats) -> None:
    plugin = _plugin(memory, chat=chats["a_other"])
    set_request_context(correlation_id=None, request_id="req-1", method="prompt")
    assert plugin.execute({"query": "marketing budget", "scope": "project:thesis"}).is_err


def test_bad_arguments_fail(memory, chats) -> None:
    plugin = _plugin(memory, chat=chats["a_other"])
    set_request_context(correlation_id=None, request_id="req-1", method="prompt")
    for bad in ({}, {"query": ""}, {"query": "x" * 501}, {"query": "a", "limit": 0}, {"query": "a", "limit": 9}):
        assert plugin.execute(bad).is_err, bad


# ---- audit, schema, routing ----------------------------------------------------------------


def test_the_audit_gets_no_chat_text() -> None:
    audited = _audit_arguments("search_past_chats", {"query": "the Q3 marketing budget", "limit": 3})
    assert "marketing" not in json.dumps(audited)
    assert audited["limit"] == 3
    assert audited["query_chars"] == len("the Q3 marketing budget")
    assert set(audited) == {"limit", "query_sha256", "query_chars"}


def test_the_schema_and_routing_entry_exist() -> None:
    schema = json.loads(_SCHEMA.read_text(encoding="utf-8"))
    assert schema["required"] == ["query"] and schema["additionalProperties"] is False
    assert schema["properties"]["query"]["maxLength"] == 500
    tool = {"name": "search_past_chats", "description": schema["description"], "parameters": schema}
    prompt = build_system_prompt(tools=[tool])
    assert "`search_past_chats`" in prompt and "Used:" in prompt
