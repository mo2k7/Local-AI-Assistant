"""The executor's Session 7 hooks: the effect journal and artifact capture (spec §11, §12).

``admit``/``settle`` record agent-run effects (intent before, receipt after; an interrupted
identical effect is held once so its outcome is checked first). ``transform`` turns a large
table that ``files read`` returned into an artifact the model works on exactly, reading the
rest of a table cut short through the files tool itself (``files_reader``). Neither ever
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
                 capture_enabled: Callable[[], bool] = lambda: True,
                 resolve_path: Callable[[str], str | None] = lambda raw: raw or None,
                 persist_allowed: Callable[[], bool] | None = None,
                 continue_read: Callable[[Mapping[str, Any]], Mapping[str, Any]] | None = None
                 ) -> None:
        self._journal, self._artifacts = journal, artifacts
        self._continue_read = continue_read
        self._scope_for, self._request_id = scope_for, request_id
        self._capture_enabled = capture_enabled
        self._resolve, self._persist_allowed = resolve_path, persist_allowed or identity_persists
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
        if not self._persist_allowed():
            return result            # a temporary or this-chat-only chat: nothing kept on disk
        try:
            resolved = self._resolve(str(arguments.get("path", "")))
            if not resolved:
                return result        # a table whose file can't be named can't be re-checked
            captured = capture_read(result, store=self._artifacts,
                                    scope=self._scope_for(self._request_id()),
                                    path_label=resolved[:1024], arguments=arguments,
                                    continue_read=self._continue_read)
        except Exception as exc:     # capture is an optimization: never break a read
            logger.warning("table capture skipped: %s", type(exc).__name__)
            return result
        if captured is None:
            return result
        self.captured += 1
        return captured.output


def files_reader(executor: Any) -> Callable[[Mapping[str, Any]], Mapping[str, Any]]:
    """The rest of a table read, one part at a time, through the executor's validation (the
    files schema) and the files tool's own path, blocked-set and sensitive-read checks, but
    not the hooks: a part is never captured or journaled on its own."""
    def read(arguments: Mapping[str, Any]) -> Mapping[str, Any]:
        return executor.execute_validated("files", executor.validate("files", arguments))
    return read


def identity_persists() -> bool:
    """Without a stored chat to consult: only a prompt whose own mode is ON may persist."""
    identity = current_prompt_identity()
    return identity is None or identity.memory_mode == "on"
