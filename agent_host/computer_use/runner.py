# agent_host/computer_use/runner.py
from agent_host.computer_use.session import ComputerUseSession


class ComputerUseRunner:
    def __init__(self, session_factory, emit):
        self._factory = session_factory
        self._emit = emit
        self._session = None

    def stop(self) -> None:
        if self._session is not None:
            self._session.stop()

    async def run(self, task: str) -> None:
        self._session = self._factory()
        async for event in self._session.run(task):
            await self._emit(event)
