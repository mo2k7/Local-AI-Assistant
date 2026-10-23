"""Note images were half-removed (Lane B files M14): the generator and the Swift
renderer are gone, so old `note-image://` markers showed as raw links and the
backend still served notes.get_image. Markers are stripped for display and the
handler is retired; stored image rows are left untouched (owner data)."""

import asyncio
import json
from types import SimpleNamespace

from agent_host.contracts.types.ipc_messages import IncomingRequest
from agent_host.core.use_cases.manage_notes import NotesUseCases


class Client:
    address = "c"

    def __init__(self) -> None:
        self.sent: list[bytes] = []

    async def send(self, payload: bytes) -> None:
        self.sent.append(payload)


def _use_cases(notes: list[dict]) -> NotesUseCases:
    async def run_blocking(*, func, args=(), kwargs=None, **_ignored):
        return func(*args, **(kwargs or {}))

    async def refresh(*_a, **_k):
        return None

    memory = SimpleNamespace(list_notes=lambda session_id, limit=200: notes)
    return NotesUseCases(memory_manager=memory, ipc_bridge=None, run_blocking=run_blocking,
                         db_timeout_seconds=1, broadcast_session_refresh=refresh)


def test_notes_list_strips_retired_image_markers() -> None:
    notes = [{
        "note_id": "n1",
        "content": "## Diagram\nSee below.\n![Water cycle](note-image://abc123)\nAfter the image.",
    }, {"note_id": "n2", "content": "![logo](https://example.com/logo.png) stays"}]
    client = Client()
    asyncio.run(_use_cases(notes).handle_list(
        IncomingRequest(id="r1", method="notes.list", params={"session_id": "s1"}), client
    ))
    listed = json.loads(json.loads(client.sent[0])["result"]["content"])
    assert listed[0]["content"] == "## Diagram\nSee below.\nAfter the image."
    assert listed[1]["content"] == "![logo](https://example.com/logo.png) stays"


def test_notes_get_image_is_retired() -> None:
    from pathlib import Path

    assert not hasattr(NotesUseCases, "handle_get_image")
    repo = Path(__file__).resolve().parents[2]
    assert '"notes.get_image"' not in (repo / "agent_host/main.py").read_text()
    assert '"notes.get_image"' not in (repo / "ui/AIAgentUI/IPC/IPCClient.swift").read_text()
