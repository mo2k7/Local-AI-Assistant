"""Unified file tool. Mutations are added behind owner approval in B6."""

import asyncio
import json
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from agent_host.adapters.tools.files.find import FileFinder, Scanner
from agent_host.contracts.ports.spotlight import SpotlightPort
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success


class FilesPlugin:
    name = "files"
    description = "Find, read and safely organize files inside allowed folders."

    def __init__(self, *, allowed_roots: Sequence[Path], spotlight: SpotlightPort | None = None,
                 scanner: Scanner | None = None, search_scan_limit: int = 20000):
        self.allowed_roots = tuple(root.expanduser().resolve() for root in allowed_roots)
        self.finder = FileFinder(self.allowed_roots, spotlight=spotlight, scanner=scanner,
                                 scan_limit=search_scan_limit)

    @property
    def input_schema(self) -> dict[str, Any]:
        return json.loads((Path(__file__).parents[4] / "schemas/files.json").read_text())

    def execute(self, arguments: Mapping[str, Any]) -> Result[dict[str, Any]]:
        try:
            if arguments.get("action") == "find":
                if not str(arguments.get("query", "")).strip():
                    raise ValueError("find requires a non-empty query")
                return Success(asyncio.run(self.finder.find(arguments)))
            raise ValueError("Unsupported files action")
        except (OSError, ValueError, KeyError, TypeError) as exc:
            return Failure(AgentError(ErrorCode.VALIDATION, str(exc), source="files"))

    def health_check(self) -> Result[bool]:
        return Success(True)
