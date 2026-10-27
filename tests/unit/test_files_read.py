"""Fixture-based document readers and hostile/oversized input guards."""

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore


import os
import shutil
from pathlib import Path

import pytest

from agent_host.adapters.tools.files import FilesPlugin
from agent_host.contracts.types.result import Failure, Success

SOURCE_FIXTURES = Path(__file__).parents[1] / "fixtures/files"


def read(plugin, path, **arguments):
    result = plugin.execute({"action": "read", "path": str(path), **arguments})
    assert isinstance(result, Success), result
    return result.value


@pytest.fixture
def fixtures(tmp_path):
    # Tool reads must use owner data outside the install folder. Test setup may copy
    # tracked samples directly, but allowed_roots never lifts the install deny.
    return shutil.copytree(SOURCE_FIXTURES, tmp_path / "fixtures")


@pytest.fixture
def reader(tmp_path, fixtures):
    return FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])


@pytest.mark.parametrize(
    "filename, expected",
    [
        ("sample.txt", "Café reader"),
        ("sample.py", "print"),
        ("sample.pdf", "PDF reader"),
        ("sample.docx", "Document reader"),
        ("sample.xlsx", "Spreadsheet reader"),
        ("sample.pptx", "Slides reader"),
        ("sample.pages", "PDF reader"),
        ("sample.png", "READER"),
    ],
)
def test_reads_each_document_type(reader, fixtures, filename, expected, monkeypatch):
    # The PNG's cold Vision compile can outrun the worker's 90 s budget on a loaded machine (the
    # read then came back empty); this test is about each format's text, not that budget.
    from tests.unit.test_files_ocr_cold_start import patient_workers

    patient_workers(monkeypatch)
    result = read(reader, fixtures / filename)
    assert expected.casefold() in result["text"].casefold()
    assert result["kind"] and isinstance(result["truncated"], bool)


def test_office_tables_kept(reader, fixtures):
    # Each table is sent once: docx/pptx in `tables` (marked in the text), xlsx as the text.
    for filename in ("sample.docx", "sample.pptx"):
        result = read(reader, fixtures / filename)
        assert "|" in "\n".join(result["tables"]) and "Amount" in result["tables"][0]
        assert "[Table 1]" in result["text"]
    result = read(reader, fixtures / "sample.xlsx")
    assert "|" in result["text"] and "Amount" in result["text"]


def test_archive_listing_and_named_member(reader, fixtures):
    result = read(reader, fixtures / "sample.zip")
    assert "inside.txt" in result["text"]
    assert "Archive reader" in read(reader, fixtures / "sample.zip", member="inside.txt")["text"]
    assert "Tar reader" in read(reader, fixtures / "sample.tar", member="inside.txt")["text"]


def test_huge_file_returns_info_not_text(reader, tmp_path):
    path = tmp_path / "huge.mp4"
    with path.open("wb") as stream:
        stream.truncate(2 * 1024**3)
    result = read(reader, path)
    assert result["info"]["size"] == 2 * 1024**3
    assert "too large" in result["message"].lower()
    assert not result["text"]


def test_encrypted_pdf_message(reader, fixtures):
    assert "password-protected" in read(reader, fixtures / "encrypted.pdf")["message"]


def test_encrypted_zip_message(reader, fixtures):
    assert "password-protected" in read(reader, fixtures / "encrypted.zip")["message"]


def test_binary_unknown_returns_metadata(reader, tmp_path):
    path = tmp_path / "unknown.dmg"
    path.write_bytes(b"\0\xff\0" * 200)
    result = read(reader, path)
    assert result["info"]["size"] == 600
    assert not result["text"] and "binary" in result["message"].lower()


def test_paging_next_token(reader, tmp_path):
    path = tmp_path / "long.txt"
    content = "Café 😀 reader\n" * 100
    path.write_text(content)
    chunks = []
    arguments = {"max_chars": 21}
    while True:
        result = read(reader, path, **arguments)
        assert len(result["text"]) <= 21
        chunks.append(result["text"])
        if not result["truncated"]:
            break
        arguments = {**result["next"], "max_chars": 21}
    assert "".join(chunks) == content


def test_pdf_page_selection(reader, fixtures):
    first = read(reader, fixtures / "sample.pdf", page=1)
    assert first["pages"] == 2 and first["next"]["page"] == 2
    second = read(reader, fixtures / "sample.pdf", page=2)
    assert "Second page" in second["text"] and not second["truncated"]


def test_path_outside_roots_rejected(tmp_path):
    allowed = tmp_path / "allowed"
    allowed.mkdir()
    outside = tmp_path / "secret.txt"
    outside.write_text("private")
    (allowed / "link.txt").symlink_to(outside)
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[allowed])
    for path in (outside, allowed / "link.txt"):
        assert isinstance(plugin.execute({"action": "read", "path": str(path)}), Failure)


