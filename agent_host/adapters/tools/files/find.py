"""Concurrent discovery with a single security and ranking boundary."""

import asyncio
import stat
from collections.abc import Mapping, Sequence
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Protocol

from agent_host.adapters.tools._path_security import default_blocked_set, normalize_user_path
from agent_host.adapters.tools.files.io import stat_nofollow
from agent_host.adapters.tools.files.query import NO_MATCH, NameMatch, QueryMatcher
from agent_host.adapters.tools.files.rank import rank_key
from agent_host.adapters.tools.files.scan import FileScanner, ScanHit
from agent_host.adapters.tools.files.sensitive import sensitive_read
from agent_host.adapters.tools.files.spotlight import SpotlightAdapter
from agent_host.contracts.ports.access import inside_any
from agent_host.contracts.ports.spotlight import SpotlightPort
from agent_host.contracts.ports.roots import BlockedSet
from agent_host.contracts.types.result import Success

PROJECT_SEARCH_NOTE = "Searched only this project's folders."


class Scanner(Protocol):
    async def query(self, text: str, *, limit: int, include_hidden: bool) -> list[ScanHit]: ...


class FileFinder:
    def __init__(
        self,
        roots: Sequence[Path],
        *,
        spotlight: SpotlightPort | None = None,
        scanner: Scanner | None = None,
        scan_limit: int = 20000,
        home: Path | None = None,
        blocked: BlockedSet | None = None,
    ):
        self._blocked = blocked if blocked is not None else default_blocked_set()
        self.roots = tuple(root.expanduser().resolve() for root in roots)
        self.home = (home if home is not None else Path.home()).expanduser().resolve()
        self.spotlight = spotlight if spotlight is not None else SpotlightAdapter()
        self.scanner = (
            scanner if scanner is not None
            else FileScanner(self.roots, max_entries=scan_limit, home=self.home, blocked=self._blocked)
        )

    async def find(self, arguments: Mapping[str, Any], *,
                   within: Sequence[str] | None = None) -> dict[str, Any]:
        """``within``: a project's own folders (slice B); only hits inside them are kept,
        before ranking and the limit. None searches every granted folder."""
        query = str(arguments["query"]).strip()
        matcher = QueryMatcher(query)
        if not matcher.tokens:
            raise ValueError("find needs a query with at least one letter or digit")
        limit = max(1, min(100, int(arguments.get("limit", 20))))
        hidden = bool(arguments.get("include_hidden", False))
        if within is not None and not within:
            return {"results": [], "notes": [PROJECT_SEARCH_NOTE]}
        searched = self.roots if within is None else tuple(Path(folder) for folder in within)
        sources = await asyncio.gather(
            self.spotlight.query(query, searched, max(200, limit * 5)),
            self.scanner.query(query, limit=max(500, limit * 5), include_hidden=hidden),
            return_exceptions=True,
        )
        notes: list[str] = [] if within is None else [PROJECT_SEARCH_NOTE]
        hits: list[ScanHit] = []
        spotlight, scanned = sources
        if isinstance(spotlight, BaseException):
            notes.append("Spotlight unavailable; showing local scanner results.")
        else:
            # Spotlight ANDs each word over name and content; whether the name itself
            # matched is decided below, so a content-only hit never outranks a name.
            hits.extend(ScanHit(path, content_match=True) for path in spotlight)
        if isinstance(scanned, BaseException):
            notes.append("Local scanner unavailable; showing Spotlight results.")
        else:
            hits.extend(scanned)
            scan_note = str(getattr(scanned, "note", ""))  # This call's own scan state.
            if scan_note:
                notes.append(scan_note)
        extensions = {str(ext).lower().lstrip(".") for ext in arguments.get("extensions", [])}
        after = arguments.get("modified_after")
        minimum = 0.0
        if after:
            parsed = datetime.fromisoformat(str(after).replace("Z", "+00:00"))
            minimum = parsed.replace(tzinfo=parsed.tzinfo or timezone.utc).timestamp()
        merged: dict[Path, tuple[dict[str, Any], bool]] = {}
        matches: dict[Path, NameMatch] = {}
        for hit in hits:
            checked = normalize_user_path(str(hit.path), allowed_roots=self.roots, must_exist=True,
                                          blocked=self._blocked)
            if not isinstance(checked, Success):
                continue
            path = checked.value
            if within is not None and not inside_any(str(path), list(within)):
                continue  # another folder: not this project's
            if FileScanner._path_has_noisy_components(path):
                continue
            relative = next(path.relative_to(r) for r in self.roots if path.is_relative_to(r))
            if not hidden and any(part.startswith(".") for part in relative.parts):
                continue
            if extensions and path.suffix.lower().lstrip(".") not in extensions:
                continue
            try:
                metadata = stat_nofollow(path)
            except OSError:
                continue
            if not stat.S_ISREG(metadata.st_mode) or metadata.st_mtime < minimum:
                continue
            row: dict[str, Any] = {
                "path": str(path),
                "kind": path.suffix.lower().lstrip(".") or "file",
                "size": metadata.st_size,
                "modified": metadata.st_mtime,
            }
            if path not in matches:
                parent = str(relative.parent) if str(relative.parent) != "." else ""
                matches[path] = matcher.match(path.name, parent)
            if sensitive_read(path, self.home):
                # Ruling 81b: a file that may hold secrets is listed by its name only:
                # no snippet, and no hit on its content (that would reveal it).
                if matches[path] is NO_MATCH:
                    continue
                merged[path] = row, False
                continue
            old = merged.get(path)
            if hit.snippet:
                row["snippet"] = hit.snippet[:240]
            elif old and old[0].get("snippet"):
                row["snippet"] = old[0]["snippet"]
            merged[path] = row, hit.content_match or bool(old and old[1])
        ordered = sorted(
            merged,
            key=lambda p: rank_key(
                p,
                matches[p],
                content_hit=merged[p][1],
                modified=merged[p][0]["modified"],
                folder_hint=str(arguments.get("folder_hint", "")),
            ),
        )
        return {"results": [merged[p][0] for p in ordered[:limit]], "notes": notes}
