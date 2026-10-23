"""Unified file tool. Mutations are added behind owner approval in B6."""

import asyncio
import json
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from agent_host.adapters.tools.files.find import FileFinder, Scanner
from agent_host.adapters.tools._path_security import normalize_user_path
from agent_host.adapters.tools.files.info import file_info
from agent_host.adapters.tools.files.read import read_file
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
            if arguments.get("action") in {"read", "info"}:
                checked = normalize_user_path(str(arguments.get("path", "")),
                                              allowed_roots=self.allowed_roots, must_exist=True)
                if isinstance(checked, Failure):
                    return checked
                if arguments["action"] == "info":
                    return Success(file_info(checked.value))
                maximum = arguments.get("max_chars", 40000)
                if isinstance(maximum, bool) or not isinstance(maximum, int) or not 1 <= maximum <= 200000:
                    raise ValueError("max_chars must be between 1 and 200000")
                for field in ("page", "offset"):
                    value = arguments.get(field, 1 if field == "page" else 0)
                    if isinstance(value, bool) or not isinstance(value, int) or value < (1 if field == "page" else 0):
                        raise ValueError(f"Invalid {field}")
                read_arguments = {key: value for key, value in arguments.items()
                                  if key in {"page", "sheet", "byte_range", "max_chars",
                                             "member", "offset", "encoding"}}
                return Success(read_file(checked.value, read_arguments))
            raise ValueError("Unsupported files action")
        except (OSError, ValueError, LookupError, TypeError) as exc:
            return Failure(AgentError(ErrorCode.VALIDATION, str(exc), source="files"))

    def health_check(self) -> Result[bool]:
        return Success(True)
