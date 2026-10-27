"""The executor's Session 7 hooks: the effect journal and artifact capture (spec §11, §12).

``admit``/``settle`` record agent-run effects (intent before, receipt after; an interrupted
identical effect is held once so its outcome is checked first). ``transform`` turns a large
table that ``files read`` returned into an artifact the model works on exactly. Neither ever
grants or refuses access: authorization stays in the tools.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Mapping
from typing import Any

from agent_host.contracts.types.accounting import current_prompt_identity
from agent_host.core.execution.artifacts import ArtifactStore, capture_read
from agent_host.core.execution.effects import Admission, EffectJournal

logger = logging.getLogger(__name__)


class ToolHooks:
    def __init__(self, *, journal: EffectJournal | None, artifacts: ArtifactStore | None,
                 scope_for: Callable[[str], str], request_id: Callable[[], str],
                 capture_enabled: Callable[[], bool] = lambda: True) -> None:
        self._journal, self._artifacts = journal, artifacts
        self._scope_for, self._request_id = scope_for, request_id
        self._capture_enabled = capture_enabled
        self.captured = 0

    def admit(self, tool: str, arguments: Mapping[str, Any]) -> Admission | None:
        if self._journal is None:
            return None
        return self._journal.admit(tool, arguments)

    def settle(self, admission: Admission | None, *, ok: bool, result: Any) -> None:
        if self._journal is not None and admission is not None:
            self._journal.settle(admission, ok=ok, result=result)

    def transform(self, tool: str, arguments: Mapping[str, Any], result: dict[str, Any]
                  ) -> dict[str, Any]:
        if (tool != "files" or arguments.get("action") != "read" or self._artifacts is None
                or not result.get("ok") or not self._capture_enabled()):
            return result
        identity = current_prompt_identity()
        if identity is not None and identity.memory_mode == "off":
            return result            # a temporary chat leaves nothing on disk
        try:
            captured = capture_read(result, store=self._artifacts,
                                    scope=self._scope_for(self._request_id()),
                                    path_label=str(arguments.get("path", "table"))[:1024])
        except Exception as exc:     # capture is an optimization: never break a read
            logger.warning("table capture skipped: %s", type(exc).__name__)
            return result
        if captured is None:
            return result
        self.captured += 1
        return captured.output
