"""`files find` matches query words in any order, folds case and accents, and ranks
by token coverage, exact phrase and recency (Lane B I7, M11).

The old matcher compared the whole query as one substring, so 'handoff lane b' missed
`lane-b-handoff.md` and 'codex plan lane b' missed `2026-10-22-lane-b-codex.md`.
"""

import asyncio
import os
import random
import time
from pathlib import Path

import pytest

from agent_host.adapters.tools.files import spotlight as spotlight_module
from agent_host.adapters.tools.files.find import FileFinder
from agent_host.adapters.tools.files.query import query_tokens
from agent_host.adapters.tools.files.spotlight import SpotlightAdapter


class NoSpotlight:
    async def query(self, text, roots, limit):
        return []


class FixedSpotlight:
    def __init__(self, paths):
        self.paths = list(paths)

    async def query(self, text, roots, limit):
        return list(self.paths)


WORDS = (
    "alpha beta gamma delta notes report summary draft final budget meeting agenda "
    "travel photo scan receipt project spec design review backlog todo archive misc"
).split()


def _write(path: Path, text: str = "", *, age_days: float = 30) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text or f"contents of {path.name}\n")
    stamp = time.time() - age_days * 86400
    os.utime(path, (stamp, stamp))
    return path.resolve()


@pytest.fixture
def workspace(tmp_path: Path) -> Path:
    """A realistic owner tree: plans, handoffs, documents and ~1,500 distractors."""
    root = tmp_path / "root"
    rng = random.Random(7)
    for index in range(1500):
        folder = root / rng.choice(["Downloads", "Desktop", "Archive", "Projects/old"])
        name = "-".join(rng.sample(WORDS, 3)) + f"-{index}.{rng.choice(['txt', 'md', 'pdf'])}"
        _write(folder / name, f"{rng.choice(WORDS)} {rng.choice(WORDS)}\n", age_days=60)
    plans = root / "docs/superpowers/plans"
    _write(plans / "2026-10-22-lane-b-codex.md", "# Lane B plan\n", age_days=1)
    _write(plans / "2026-10-22-tools-shell-cu-speed/lane-b-handoff.md", "# Handoff\n", age_days=1)
    _write(root / "docs/HANDOFF.md", "# Handoff index\n", age_days=2)
    _write(root / "notes/HANDOFF.md", "# Handoff notes\n", age_days=2)
    docs = root / "Documents"
    _write(docs / "March Invoice.pdf", age_days=40)
    _write(docs / "invoice_2024_03.pdf", age_days=300)
    _write(docs / "Résumé - Muhammad.docx", age_days=20)
    _write(docs / "Tax Return 2023.pdf", age_days=200)
    _write(docs / "tax-return-2023-final.pdf", age_days=10)
    _write(docs / "cafe menu.txt", age_days=5)
    _write(docs / "notes.txt", "Reminder: the quarterly budget review is due Friday.\n")
    return root


async def _names(root: Path, query: str, *, spotlight=None, limit: int = 5) -> list[str]:
    finder = FileFinder([root], spotlight=spotlight or NoSpotlight())
    result = await finder.find({"query": query, "limit": limit})
    return [Path(row["path"]).name for row in result["results"]]


@pytest.mark.asyncio
@pytest.mark.parametrize("query", ["handoff lane b", "lane b handoff", "b handoff lane"])
async def test_word_order_is_irrelevant(workspace: Path, query: str) -> None:
    assert (await _names(workspace, query))[0] == "lane-b-handoff.md"


@pytest.mark.asyncio
async def test_tokens_may_match_the_folder_path(workspace: Path) -> None:
    assert (await _names(workspace, "codex plan lane b"))[0] == "2026-10-22-lane-b-codex.md"


@pytest.mark.asyncio
@pytest.mark.parametrize("query", ["invoice march", "march invoice", "MARCH  invoice"])
async def test_reordered_words_find_the_invoice(workspace: Path, query: str) -> None:
    assert (await _names(workspace, query))[0] == "March Invoice.pdf"


