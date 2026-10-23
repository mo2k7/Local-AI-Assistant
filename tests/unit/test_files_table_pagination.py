"""Word/PowerPoint tables are paginated with the text (re-review N2).

After tables moved out of `text` (M8), the `tables` list was cut to max_chars with no
`truncated` flag and no continuation: a 60-row table read at max_chars=2000 returned
13 rows and claimed to be complete. Tables now count toward the page budget and a
`next` continuation resumes at the next row, so every row is reachable, once.
"""

import re
from pathlib import Path

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.contracts.types.result import Success

ROWS = 60


def _docx(path: Path) -> Path:
    from docx import Document

    document = Document()
    document.add_paragraph("Quarterly ledger. Every line item for the quarter follows.")
    table = document.add_table(rows=ROWS + 1, cols=4)
    for column, title in enumerate(("Invoice", "Customer", "Amount", "Status")):
        table.cell(0, column).text = title
    for row in range(1, ROWS + 1):
        for column, value in enumerate(
            (f"INV-{row:04}", f"Customer number {row}", f"{row * 17.5:.2f}", "paid")
        ):
            table.cell(row, column).text = value
    document.add_paragraph("Totals were reconciled with the bank statement.")
    document.save(path)
    return path


def _pptx(path: Path) -> Path:
    from pptx import Presentation
    from pptx.util import Inches

    deck = Presentation()
    slide = deck.slides.add_slide(deck.slide_layouts[5])
    slide.shapes.title.text = "Quarterly ledger"
    table = slide.shapes.add_table(ROWS + 1, 4, 0, Inches(1), Inches(9), Inches(5)).table
    for column, title in enumerate(("Invoice", "Customer", "Amount", "Status")):
        table.cell(0, column).text = title
    for row in range(1, ROWS + 1):
        for column, value in enumerate(
            (f"INV-{row:04}", f"Customer number {row}", f"{row * 17.5:.2f}", "paid")
        ):
            table.cell(row, column).text = value
    deck.save(path)
    return path


def _read(plugin: FilesPlugin, path: Path, **arguments) -> dict:
    result = plugin.execute({"action": "read", "path": str(path), **arguments})
    assert isinstance(result, Success), result
    return result.value


@pytest.mark.parametrize("build", [_docx, _pptx], ids=["docx", "pptx"])
def test_every_table_row_is_reachable_once(tmp_path: Path, build) -> None:
    path = build(tmp_path / f"ledger.{build.__name__[1:]}")
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    seen: list[str] = []
    page = _read(plugin, path, max_chars=2000)
    reads = 1
    while True:
        assert len(page["text"]) + sum(len(t) for t in page.get("tables", [])) <= 2000
        for table in page.get("tables", []):
            seen += re.findall(r"INV-\d{4}", table)
        if not page.get("next"):
            break
        assert page["truncated"] is True
        page = _read(plugin, path, **page["next"])
        reads += 1
        assert reads < 50
    assert reads > 1
    assert seen == [f"INV-{row:04}" for row in range(1, ROWS + 1)]  # all, in order, once


@pytest.mark.parametrize("build", [_docx, _pptx], ids=["docx", "pptx"])
def test_small_document_fits_one_read(tmp_path: Path, build) -> None:
    path = build(tmp_path / f"ledger.{build.__name__[1:]}")
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    result = _read(plugin, path)  # default max_chars=40000
    assert not result["truncated"] and "next" not in result
    assert len(result["tables"]) == 1
    assert len(re.findall(r"INV-\d{4}", result["tables"][0])) == ROWS
    assert "[Table 1]" in result["text"]


def test_block_pagination_property_every_budget() -> None:
    """For any budget: each page fits, and the pages concatenate back to the document."""
    from agent_host.adapters.tools.files.read.common import paginate_blocks

    header = ["| Invoice | Amount |", "| --- | --- |"]
    rows = [f"| INV-{i:04} | {i * 3.5:.2f} |" for i in range(1, 41)]
    blocks: list = ["Intro paragraph about the ledger.", header + rows, "Closing note.",
                    ["| A |", "| --- |", "| " + "x" * 300 + " |"]]
    expected_rows = [row for row in rows]
    for budget in (1, 2, 7, 13, 25, 60, 120, 333, 1000, 5000):
        arguments: dict = {"max_chars": budget}
        prose, table_rows, pieces = "", [], 0
        while True:
            page = paginate_blocks("docx", blocks, arguments)
            assert len(page["text"]) + sum(len(t) for t in page.get("tables", [])) <= budget
            pieces += 1
            assert pieces < 5000
            for table in page.get("tables", []):
                table_rows += table.split("\n")
            prose += page["text"]
            if "next" not in page:
                break
            assert page["truncated"]
            arguments = page["next"]
        joined = "\n".join(table_rows)
        if budget >= 60:  # Rows stay whole once a row fits on a page.
            found = [line for line in table_rows if line.startswith("| INV-")]
            assert found == expected_rows, budget
        assert joined.count("x") == 300, budget
        assert "Closing note." in prose.replace("\n", "") or budget < 13
