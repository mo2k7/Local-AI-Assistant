"""Importing skills (zip, GitHub link) with a preview first, exporting, and removing."""

from __future__ import annotations

import asyncio
import io
import json
import stat
import zipfile
from pathlib import Path

import httpx
import pytest

from agent_host.adapters.skills.archive import pack_skill_zip, unpack_skill_zip
from agent_host.adapters.skills.github import GitHubRef, GitHubSkillFetcher, parse_github_url
from agent_host.composition import github_import_policy as github_policy
from agent_host.adapters.skills.library import FileSkillLibrary
from agent_host.adapters.skills.state_store import JsonSkillStateStore
from agent_host.adapters.tools.browse_web.security import URLSecurityViolation
from agent_host.contracts.ports.skills import SkillImportError
from agent_host.contracts.types.skills import SkillScope, SkillStatus
from agent_host.core.skills.service import SkillService

SKILL_MD = b"---\nname: lab-report\ndescription: Lab reports.\n---\nSteps\n"


def make_zip(entries: list[tuple[str, bytes]], *, links: frozenset[str] = frozenset(),
             encrypted: frozenset[str] = frozenset()) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in entries:
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.external_attr = ((0o120777 if name in links else 0o100644) << 16)
            archive.writestr(info, data)
    raw = bytearray(buffer.getvalue())
    if encrypted:  # zipfile clears flag bits on write: set "encrypted" in the central directory
        at = raw.find(b"PK\x01\x02")
        while at >= 0:
            raw[at + 8] |= 0x1
            at = raw.find(b"PK\x01\x02", at + 4)
    return bytes(raw)


UNSAFE = [
    pytest.param(make_zip([("lab-report/SKILL.md", SKILL_MD), ("../evil.sh", b"x")]), id="slip"),
    pytest.param(make_zip([("/etc/SKILL.md", SKILL_MD)]), id="absolute"),
    pytest.param(make_zip([("lab-report\\SKILL.md", SKILL_MD)]), id="backslash"),
    pytest.param(make_zip([("SKILL.md", SKILL_MD), ("link", b"/etc/hosts")],
                          links=frozenset({"link"})), id="symlink"),
    pytest.param(make_zip([("SKILL.md", SKILL_MD)] + [(f"f{i}.md", b"x") for i in range(64)]),
                 id="too-many-files"),
    pytest.param(make_zip([("SKILL.md", SKILL_MD), ("big.txt", b"x" * (256 * 1024 + 1))]),
                 id="file-too-large"),
    pytest.param(make_zip([("SKILL.md", SKILL_MD)]
                          + [(f"f{i}.txt", b"y" * (250 * 1024)) for i in range(17)]),
                 id="total-too-large"),
    pytest.param(make_zip([("lab-report/notes.md", b"x")]), id="no-skill-md"),
    pytest.param(make_zip([("SKILL.md", SKILL_MD)], encrypted=frozenset({"SKILL.md"})),
                 id="encrypted"),
    pytest.param(b"not a zip", id="not-a-zip"),
    pytest.param(make_zip([("SKILL.md", b"no frontmatter")]), id="bad-frontmatter"),
    pytest.param(make_zip([("a/SKILL.md", SKILL_MD), ("b/SKILL.md", SKILL_MD)]), id="two-roots"),
    pytest.param(make_zip([("SKILL.md", SKILL_MD), ("C:/x.md", b"x")]), id="drive-letter"),
]


@pytest.mark.parametrize("data", UNSAFE)
def test_zip_import_refuses_unsafe_archives(data: bytes) -> None:
    with pytest.raises(SkillImportError):
        unpack_skill_zip(data)


def test_zip_entries_without_file_type_bits_are_regular_files() -> None:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:  # writestr(str): 0o600, no type bits
        archive.writestr("lab-report/SKILL.md", SKILL_MD)
    assert unpack_skill_zip(buffer.getvalue()).name == "lab-report"
    fifo = make_zip([("SKILL.md", SKILL_MD)])
    raw = bytearray(fifo)
    at = raw.find(b"PK\x01\x02")
    raw[at + 38:at + 42] = (0o010644 << 16).to_bytes(4, "little")  # a FIFO's type bits
    with pytest.raises(SkillImportError):
        unpack_skill_zip(bytes(raw))


def test_zip_import_strips_one_top_folder_and_skips_mac_metadata() -> None:
    staged = unpack_skill_zip(make_zip([
        ("lab-report/SKILL.md", SKILL_MD), ("lab-report/scripts/run.sh", b"echo\n"),
        ("__MACOSX/lab-report/._SKILL.md", b"junk"), ("lab-report/.DS_Store", b"junk")]))
    assert staged.name == "lab-report" and staged.source == "zip"
    assert set(staged.files) == {"SKILL.md", "scripts/run.sh"}


