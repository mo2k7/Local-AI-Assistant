"""Reader format and payload quality (Lane B files M7, M8, M9, M16)."""

import bz2
import gzip
import lzma
import shutil
from pathlib import Path

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.contracts.types.result import Success

LOG = "".join(f"2026-10-22 12:{i % 60:02}:00 INFO request {i} served in {i % 97} ms\n"
              for i in range(3000))


@pytest.fixture
def reader(tmp_path: Path) -> FilesPlugin:
    return FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])


@pytest.fixture
def sample_files(tmp_path: Path) -> Path:
    # Real parser fixtures must be outside the always-blocked install folder.
    return Path(shutil.copytree(
        Path(__file__).parents[1] / "fixtures/files", tmp_path / "samples",
    ))


def _read(reader: FilesPlugin, path: Path, **arguments) -> dict:
    result = reader.execute({"action": "read", "path": str(path), **arguments})
    assert isinstance(result, Success), result
    return result.value


@pytest.mark.parametrize("suffix,compress", [
    (".gz", gzip.compress), (".bz2", bz2.compress), (".xz", lzma.compress),
])
def test_single_file_compressed_text_is_read(reader, tmp_path: Path, suffix, compress) -> None:
    path = tmp_path / f"server.log{suffix}"
    path.write_bytes(compress(LOG.encode()))
    first = _read(reader, path, max_chars=50000)
    assert first["text"].startswith("2026-10-22 12:00:00 INFO request 0 served")
    assert "message" not in first
    pieces, page = [first["text"]], first
    while page.get("next"):
        page = _read(reader, path, **page["next"])
        pieces.append(page["text"])
    assert "".join(pieces) == LOG


def test_compressed_bomb_is_refused(reader, tmp_path: Path) -> None:
    path = tmp_path / "zeros.txt.gz"
    path.write_bytes(gzip.compress(b"0" * (64 * 1024 * 1024), compresslevel=9))
    result = _read(reader, path)
    assert "limit" in result["message"].lower() and result["text"] == ""


def _quarterly_docx(path: Path) -> Path:
    from docx import Document

    document = Document()
    document.add_heading("Q3 operating review", 1)
    document.add_paragraph("Revenue grew in every region; details follow.")
    table = document.add_table(rows=4, cols=3)
    for row, values in enumerate([("Region", "Q2", "Q3"), ("EMEA", "1.2", "1.5"),
                                  ("APAC", "0.9", "1.1"), ("AMER", "2.0", "2.4")]):
        for column, value in enumerate(values):
            table.cell(row, column).text = value
    document.add_paragraph("Headcount stayed flat while support tickets fell 12%.")
    document.save(path)
    return path


def test_docx_tables_are_sent_once_with_a_position_marker(reader, tmp_path: Path) -> None:
    """Lane B files M8: each table was in both `text` and `tables` (2x payload)."""
    result = _read(reader, _quarterly_docx(tmp_path / "review.docx"))
    assert len(result["tables"]) == 1 and "| EMEA | 1.2 | 1.5 |" in result["tables"][0]
    assert "EMEA" not in result["text"]
    assert "[Table 1]" in result["text"]
    text = result["text"]
    assert text.index("Revenue grew") < text.index("[Table 1]") < text.index("Headcount")


def test_xlsx_sheet_is_sent_once(reader, tmp_path: Path) -> None:
    from openpyxl import Workbook

    workbook = Workbook()
    sheet = workbook.active
    sheet.append(["Invoice", "Customer", "Amount"])
    for index in range(1, 60):
        sheet.append([f"INV-{index:04}", f"Customer {index}", index * 10.5])
    path = tmp_path / "invoices.xlsx"
    workbook.save(path)
    result = _read(reader, path)
    assert "| INV-0059 | Customer 59 | 619.5 |" in result["text"]
    assert not result.get("tables")


def test_pptx_tables_are_sent_once(reader, tmp_path: Path) -> None:
    from pptx import Presentation
    from pptx.util import Inches

    deck = Presentation()
    slide = deck.slides.add_slide(deck.slide_layouts[5])
    slide.shapes.title.text = "Roadmap"
    table = slide.shapes.add_table(3, 2, 0, Inches(2), Inches(6), Inches(2)).table
    for row, values in enumerate([("Milestone", "Date"), ("Beta", "Nov"), ("GA", "Jan")]):
        for column, value in enumerate(values):
            table.cell(row, column).text = value
    path = tmp_path / "roadmap.pptx"
    deck.save(path)
    result = _read(reader, path)
    assert "| Beta | Nov |" in result["tables"][0]
    assert "Beta" not in result["text"] and "Roadmap" in result["text"]