@pytest.mark.asyncio
async def test_exact_phrase_outranks_a_newer_partial_name(workspace: Path) -> None:
    names = await _names(workspace, "tax return 2023")
    assert names[:2] == ["Tax Return 2023.pdf", "tax-return-2023-final.pdf"]


@pytest.mark.asyncio
@pytest.mark.parametrize("query,expected", [
    ("resume", "Résumé - Muhammad.docx"),
    ("RÉSUMÉ muhammad", "Résumé - Muhammad.docx"),
    ("café", "cafe menu.txt"),
])
async def test_case_and_accents_are_folded(workspace: Path, query: str, expected: str) -> None:
    assert (await _names(workspace, query))[0] == expected


@pytest.mark.asyncio
@pytest.mark.parametrize("query", ["quarterly budget", "budget quarterly"])
async def test_content_words_match_in_any_order(workspace: Path, query: str) -> None:
    finder = FileFinder([workspace], spotlight=NoSpotlight())
    result = await finder.find({"query": query, "limit": 5, "extensions": ["txt"]})
    first = result["results"][0]
    assert Path(first["path"]).name == "notes.txt"
    assert "quarterly budget" in first["snippet"]


@pytest.mark.asyncio
async def test_recency_breaks_ties_within_a_tier(tmp_path: Path) -> None:
    older = _write(tmp_path / "a/budget report.txt", age_days=90)
    newer = _write(tmp_path / "b/budget report.txt", age_days=1)
    finder = FileFinder([tmp_path], spotlight=NoSpotlight())
    rows = (await finder.find({"query": "report budget"}))["results"]
    assert [row["path"] for row in rows] == [str(newer), str(older)]


@pytest.mark.asyncio
async def test_filler_words_do_not_hide_a_match(workspace: Path) -> None:
    assert (await _names(workspace, "my march invoice file"))[0] == "March Invoice.pdf"


def test_query_tokens_split_on_separators_and_fold() -> None:
    assert query_tokens("Lane-B_handoff.v2/Plan") == ["lane", "b", "handoff", "v2", "plan"]
    assert query_tokens("Résumé") == ["resume"]
    assert query_tokens("inv*ice? \"x\"") == ["inv", "ice", "x"]


@pytest.mark.asyncio
async def test_spotlight_query_is_an_and_of_per_token_predicates(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    captured: list[tuple] = []

    class Done:
        returncode = 0

        class stdout:
            @staticmethod
            async def readuntil(_separator):
                raise asyncio.IncompleteReadError(b"", None)

        async def wait(self):
            return 0

    async def fake_exec(*args, **kwargs):
        captured.append(args)
        return Done()

    monkeypatch.setattr(spotlight_module.asyncio, "create_subprocess_exec", fake_exec)
    await SpotlightAdapter().query("Invoice* march?", [tmp_path], 10)
    expression = captured[0][-1]
    assert expression.count("&&") == 1
    for token in ("invoice", "march"):
        assert f'kMDItemFSName == "*{token}*"cd' in expression
        assert f'kMDItemTextContent == "{token}*"cdw' in expression
    assert "?" not in expression and "**" not in expression


@pytest.mark.asyncio
async def test_spotlight_content_hits_rank_below_scanner_name_hits(tmp_path: Path) -> None:
    by_name = _write(tmp_path / "budget review.txt", age_days=30)
    by_content = _write(tmp_path / "minutes.txt", "the budget review happened", age_days=1)
    fuzzy = _write(tmp_path / "budgte reveiw.txt", age_days=1)
    finder = FileFinder([tmp_path], spotlight=FixedSpotlight([by_content, fuzzy]))
    rows = (await finder.find({"query": "budget review"}))["results"]
    assert [row["path"] for row in rows][0] == str(by_name)