@pytest.mark.parametrize(("url", "expected"), [
    ("https://github.com/anthropics/skills", GitHubRef("anthropics", "skills", None, "")),
    ("https://github.com/anthropics/skills/tree/main/skills/pdf",
     GitHubRef("anthropics", "skills", "main", "skills/pdf")),
    ("https://github.com/anthropics/skills/blob/main/skills/pdf/SKILL.md",
     GitHubRef("anthropics", "skills", "main", "skills/pdf")),
    ("https://github.com/o/r.git", GitHubRef("o", "r", None, "")),
    ("https://GitHub.com/o/r/", GitHubRef("o", "r", None, "")),
])
def test_github_url_parsing(url: str, expected: GitHubRef) -> None:
    assert parse_github_url(url) == expected


@pytest.mark.parametrize("url", [
    "http://github.com/o/r", "https://gitlab.com/o/r", "https://github.com.evil.com/o/r",
    "https://github.com/o/r?x=1", "https://user@github.com/o/r", "https://github.com:444/o/r",
    "https://github.com/o", "https://github.com/o/r/tree/main/../x",
    "https://github.com/o/r/tree/main/a%2Fb", "https://github.com/o/r/blob/main/README.md",
    "https://github.com/o/r#readme", "https://github.com/o/r/issues/1", "github.com/o/r", "",
])
def test_github_url_parsing_refuses(url: str) -> None:
    with pytest.raises(SkillImportError):
        parse_github_url(url)


SHA = "a" * 40


def _tree(*entries: tuple[str, str, int]) -> dict:
    return {"sha": "t" * 40, "truncated": False, "tree": [
        {"path": path, "type": "tree" if mode == "040000" else "blob", "mode": mode,
         "size": size} for path, mode, size in entries]}


def _fetcher(routes: dict[str, httpx.Response]) -> tuple[GitHubSkillFetcher, list[str]]:
    seen: list[str] = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(str(request.url))
        return routes.get(str(request.url), httpx.Response(404))

    def client() -> httpx.AsyncClient:
        return httpx.AsyncClient(transport=httpx.MockTransport(handler))

    return GitHubSkillFetcher(client_factory=client), seen


def _good_routes(tree: dict | None = None) -> dict[str, httpx.Response]:
    script = b"print('hi')\n"
    return {
        "https://api.github.com/repos/o/r": httpx.Response(200, json={"default_branch": "main"}),
        "https://api.github.com/repos/o/r/commits/main": httpx.Response(200, json={"sha": SHA}),
        f"https://api.github.com/repos/o/r/git/trees/{SHA}?recursive=1": httpx.Response(
            200, json=tree or _tree(("skills/lab-report", "040000", 0),
                                    ("skills/lab-report/SKILL.md", "100644", len(SKILL_MD)),
                                    ("skills/lab-report/scripts/x.py", "100755", len(script)),
                                    ("skills/other/SKILL.md", "100644", 10),
                                    ("README.md", "100644", 3))),
        f"https://raw.githubusercontent.com/o/r/{SHA}/skills/lab-report/SKILL.md":
            httpx.Response(200, content=SKILL_MD),
        f"https://raw.githubusercontent.com/o/r/{SHA}/skills/lab-report/scripts/x.py":
            httpx.Response(200, content=script),
    }


@pytest.mark.asyncio
async def test_github_fetch_builds_staged_skill() -> None:
    fetcher, seen = _fetcher(_good_routes())
    staged = await fetcher.fetch("https://github.com/o/r/tree/main/skills/lab-report")
    assert staged.name == "lab-report"
    assert dict(staged.files) == {"SKILL.md": SKILL_MD, "scripts/x.py": b"print('hi')\n"}
    assert staged.source == f"github:o/r/skills/lab-report@{SHA}"
    assert all(url.startswith(("https://api.github.com/", "https://raw.githubusercontent.com/"))
               for url in seen)


@pytest.mark.asyncio
async def test_github_fetch_refuses_hosts_outside_allowlist() -> None:
    routes = _good_routes()
    routes["https://api.github.com/repos/o/r/commits/main"] = httpx.Response(
        302, headers={"Location": "https://evil.example/steal"})
    fetcher, seen = _fetcher(routes)
    with pytest.raises(SkillImportError):
        await fetcher.fetch("https://github.com/o/r/tree/main/skills/lab-report")
    assert not any("evil.example" in url for url in seen)
    with pytest.raises(URLSecurityViolation):
        await github_policy("https://evil.example:443")
    await github_policy("https://api.github.com:443")
    await github_policy("https://raw.githubusercontent.com:443")


