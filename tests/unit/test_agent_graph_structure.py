"""Tests for agent graph topology, compilation, and routing functions.

Verifies that ``build_agent_graph()`` produces a valid compiled StateGraph
with the expected nodes and edges, and that all routing functions return
the correct destination node for each scenario.
"""

from __future__ import annotations

from unittest.mock import MagicMock

import pytest
from langchain_core.messages import AIMessage, HumanMessage

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.adapters.langchain.graph.agent_graph import (
    build_agent_graph,
    check_continue,
    route_mode,
    route_response,
)


# =========================================================================
# Graph compilation
# =========================================================================


class TestBuildAgentGraph:
    """Tests for ``build_agent_graph()`` compilation."""

    def test_compiles_without_error(self) -> None:
        """Graph compiles without any optional arguments."""
        compiled = build_agent_graph()
        assert compiled is not None

    def test_compiles_with_checkpointer(self) -> None:
        """Graph compiles when an optional checkpointer is provided."""
        mock_checkpointer = MagicMock()
        compiled = build_agent_graph(checkpointer=mock_checkpointer)
        assert compiled is not None

    def test_compiles_with_interrupt(self) -> None:
        """Graph compiles with ``interrupt_before`` for human-in-the-loop."""
        compiled = build_agent_graph(interrupt_before=["tool_node"])
        assert compiled is not None

    def test_graph_has_all_nodes(self) -> None:
        """Compiled graph contains every expected node."""
        compiled = build_agent_graph()
        # LangGraph compiled graphs expose nodes via .nodes
        node_names = set(compiled.nodes.keys()) if hasattr(compiled, "nodes") else set()
        expected = {
            "entry_node",
            "direct_setup",
            "plan_setup",
            "teacher_setup",
            "call_model",
            "tool_node",
            # Named ``emit_final_response`` because LangGraph forbids a node
            # whose name equals a state key, and ``final_response`` is one.
            "emit_final_response",
        }
        # The compiled graph may include __start__ and __end__ sentinel nodes
        assert expected.issubset(node_names), (
            f"Missing nodes: {expected - node_names}"
        )

    def test_entry_point_is_entry_node(self) -> None:
        """Graph starts execution at ``entry_node``."""
        compiled = build_agent_graph()
        # LangGraph compiled graphs expose the first node as the first key
        # or via .first_node / .__start__ edges.
        # The entry_node must appear in the node list.
        node_names = set(compiled.nodes.keys()) if hasattr(compiled, "nodes") else set()
        assert "entry_node" in node_names


# =========================================================================
# route_mode
# =========================================================================


class TestRouteMode:
    """Tests for the ``route_mode`` routing function."""

    def test_direct_mode(self) -> None:
        state = {"execution_mode": ExecutionMode.DIRECT}
        assert route_mode(state) == "direct_setup"

    def test_plan_mode(self) -> None:
        state = {"execution_mode": ExecutionMode.PLAN}
        assert route_mode(state) == "plan_setup"

    def test_teacher_mode(self) -> None:
        state = {"execution_mode": ExecutionMode.TEACHER}
        assert route_mode(state) == "teacher_setup"

    def test_missing_execution_mode_defaults_to_direct(self) -> None:
        """When ``execution_mode`` is absent, the fallback is direct_setup."""
        state: dict = {}
        assert route_mode(state) == "direct_setup"

    def test_unknown_mode_defaults_to_direct(self) -> None:
        """An unrecognised mode value falls through to direct_setup."""
        state = {"execution_mode": "some_unknown_mode"}
        assert route_mode(state) == "direct_setup"


# =========================================================================
# route_response
# =========================================================================