def test_plain_reads_do_not_spawn_mdls(reader, tmp_path: Path, monkeypatch) -> None:
    """Lane B files M9: Spotlight metadata was fetched on every read but only used in
    messages; it is now fetched only when the result carries a message."""
    from agent_host.adapters.tools.files import info

    spawned: list[list[str]] = []
    real = info.run_bounded

    def counting(command, **kwargs):
        spawned.append(list(command))
        return real(command, **kwargs)

    monkeypatch.setattr(info, "run_bounded", counting)
    notes = tmp_path / "notes.md"
    notes.write_text("# Notes\nplain text\n")
    assert _read(reader, notes)["text"].startswith("# Notes")
    assert spawned == []
    huge = tmp_path / "huge.mov"
    with huge.open("wb") as handle:
        handle.truncate(300 * 1024 * 1024)
    result = _read(reader, huge)
    assert result["info"]["size"] == 300 * 1024 * 1024
    assert len(spawned) == 1 and spawned[0][0] == "/usr/bin/mdls"


def test_parser_worker_has_no_secrets_and_no_network(tmp_path: Path, monkeypatch) -> None:
    """Lane B files M10: parser workers inherited GOOGLE_API_KEY and had network."""
    import json
    import socket
    import sys

    from agent_host.adapters.tools.files.process import run_bounded

    monkeypatch.setenv("GOOGLE_API_KEY", "worker-must-not-see-this")
    listener = socket.socket()
    listener.bind(("127.0.0.1", 0))
    listener.listen(1)
    port = listener.getsockname()[1]
    code = (
        "import json, os, socket\n"
        "s = socket.socket(); s.settimeout(1)\n"
        f"try:\n    s.connect(('127.0.0.1', {port})); net = 'connected'\n"
        "except OSError as e:\n    net = type(e).__name__\n"
        "print(json.dumps({'env': sorted(os.environ), 'net': net}))\n"
    )
    try:
        output = run_bounded([sys.executable, "-c", code], timeout=10, max_output=65536,
                             isolate=True)
    finally:
        listener.close()
    report = json.loads(output)
    assert "GOOGLE_API_KEY" not in report["env"]
    assert not any(name.startswith("AI_AGENT_") for name in report["env"])
    assert report["net"] != "connected"


def test_isolated_worker_still_reads_every_format(reader, sample_files, monkeypatch) -> None:
    # A cold Vision compile for the PNG can outrun the worker's 90 s budget on a loaded machine
    # (the read then came back empty); this test is about isolation, not that budget.
    from tests.unit.test_files_ocr_cold_start import patient_workers

    patient_workers(monkeypatch)
    for name, expected in [("sample.pdf", "PDF reader"), ("sample.docx", "Document reader"),
                           ("sample.png", "READER"), ("sample.zip", "inside.txt")]:
        result = _read(reader, sample_files / name)
        assert expected.casefold() in result["text"].casefold(), (name, result)


def test_repetitive_real_docx_is_not_mistaken_for_a_bomb(reader, tmp_path: Path) -> None:
    """Lane B files M16: a 200x per-member ratio cap rejected real, repetitive Office
    parts (this form's document.xml compresses ~260x)."""
    import zipfile

    from docx import Document

    document = Document()
    document.add_paragraph("Consent form")
    for _ in range(20000):
        document.add_paragraph("Signature line ____________________")
    path = tmp_path / "form.docx"
    document.save(path)
    part = zipfile.ZipFile(path).getinfo("word/document.xml")
    assert part.file_size / part.compress_size > 200
    result = _read(reader, path)
    assert "message" not in result or "completely" not in result["message"]
    assert result["text"].startswith("Consent form")


def test_zip_ratio_bomb_still_refused(reader, sample_files) -> None:
    assert "limit" in _read(reader, sample_files / "bomb.zip")["message"].lower()


def test_read_result_names_its_file(reader, tmp_path: Path) -> None:
    """The read result carries its path so multi-file turns (and Shortcuts entities)
    know which file a text came from."""
    path = tmp_path / "notes.md"
    path.write_text("# Notes\n")
    assert _read(reader, path)["path"] == str(path.resolve())
