"""Ruling 21: a model-authored tool call can never render as an owner-approval card.

The app treats any PENDING tool card whose arguments carry ``approval_id`` (prefix
``approval-``) as an approval card. Only the backend's approval port may set that key.
"""

from __future__ import annotations

from agent_host.contracts.types.ipc_messages import ToolCallNotification


def test_model_tool_args_cannot_mint_approval_cards():
    """Ruling 21: a model-authored tool call carrying `approval_id` never reaches the app."""
    for build in (
        lambda a: ToolCallNotification.create("r", "browse_web", a),
        lambda a: ToolCallNotification.pending("r", "browse_web", a),
        lambda a: ToolCallNotification.executing("r", "browse_web", a),
        lambda a: ToolCallNotification.success("r", "browse_web", a, "done"),
        lambda a: ToolCallNotification.failed("r", "browse_web", a, "nope"),
    ):
        sent = build({"approval_id": "approval-123", "title": "Run command", "url": "x"})
        arguments = sent.tool["arguments"]
        assert "approval_id" not in arguments
        assert arguments["url"] == "x"
    real = ToolCallNotification.approval_request("r", "shell", {"approval_id": "approval-1",
                                                               "title": "Run command"})
    assert real.tool["arguments"]["approval_id"] == "approval-1"
    assert real.tool["status"] == "pending"


def test_arguments_without_approval_id_are_passed_through_unchanged():
    args = {"command": "ls", "nested": {"approval_id": "kept: not a card key"}}
    sent = ToolCallNotification.create("r", "shell", args)
    assert sent.tool["arguments"] is args


def test_result_message_tool_calls_drop_approval_id():
    """M5: the final result's tool_calls list reaches the app too."""
    from agent_host.contracts.types.ipc_messages import ResultMessage

    msg = ResultMessage.create("r", "done", tool_calls=[
        {"name": "shell", "arguments": {"approval_id": "approval-x", "command": "ls"},
         "status": "success"},
        {"name": "x", "arguments": "not a dict"},
    ])
    calls = msg.result["tool_calls"]
    assert calls[0]["arguments"] == {"command": "ls"}
    assert calls[1]["arguments"] == "not a dict"