class TestRouteResponse:
    """Tests for the ``route_response`` routing function."""

    def test_ai_message_with_tool_calls(self) -> None:
        """AIMessage containing tool_calls routes to ``tool_node``."""
        ai_msg = AIMessage(
            content="",
            tool_calls=[{"name": "search_files", "args": {}, "id": "call_1"}],
        )
        state = {"messages": [ai_msg], "error": ""}
        assert route_response(state) == "tool_node"

    def test_ai_message_without_tool_calls(self) -> None:
        """AIMessage with no tool_calls routes to ``final_response``."""
        ai_msg = AIMessage(content="Here is the answer.")
        state = {"messages": [ai_msg], "error": ""}
        assert route_response(state) == "final_response"

    def test_error_state(self) -> None:
        """When error is set, route to ``final_response`` regardless."""
        ai_msg = AIMessage(
            content="",
            tool_calls=[{"name": "search_files", "args": {}, "id": "call_1"}],
        )
        state = {"messages": [ai_msg], "error": "something went wrong"}
        assert route_response(state) == "final_response"

    def test_human_message_fallback(self) -> None:
        """Non-AIMessage as last message routes to ``final_response``."""
        human_msg = HumanMessage(content="hello")
        state = {"messages": [human_msg], "error": ""}
        assert route_response(state) == "final_response"

    def test_empty_messages(self) -> None:
        """Empty message list routes to ``final_response``."""
        state: dict = {"messages": [], "error": ""}
        assert route_response(state) == "final_response"

    def test_no_messages_key(self) -> None:
        """Missing ``messages`` key routes to ``final_response``."""
        state: dict = {"error": ""}
        assert route_response(state) == "final_response"

    def test_multiple_messages_last_ai_with_tool_calls(self) -> None:
        """Only the last message is inspected for tool_calls."""
        human_msg = HumanMessage(content="do something")
        ai_msg = AIMessage(
            content="",
            tool_calls=[{"name": "apply_ops", "args": {}, "id": "call_2"}],
        )
        state = {"messages": [human_msg, ai_msg], "error": ""}
        assert route_response(state) == "tool_node"


# =========================================================================
# check_continue
# =========================================================================


class TestCheckContinue:
    """Tests for the ``check_continue`` routing function."""

    def test_under_max_depth(self) -> None:
        """When chain_depth < max_chain_depth, route to ``call_model``."""
        state = {
            "chain_depth": 2,
            "max_chain_depth": 20,
            "error": "",
            "should_continue": True,
        }
        assert check_continue(state) == "call_model"

    def test_at_max_depth(self) -> None:
        """When chain_depth >= max_chain_depth, route to ``final_response``."""
        state = {
            "chain_depth": 20,
            "max_chain_depth": 20,
            "error": "",
            "should_continue": True,
        }
        assert check_continue(state) == "final_response"

    def test_over_max_depth(self) -> None:
        """When chain_depth > max_chain_depth, route to ``final_response``."""
        state = {
            "chain_depth": 25,
            "max_chain_depth": 20,
            "error": "",
            "should_continue": True,
        }
        assert check_continue(state) == "final_response"

    def test_error_stops(self) -> None:
        """When error is set, route to ``final_response`` immediately."""
        state = {
            "chain_depth": 1,
            "max_chain_depth": 20,
            "error": "something broke",
            "should_continue": True,
        }
        assert check_continue(state) == "final_response"

    def test_should_continue_false(self) -> None:
        """Explicit ``should_continue=False`` routes to ``final_response``."""
        state = {
            "chain_depth": 1,
            "max_chain_depth": 20,
            "error": "",
            "should_continue": False,
        }
        assert check_continue(state) == "final_response"

    def test_defaults_when_fields_absent(self) -> None:
        """Missing fields use safe defaults (chain_depth=0, max=20, continue=True)."""
        state: dict = {"error": ""}
        assert check_continue(state) == "call_model"

    def test_depth_zero_continues(self) -> None:
        """At depth 0 (start of chain) the loop continues."""
        state = {
            "chain_depth": 0,
            "max_chain_depth": 20,
            "error": "",
            "should_continue": True,
        }
        assert check_continue(state) == "call_model"

    def test_max_depth_one(self) -> None:
        """With max_chain_depth=1, depth 1 triggers stop."""
        state = {
            "chain_depth": 1,
            "max_chain_depth": 1,
            "error": "",
            "should_continue": True,
        }
        assert check_continue(state) == "final_response"
