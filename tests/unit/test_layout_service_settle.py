"""LayoutService.settle() must always yield (the 2026-10-27 full-suite hang).

``asyncio.gather`` of futures that are all done completes without suspending. settle()
looped ``while self._background: await gather(...)``, so when a background task had finished
but its ``discard`` callback (scheduled with call_soon) had not run yet, the loop never
yielded and the callback never ran: one task spun at full CPU at backend shutdown.
"""

from __future__ import annotations

import asyncio
import threading
from typing import Any

from agent_host.core.workspace.service import LayoutService


async def _publish(_layout: Any) -> None:
    return None


def test_settle_returns_when_finished_work_still_has_its_callback_pending():
    outcome: list[str] = []

    async def scenario() -> None:
        service = LayoutService(runs=Any, memory=Any, hint=None, publish=_publish,  # type: ignore[arg-type]
                                clock=Any)  # type: ignore[arg-type]
        finished: asyncio.Future[None] = asyncio.get_running_loop().create_future()
        service._background.add(finished)  # type: ignore[arg-type]
        finished.add_done_callback(service._background.discard)
        finished.set_result(None)  # done; its discard is scheduled, not yet run
        await service.settle()
        outcome.append("settled")

    # A synchronous spin can't be timed out from its own loop: run it on another thread.
    worker = threading.Thread(target=asyncio.run, args=(scenario(),), daemon=True)
    worker.start()
    worker.join(timeout=5)
    assert not worker.is_alive(), "settle() spun without yielding"
    assert outcome == ["settled"]
