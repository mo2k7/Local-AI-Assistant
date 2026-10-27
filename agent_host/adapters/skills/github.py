"""Import a skill from a GitHub link, under the same network rules as ``browse_web``.

The composition root injects the HTTP client: in the app it goes through the ``SSRFProxy``
(DNS over HTTPS, private and metadata addresses refused, byte, request and time budgets) with
a policy that admits only ``api.github.com`` and ``raw.githubusercontent.com``
(``agent_host.composition.github_import_client``). This module checks every URL and every
redirect against the same allowlist before sending. The commit is resolved first and every file is downloaded at that
exact commit, so the listing and the bytes can't come from different versions. Nothing is
written: the result is a staged skill the owner previews before saving.
"""

from __future__ import annotations

import json
import logging
import re
from collections.abc import Callable
from contextlib import AbstractAsyncContextManager
from dataclasses import dataclass
from typing import Any
from urllib.parse import quote, unquote, urlsplit

import httpx

from agent_host.adapters.skills.archive import safe_rel, stage_files
from agent_host.contracts.ports.skills import SkillImportError
from agent_host.contracts.types.skills import (
    MAX_FILE_BYTES, MAX_FILES, MAX_SKILL_BYTES, MAX_SKILL_MD_BYTES, StagedSkill,
)

logger = logging.getLogger(__name__)
ALLOWED_HOSTS = frozenset({"api.github.com", "raw.githubusercontent.com"})
_OWNER = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$")
_REPO = re.compile(r"^[A-Za-z0-9._-]{1,100}$")
_REF = re.compile(r"^[A-Za-z0-9._-]{1,200}$")
_SHA = re.compile(r"^[0-9a-f]{40}$")
_LISTING_BYTES = 4 * 1024 * 1024
_MAX_REDIRECTS = 3
_LINK_HELP = ("Link to a repository, a folder (…/tree/<branch>/<folder>) or a SKILL.md "
              "(…/blob/<branch>/<folder>/SKILL.md) on https://github.com.")


@dataclass(frozen=True)
class GitHubRef:
    owner: str
    repo: str
    ref: str | None
    path: str


def parse_github_url(url: str) -> GitHubRef:
    if not isinstance(url, str) or not url.strip() or len(url) > 2048:
        raise SkillImportError(_LINK_HELP)
    parts = urlsplit(url.strip())
    if parts.scheme.lower() != "https" or parts.netloc.lower() != "github.com":
        raise SkillImportError(_LINK_HELP)
    if parts.query or parts.fragment or re.search(r"%(2f|5c|00)", parts.path, re.I):
        raise SkillImportError(_LINK_HELP)
    raw = parts.path.strip("/")
    segments = [unquote(segment) for segment in raw.split("/")] if raw else []
    if any(not s or s in {".", ".."} or "\\" in s or any(ord(c) < 32 for c in s)
           for s in segments):
        raise SkillImportError(_LINK_HELP)
    if len(segments) < 2:
        raise SkillImportError(_LINK_HELP)
    owner, repo = segments[0], segments[1].removesuffix(".git")
    if not _OWNER.fullmatch(owner) or not _REPO.fullmatch(repo) or repo in {".", ".."}:
        raise SkillImportError(_LINK_HELP)
    rest = segments[2:]
    if not rest:
        return GitHubRef(owner, repo, None, "")
    if rest[0] == "tree" and len(rest) >= 2 and _REF.fullmatch(rest[1]):
        return GitHubRef(owner, repo, rest[1], "/".join(rest[2:]))
    if (rest[0] == "blob" and len(rest) >= 3 and rest[-1] == "SKILL.md"
            and _REF.fullmatch(rest[1])):
        return GitHubRef(owner, repo, rest[1], "/".join(rest[2:-1]))
    raise SkillImportError(_LINK_HELP)


def _allowed(url: str) -> bool:
    parts = urlsplit(url)
    return (parts.scheme == "https" and (parts.hostname or "").lower() in ALLOWED_HOSTS
            and parts.port in (None, 443) and not parts.username)


def is_github_host(url: str) -> bool:
    """For the proxy's policy: only GitHub's API and raw-file hosts."""
    return (urlsplit(url).hostname or "").lower() in ALLOWED_HOSTS


ClientFactory = Callable[[], AbstractAsyncContextManager[httpx.AsyncClient]]