def test_info_contains_required_metadata(reader, fixtures):
    result = reader.execute({"action": "info", "path": str(fixtures / "sample.txt")})
    assert isinstance(result, Success)
    assert {"kind", "size", "created", "modified", "uti", "spotlight"} <= result.value.keys()


def test_archive_traversal_and_decompression_bomb_refused(reader, fixtures):
    bad = read(reader, fixtures / "sample.zip", member="../secret.txt")
    assert "unsafe" in bad["message"].lower()
    bomb = read(reader, fixtures / "bomb.zip", member="bomb.txt")
    assert "limit" in bomb["message"].lower()


def test_non_regular_file_refused(reader, tmp_path):
    path = tmp_path / "fifo.txt"
    os.mkfifo(path)
    result = read(reader, path)
    assert "regular file" in result["message"]


def test_character_budget_includes_tables(reader, fixtures):
    result = read(reader, fixtures / "sample.docx", max_chars=12)
    assert len(result["text"]) <= 12
    assert sum(len(table) for table in result.get("tables", [])) <= 12


def test_reader_subprocess_output_is_bounded():
    import sys
    from agent_host.adapters.tools.files.process import run_bounded
    from agent_host.contracts.types.errors import AdapterError

    with pytest.raises(AdapterError, match="output limit"):
        run_bounded([sys.executable, "-c", "print('x' * 20000)"], timeout=2, max_output=100)


def test_reader_subprocess_timeout_terminates_child():
    import sys
    import time
    from agent_host.adapters.tools.files.process import run_bounded
    from agent_host.contracts.types.errors import AdapterError

    started = time.monotonic()
    with pytest.raises(AdapterError, match="time limit"):
        run_bounded(
            [sys.executable, "-c", "import time; time.sleep(30)"], timeout=0.1, max_output=100
        )
    assert time.monotonic() - started < 2


@pytest.mark.parametrize("encoding", ["bz2", "bz2_codec", "zlib", "zip", "base64", "rot13"])
def test_binary_encoding_aliases_rejected_before_decoder(reader, tmp_path, monkeypatch, encoding):
    import codecs

    path = tmp_path / "compressed.txt"
    path.write_bytes(b"harmless fixture")
    monkeypatch.setattr(
        codecs, "getincrementaldecoder", lambda *_: pytest.fail("Unsafe decoder constructed")
    )
    result = reader.execute({"action": "read", "path": str(path), "encoding": encoding})
    assert isinstance(result, Failure)
    assert "Unsupported text encoding" in result.error.message


def test_text_encoding_alias_continuation_is_canonical(reader, tmp_path):
    path = tmp_path / "encoded.txt"
    path.write_text("Café 😀 reader")
    first = read(reader, path, encoding="UTF_8", max_chars=6)
    assert first["encoding"] == "utf-8"
    assert first["text"] + read(reader, path, **first["next"])["text"] == path.read_text()


@pytest.mark.parametrize("kind,limit", [
    ("docx", "rows"), ("docx", "columns"), ("docx", "cell"),
    ("pptx", "rows"), ("pptx", "columns"), ("pptx", "cell"),
    ("xlsx", "columns"), ("xlsx", "cell"),
    ("xlsx", "cell_escaping"),
])
def test_office_dimension_limits_disclose_unread_content(reader, tmp_path, kind, limit):
    rows, columns = (201 if limit == "rows" else 1), (51 if limit == "columns" else 1)
    value = "x" * 4001 if limit == "cell" else "last cell"
    if limit == "cell_escaping":
        value = "|" * 2001
    path = tmp_path / f"bounded.{kind}"
    if kind == "docx":
        from docx import Document
        document = Document()
        table = document.add_table(rows=rows, cols=columns)
        table.cell(rows - 1, columns - 1).text = value
        document.save(path)
    elif kind == "pptx":
        from pptx import Presentation
        from pptx.util import Inches
        document = Presentation()
        slide = document.slides.add_slide(document.slide_layouts[6])
        table = slide.shapes.add_table(rows, columns, 0, 0, Inches(8), Inches(4)).table
        table.cell(rows - 1, columns - 1).text = value
        document.save(path)
    else:
        from openpyxl import Workbook
        document = Workbook()
        document.active.cell(rows, columns, value)
        document.save(path)
        document.close()
    result = read(reader, path, max_chars=200000)
    assert result["truncated"], result
    assert result["omissions"] and "completely" in result["message"]
    assert any(limit.split("_")[0] in omission for omission in result["omissions"])
