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

    def discard(self, request_id: str) -> None:
        """Drop a pending request (e.g. after a timeout) so it cannot leak."""
        fut = self._pending.pop(request_id, None)
        if fut is not None and not fut.done():
            fut.cancel()

    def cancel_all(self) -> None:
        for fut in self._pending.values():
            if not fut.done():
                fut.cancel()
        self._pending.clear()


class BackendOSActionClient:
    def __init__(self, send_request, registry: PendingRegistry, timeout: float = 30.0):
        self._send = send_request
        self._reg = registry
        self._timeout = timeout

    async def capture(self) -> Screenshot:
        rid, fut = self._reg.new()
        await self._send("capture", rid, {"request_id": rid})
        try:
            data = await asyncio.wait_for(fut, self._timeout)
        except asyncio.TimeoutError:
            self._reg.discard(rid)
            raise
        except asyncio.CancelledError:
            # Kill switch cancels pending op futures (registry.cancel_all).
            # That is an op-level abort, not task cancellation — surface it as
            # a normal error so `except Exception` recovery paths handle it.
            if fut.cancelled():
                raise RuntimeError("computer-use capture cancelled") from None
            raise
        if data.get("error"):
            return Screenshot(image_b64="", width_pt=0, height_pt=0)
        return Screenshot(
            image_b64=data.get("image_data", ""),
            width_pt=int(data.get("width_pt", 0)),
            height_pt=int(data.get("height_pt", 0)),
            ocr_text=data.get("ocr_text", ""),
            url=data.get("url", ""),
        )

    async def execute(self, action: dict) -> ExecResult:
        rid, fut = self._reg.new()
        await self._send("execute", rid, {"request_id": rid, "action": action})
        try:
            data = await asyncio.wait_for(fut, self._timeout)
        except asyncio.TimeoutError:
            self._reg.discard(rid)
            return ExecResult(ok=False, error="execute_timeout")
        except asyncio.CancelledError:
            if fut.cancelled():
                return ExecResult(ok=False, error="execute_cancelled")
            raise
        return ExecResult(ok=bool(data.get("ok")), error=data.get("error", ""))
