"""docs/skills-inbox-protocol.md, tests/fixtures/skills_inbox/ and the code stay in sync."""

from __future__ import annotations

import io
import json
import re
import zipfile
from pathlib import Path

import pytest

from agent_host.adapters.skills.library import FileSkillLibrary
from agent_host.adapters.skills.state_store import JsonSkillStateStore
from agent_host.core.skills.service import SkillService
from agent_host.core.use_cases.manage_skills import SKILL_METHODS

_ROOT = Path(__file__).resolve().parents[2]
_DOC = _ROOT / "docs" / "skills-inbox-protocol.md"
_FIXTURES = _ROOT / "tests" / "fixtures" / "skills_inbox"


def _section(heading: str) -> str:
    text = _DOC.read_text(encoding="utf-8")
    return text.split(heading, 1)[1].split("\n#", 1)[0]


def _table_fields(heading: str, table: int = 0) -> list[str]:
    """Backticked first-column names of the ``table``-th table under ``heading``."""
    tables = re.split(r"\n\n(?=\|)", _section(heading))[1:]
    return re.findall(r"^\| `([a-z_.]+)` \|", tables[table], flags=re.MULTILINE)


def _fixture(name: str) -> dict:
    return json.loads((_FIXTURES / name).read_text(encoding="utf-8"))


class _Clock:
    def wall_ms(self) -> int:
        return 1793059200000

    def monotonic_ms(self) -> int:
        return 0


@pytest.fixture
def service(tmp_path: Path) -> SkillService:
    project = tmp_path / "chem-lab"
    folder = project / ".aiagent" / "skills" / "lab-report"
    (folder / "scripts").mkdir(parents=True)
    (folder / "SKILL.md").write_text(
        "---\nname: lab-report\ndescription: Use when writing a lab report.\n"
        "modes: [research, assistant]\n---\nSteps.\n")
    (folder / "scripts" / "check.sh").write_text("echo ok\n")
    library = FileSkillLibrary(tmp_path / "home" / ".aiagent" / "skills", lambda: [project],
                               cache_ttl_s=0, trash_dir=tmp_path / "Trash")
    return SkillService(library, JsonSkillStateStore(tmp_path / "s.json"), clock=_Clock())


def test_skills_inbox_protocol_doc_lists_exactly_the_fields(service: SkillService) -> None:
    [entry] = service.entries()
    wire = entry.to_wire()
    assert _table_fields("### 1.5 `SkillEntry`") == list(wire)
    assert list(_fixture("skill_entry.json")) == list(wire)
    review = service.review(entry.meta.key)
    assert _table_fields("### 1.6 `SkillReview`") == list(review)
    assert list(_fixture("skill_review.json")) == list(review)
    assert _table_fields("### 1.6 `SkillReview`", table=1) == list(review["files"][0])
    assert all(list(item) == list(review["files"][0])
               for item in _fixture("skill_review.json")["files"])


@pytest.mark.asyncio
async def test_import_preview_fields_match_the_doc(service: SkillService) -> None:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr("x/SKILL.md", "---\nname: x\ndescription: X.\n---\nBody\n")
    preview = await service.import_preview(zip_data=buffer.getvalue())
    assert _table_fields("### 1.7 `ImportPreview`") == list(preview)
    assert list(_fixture("skill_import_preview.json")) == list(preview)


def test_skill_methods_and_prompt_params_match_the_doc() -> None:
    methods = re.findall(r"^\| `(skill\.[a-z_]+)` \|", _section("### 1.4 Requests"),
                         flags=re.MULTILINE)
    assert tuple(methods) == SKILL_METHODS
    assert _table_fields("### 1.3 Prompt params") == ["skill_mode", "skills", "workspace_id"]
    event = _fixture("skill_changed_event.json")
    assert event["system"]["domain"] == "skill" and event["system"]["action"] == "changed"
    assert list(event["system"]["payload"]) == ["keys"]
    assert '"domain": "skill", "action": "changed"' in _section("### 1.8 Events")