@pytest.mark.asyncio
@pytest.mark.parametrize("tree", [
    _tree(("s/SKILL.md", "120000", 9)),                   # a link
    _tree(("s/SKILL.md", "100644", 70), ("s/mod", "160000", 0)),  # a submodule
    {**_tree(("s/SKILL.md", "100644", 70)), "truncated": True},
    _tree(("s/SKILL.md", "100644", 70), ("s/big.bin", "100644", 300 * 1024)),
    _tree(("s/notes.md", "100644", 3)),                   # no SKILL.md
])
async def test_github_fetch_refuses_unsafe_trees(tree: dict) -> None:
    routes = _good_routes(tree)
    fetcher, _ = _fetcher(routes)
    with pytest.raises(SkillImportError):
        await fetcher.fetch("https://github.com/o/r/tree/main/s")


@pytest.mark.asyncio
async def test_github_fetch_refuses_a_download_larger_than_listed() -> None:
    routes = _good_routes()
    routes[f"https://raw.githubusercontent.com/o/r/{SHA}/skills/lab-report/scripts/x.py"] = \
        httpx.Response(200, content=b"x" * 5000)
    fetcher, _ = _fetcher(routes)
    with pytest.raises(SkillImportError):
        await fetcher.fetch("https://github.com/o/r/tree/main/skills/lab-report")


# ---- the service: preview, confirm, export, remove ------------------------------------


class _Clock:
    def __init__(self) -> None:
        self.mono = 0

    def wall_ms(self) -> int:
        return 1

    def monotonic_ms(self) -> int:
        return self.mono


class Env:
    def __init__(self, tmp_path: Path, fetcher=None) -> None:
        self.home = tmp_path / "home"
        self.global_dir = self.home / ".aiagent" / "skills"
        self.project = tmp_path / "proj"
        (self.project / ".aiagent" / "skills").mkdir(parents=True)
        self.clock = _Clock()
        self.library = FileSkillLibrary(self.global_dir, lambda: [self.project], cache_ttl_s=0,
                                        trash_dir=self.home / ".Trash")
        self.service = SkillService(self.library, JsonSkillStateStore(tmp_path / "s.json"),
                                    clock=self.clock, fetcher=fetcher)

    def entry(self, name: str, scope: SkillScope = SkillScope.GLOBAL):
        return next(e for e in self.service.entries()
                    if e.meta.name == name and e.meta.scope is scope)


@pytest.fixture
def env(tmp_path: Path) -> Env:
    return Env(tmp_path)


def _zip_skill(name: str = "lab-report", body: bytes = b"Steps\n") -> bytes:
    md = b"---\nname: " + name.encode() + b"\ndescription: Lab reports.\n---\n" + body
    return make_zip([(f"{name}/SKILL.md", md), (f"{name}/scripts/run.sh", b"echo\n")])


@pytest.mark.asyncio
async def test_import_preview_shows_content_before_saving(env: Env) -> None:
    preview = await env.service.import_preview(zip_data=_zip_skill())
    assert preview["name"] == "lab-report" and preview["replaces"] is False
    assert preview["skill_md"].startswith("---\nname: lab-report")
    assert {f["path"]: f["text"] for f in preview["files"]}["scripts/run.sh"] == "echo\n"
    assert preview["source"] == "zip" and preview["staging_id"].startswith("stage-")
    assert not env.global_dir.exists() or not any(env.global_dir.iterdir())


@pytest.mark.asyncio
async def test_import_with_an_unshowable_file_is_refused(env: Env) -> None:
    md = b"---\nname: lab-report\ndescription: Lab reports.\n---\nSteps\n"
    data = make_zip([("lab-report/SKILL.md", md), ("lab-report/logo.png", b"\x89PNG\x00\xff")])
    preview = await env.service.import_preview(zip_data=data)
    assert preview["approvable"] is False
    assert preview["problem"] == "logo.png can't be shown, so this skill can't be approved."
    with pytest.raises(SkillImportError):
        env.service.import_confirm(preview["staging_id"])
    assert not (env.global_dir / "lab-report").exists()


