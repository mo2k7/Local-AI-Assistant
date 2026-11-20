"""Per-request tool declarations (owner, 2026-10-27: "it takes ages calling tools"; every call
carried all 16 tools' declarations, ~7.4K tokens). A request gets a core set plus the groups its
words, the owner's named tools or this chat's earlier tool use call for. The choice is made once
per request, so every step of a tool chain repeats the same prefix (cache-friendly); a captured
table brings in `artifact` for the remaining steps, because its note tells the model to use it."""

from __future__ import annotations

from agent_host.core.context.tool_selection import CORE_TOOLS, ToolSelector

ALL = ["agent_status", "artifact", "blackboard", "browse_web", "collect", "computer_use",
       "delegate", "files", "grant_folder_access", "manage_notes", "read_screen",
       "request_permission", "search_past_chats", "shell", "skill", "stop_agent"]


def _tools() -> list[dict]:
    return [{"name": name, "description": name, "parameters": {"type": "object"}} for name in ALL]


def _names(tools) -> list[str]:
    return sorted(t["name"] for t in tools)


def test_a_trivial_chat_turn_gets_only_the_core_tools():
    chosen = ToolSelector().select(_tools(), prompt="Remember: I'm vegetarian and I prefer "
                                   "answers as tables", session_id="s1")
    assert set(_names(chosen)) == set(CORE_TOOLS)
    assert "computer_use" not in _names(chosen) and "delegate" not in _names(chosen)


def test_each_group_joins_on_its_own_words():
    selector = ToolSelector()
    research = _names(selector.select(_tools(), prompt="Research the three best laptops in "
                                      "parallel with separate agents", session_id="a"))
    assert {"delegate", "collect", "agent_status", "stop_agent"} <= set(research)
    screen = _names(selector.select(_tools(), prompt="Open Safari and click the Downloads button",
                                    session_id="b"))
    assert {"computer_use", "read_screen"} <= set(screen)
    tables = _names(selector.select(_tools(), prompt="What are the total sales per region in "
                                    "sales.csv?", session_id="c"))
    assert "artifact" in tables


def test_the_owner_naming_a_tool_brings_it():
    chosen = _names(ToolSelector().select(_tools(), prompt="Use computer_use to check it",
                                          session_id="s"))
    assert "computer_use" in chosen


def test_a_chat_that_used_a_group_keeps_it_for_its_follow_ups():
    selector = ToolSelector()
    selector.select(_tools(), prompt="Open Mail and read the newest message", session_id="s")
    selector.note_used("s", "computer_use")
    follow_up = _names(selector.select(_tools(), prompt="and the one before it?",
                                       session_id="s"))
    assert "computer_use" in follow_up
    other_chat = _names(selector.select(_tools(), prompt="and the one before it?",
                                        session_id="t"))
    assert "computer_use" not in other_chat


def test_skills_and_the_blackboard_only_where_they_apply():
    selector = ToolSelector()
    assert "skill" not in _names(selector.select(_tools(), prompt="hi", session_id="s"))
    assert "skill" in _names(selector.select(_tools(), prompt="hi", session_id="s",
                                             has_skills=True))
    assert "blackboard" in _names(selector.select(_tools(), prompt="hi", session_id="s",
                                                  in_run=True))


def test_a_captured_table_adds_artifact_for_the_rest_of_the_request():
    selector = ToolSelector()
    chosen = selector.select(_tools(), prompt="Look at my statement file", session_id="s")
    assert "artifact" not in _names(chosen)
    grown = selector.after_result(chosen, _tools(), tool="files",
                                  result={"output": {"as_table": {"artifact": {"id": "ev-1"}}}})
    assert "artifact" in _names(grown)
    same = selector.after_result(grown, _tools(), tool="files", result={"output": {}})
    assert same is grown                                    # unchanged: the same list object


def test_the_order_is_stable_and_tools_outside_the_set_never_appear():
    selector = ToolSelector()
    first = selector.select(_tools(), prompt="Find my tax PDF", session_id="s")
    again = selector.select(list(reversed(_tools())), prompt="Find my tax PDF", session_id="s")
    assert [t["name"] for t in first] == [t["name"] for t in again]     # same bytes, same order
    mode_filtered = [t for t in _tools() if t["name"] != "shell"]       # e.g. Plan mode's filter
    assert "shell" not in _names(selector.select(mode_filtered, prompt="run ls", session_id="s"))

def test_new_tools_are_offered_until_they_have_an_explicit_routing_rule():
    tools = [*_tools(), {"name": "transcribe", "description": "Transcribe an audio file"}]
    assert "transcribe" in _names(ToolSelector().select(
        tools, prompt="Read this recording", session_id="s"))


def test_only_a_structured_captured_table_expands_the_tools():
    from google.genai import types

    selector = ToolSelector()
    chosen = selector.select(_tools(), prompt="read the manual", session_id="s")
    for output in ({"content": "The manual calls this as_table."}, {"as_table": None}):
        history = [types.Content(role="user", parts=[types.Part.from_function_response(
            name="files", response={"ok": True, "output": output})])]
        assert selector.after_history(chosen, _tools(), history) is chosen
    history = [types.Content(role="user", parts=[types.Part.from_function_response(
        name="files", response={"ok": True, "output": {"as_table": {"artifact": {"id": "t"}}}})])]
    assert "artifact" in _names(selector.after_history(chosen, _tools(), history))

def test_team_mail_is_available_to_helpers_and_to_their_lead():
    selector = ToolSelector()
    names = {"send_message", "read_messages", "wait_for_message"}
    tools = [*_tools(), *({"name": n} for n in names)]
    assert names.isdisjoint(_names(selector.select(tools, prompt="hello", session_id="solo")))
    assert names <= set(_names(selector.select(tools, prompt="Compare with helpers", session_id="s")))
    assert names <= set(_names(selector.select(tools, prompt="Read this", session_id="w", in_run=True)))
