# agent_host/computer_use/backend_os_client.py
import asyncio
import uuid

from agent_host.computer_use.types import Screenshot, ExecResult


class PendingRegistry:
    def __init__(self) -> None:
        self._pending: dict[str, asyncio.Future] = {}

    def new(self) -> tuple[str, asyncio.Future]:
        rid = uuid.uuid4().hex
        fut: asyncio.Future = asyncio.get_event_loop().create_future()
        self._pending[rid] = fut
        return rid, fut

    def resolve(self, request_id: str, value: dict) -> bool:
        fut = self._pending.pop(request_id, None)
        if fut is None or fut.done():
            return False
        fut.set_result(value)
        return True

    def cancel_all(self) -> None:
        for fut in self._pending.values():
            if not fut.done():
                fut.cancel()
        self._pending.clear()