@pytest.mark.asyncio
async def test_import_confirm_installs_atomically_enabled(env: Env) -> None:
    preview = await env.service.import_preview(zip_data=_zip_skill())
    entry = env.service.import_confirm(preview["staging_id"])
    assert entry.status is SkillStatus.ENABLED and entry.meta.source == "zip"
    folder = env.global_dir / "lab-report"
    assert (folder / "scripts" / "run.sh").read_bytes() == b"echo\n"
    for path in folder.rglob("*"):
        mode = stat.S_IMODE(path.stat().st_mode)
        assert mode == (0o700 if path.is_dir() else 0o600)
    assert sorted(p.name for p in env.global_dir.iterdir()) == ["lab-report"]
    with pytest.raises(SkillImportError):  # a staging id works once
        env.service.import_confirm(preview["staging_id"])


@pytest.mark.asyncio
async def test_replace_moves_old_skill_to_trash(env: Env) -> None:
    first = await env.service.import_preview(zip_data=_zip_skill(body=b"OLD\n"))
    env.service.import_confirm(first["staging_id"])
    second = await env.service.import_preview(zip_data=_zip_skill(body=b"NEW\n"))
    assert second["replaces"] is True
    with pytest.raises(SkillImportError):
        env.service.import_confirm(second["staging_id"])
    third = await env.service.import_preview(zip_data=_zip_skill(body=b"NEW\n"))
    env.service.import_confirm(third["staging_id"], replace=True)
    assert (env.global_dir / "lab-report" / "SKILL.md").read_bytes().endswith(b"NEW\n")
    trashed = list((env.home / ".Trash").iterdir())
    assert len(trashed) == 1 and (trashed[0] / "SKILL.md").read_bytes().endswith(b"OLD\n")


@pytest.mark.asyncio
async def test_staging_expires_and_is_capped(env: Env) -> None:
    ids = [(await env.service.import_preview(zip_data=_zip_skill()))["staging_id"]
           for _ in range(5)]
    with pytest.raises(SkillImportError):  # only the newest 4 are kept
        env.service.import_confirm(ids[0])
    env.clock.mono = 10 * 60 * 1000 + 1
    with pytest.raises(SkillImportError):
        env.service.import_confirm(ids[-1])


@pytest.mark.asyncio
async def test_github_import_goes_through_the_fetcher(tmp_path: Path) -> None:
    fetcher, _ = _fetcher(_good_routes())
    env = Env(tmp_path, fetcher=fetcher)
    preview = await env.service.import_preview(
        github_url="https://github.com/o/r/tree/main/skills/lab-report")
    assert preview["source"] == f"github:o/r/skills/lab-report@{SHA}"
    entry = env.service.import_confirm(preview["staging_id"])
    assert entry.meta.source == preview["source"]
    without = Env(tmp_path / "x")
    with pytest.raises(SkillImportError):
        await without.service.import_preview(github_url="https://github.com/o/r")


def test_zip_roundtrip_export_import(env: Env) -> None:
    folder = env.global_dir / "alpha"
    (folder / "scripts").mkdir(parents=True)
    (folder / "SKILL.md").write_bytes(b"---\nname: alpha\ndescription: A.\n---\nBody\n")
    (folder / "scripts" / "run.sh").write_bytes(b"echo\n")
    filename, data = env.service.export(env.entry("alpha").meta.key)
    assert filename == "alpha.zip"
    staged = unpack_skill_zip(data)
    assert dict(staged.files) == {"SKILL.md": (folder / "SKILL.md").read_bytes(),
                                  "scripts/run.sh": b"echo\n"}
    assert pack_skill_zip("alpha", staged.files) == data  # deterministic


def test_remove_moves_global_skill_to_trash_and_refuses_project(env: Env) -> None:
    folder = env.global_dir / "alpha"
    folder.mkdir(parents=True)
    (folder / "SKILL.md").write_bytes(b"---\nname: alpha\ndescription: A.\n---\nBody\n")
    proj = env.project / ".aiagent" / "skills" / "beta"
    proj.mkdir()
    (proj / "SKILL.md").write_bytes(b"---\nname: beta\ndescription: B.\n---\nBody\n")
    env.service.remove(env.entry("alpha").meta.key)
    assert not folder.exists() and len(list((env.home / ".Trash").iterdir())) == 1
    with pytest.raises(SkillImportError):
        env.service.remove(env.entry("beta", SkillScope.PROJECT).meta.key)
    assert proj.exists()


def test_json_fixture_shapes_are_plain() -> None:
    # The preview is JSON-serializable as-is (it goes over IPC).
    staged = unpack_skill_zip(_zip_skill())
    assert json.dumps(sorted(staged.files))
    assert asyncio.iscoroutinefunction(SkillService.import_preview)