class GitHubSkillFetcher:
    """``client_factory`` comes from the composition root (the SSRF-proxied client)."""

    def __init__(self, *, client_factory: ClientFactory) -> None:
        self._client_factory = client_factory

    async def fetch(self, url: str) -> StagedSkill:
        ref = parse_github_url(url)
        base = f"https://api.github.com/repos/{ref.owner}/{ref.repo}"
        try:
            async with self._client_factory() as client:
                branch = ref.ref
                if branch is None:
                    branch = str((await self._json(client, base)).get("default_branch") or "")
                    if not _REF.fullmatch(branch):
                        raise SkillImportError("GitHub didn't name the default branch.")
                commit = await self._json(client, f"{base}/commits/{quote(branch, safe='')}")
                sha = str(commit.get("sha") or "")
                if not _SHA.fullmatch(sha):
                    raise SkillImportError("GitHub didn't return a commit for that link.")
                tree = await self._json(client, f"{base}/git/trees/{sha}?recursive=1")
                wanted = self._select(tree, ref.path)
                files: dict[str, bytes] = {}
                prefix = f"{ref.path}/" if ref.path else ""
                for rel, size in wanted:
                    raw_url = (f"https://raw.githubusercontent.com/{ref.owner}/{ref.repo}/{sha}/"
                               f"{quote(prefix + rel)}")
                    data = await self._get(client, raw_url, limit=size)
                    if len(data) != size:
                        raise SkillImportError(f"{rel} didn't match its listed size.")
                    files[rel] = data
        except SkillImportError:
            raise
        except Exception as exc:  # network, proxy policy, TLS, timeouts
            logger.warning("GitHub skill import failed (%s)", type(exc).__name__)
            raise SkillImportError("Couldn't reach GitHub. Check the link and try again.") \
                from None
        source = f"github:{ref.owner}/{ref.repo}" + (f"/{ref.path}" if ref.path else "") + \
            f"@{sha}"
        return stage_files(files, source)

    @staticmethod
    def _select(tree: dict[str, Any], path: str) -> list[tuple[str, int]]:
        if tree.get("truncated"):
            raise SkillImportError("That repository is too large to list; link to a smaller one.")
        items = tree.get("tree")
        if not isinstance(items, list):
            raise SkillImportError("GitHub didn't return the folder's files.")
        prefix = f"{path}/" if path else ""
        wanted: list[tuple[str, int]] = []
        total = 0
        for item in items:
            if not isinstance(item, dict) or not isinstance(item.get("path"), str):
                continue
            full = item["path"]
            if prefix and not full.startswith(prefix):
                continue
            rel = full[len(prefix):]
            kind, mode = item.get("type"), item.get("mode")
            if kind == "tree":
                continue
            if mode == "120000":
                raise SkillImportError("Skills can't contain links.")
            if kind == "commit" or mode == "160000":
                raise SkillImportError("Skills can't contain submodules.")
            if kind != "blob":
                raise SkillImportError(f"{rel[:80]} isn't a regular file.")
            if rel.rsplit("/", 1)[-1] == ".DS_Store":
                continue
            safe_rel(rel)
            size = item.get("size")
            if isinstance(size, bool) or not isinstance(size, int) or size < 0:
                raise SkillImportError("GitHub didn't list a file's size.")
            limit = MAX_SKILL_MD_BYTES if rel == "SKILL.md" else MAX_FILE_BYTES
            if size > limit:
                raise SkillImportError(f"{rel} is larger than {limit // 1024} KB.")
            total += size
            wanted.append((rel, size))
        if not any(rel == "SKILL.md" for rel, _ in wanted):
            raise SkillImportError("No SKILL.md in that folder.")
        if len(wanted) > MAX_FILES:
            raise SkillImportError(f"A skill can hold at most {MAX_FILES} files.")
        if total > MAX_SKILL_BYTES:
            raise SkillImportError("A skill can hold at most 4 MB.")
        return sorted(wanted)

    async def _json(self, client: httpx.AsyncClient, url: str) -> dict[str, Any]:
        body = await self._get(client, url, limit=_LISTING_BYTES)
        try:
            value = json.loads(body)
        except ValueError:
            raise SkillImportError("GitHub sent something unexpected.") from None
        if not isinstance(value, dict):
            raise SkillImportError("GitHub sent something unexpected.")
        return value

    async def _get(self, client: httpx.AsyncClient, url: str, *, limit: int) -> bytes:
        for _ in range(_MAX_REDIRECTS + 1):
            if not _allowed(url):
                raise SkillImportError("GitHub sent the import somewhere else, so it stopped.")
            async with client.stream("GET", url, headers={
                    "Accept": "application/vnd.github+json, application/octet-stream",
                    "User-Agent": "AIAgent-skill-import"}) as response:
                if response.status_code in (301, 302, 303, 307, 308):
                    location = response.headers.get("location", "")
                    url = str(httpx.URL(url).join(location))
                    continue
                if response.status_code == 404:
                    raise SkillImportError("Not found on GitHub. Check the link (private "
                                           "repositories can't be imported).")
                if response.status_code in (403, 429):
                    raise SkillImportError("GitHub's rate limit was reached; try again later.")
                if response.status_code != 200:
                    raise SkillImportError(f"GitHub answered {response.status_code}.")
                chunks: list[bytes] = []
                received = 0
                async for chunk in response.aiter_bytes():
                    received += len(chunk)
                    if received > limit:
                        raise SkillImportError("A file was larger than GitHub listed.")
                    chunks.append(chunk)
                return b"".join(chunks)
        raise SkillImportError("GitHub redirected too many times.")
