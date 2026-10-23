"""Fixture-based document readers and hostile/oversized input guards."""

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore


import os
from pathlib import Path

import pytest

from agent_host.adapters.tools.files import FilesPlugin
from agent_host.contracts.types.result import Failure, Success

FIXTURES = Path(__file__).parents[1] / "fixtures/files"


def read(plugin, path, **arguments):
    result = plugin.execute({"action": "read", "path": str(path), **arguments})
    assert isinstance(result, Success), result
    return result.value


@pytest.fixture
def reader(tmp_path):
    return FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[FIXTURES, tmp_path])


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
def test_reads_each_document_type(reader, filename, expected):
    result = read(reader, FIXTURES / filename)
    assert expected.casefold() in result["text"].casefold()
    assert result["kind"] and isinstance(result["truncated"], bool)


def test_office_tables_kept(reader):
    for filename in ("sample.docx", "sample.xlsx", "sample.pptx"):
        result = read(reader, FIXTURES / filename)
        assert "|" in "\n".join(result["tables"])
        assert "Amount" in result["text"]


def test_archive_listing_and_named_member(reader):
    result = read(reader, FIXTURES / "sample.zip")
    assert "inside.txt" in result["text"]
    assert "Archive reader" in read(reader, FIXTURES / "sample.zip", member="inside.txt")["text"]
    assert "Tar reader" in read(reader, FIXTURES / "sample.tar", member="inside.txt")["text"]


def test_huge_file_returns_info_not_text(reader, tmp_path):
    path = tmp_path / "huge.mp4"
    with path.open("wb") as stream:
        stream.truncate(2 * 1024**3)
    result = read(reader, path)
    assert result["info"]["size"] == 2 * 1024**3
    assert "too large" in result["message"].lower()
    assert not result["text"]


def test_encrypted_pdf_message(reader):
    assert "password-protected" in read(reader, FIXTURES / "encrypted.pdf")["message"]


def test_encrypted_zip_message(reader):
    assert "password-protected" in read(reader, FIXTURES / "encrypted.zip")["message"]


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


def test_pdf_page_selection(reader):
    first = read(reader, FIXTURES / "sample.pdf", page=1)
    assert first["pages"] == 2 and first["next"]["page"] == 2
    second = read(reader, FIXTURES / "sample.pdf", page=2)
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


def test_info_contains_required_metadata(reader):
    result = reader.execute({"action": "info", "path": str(FIXTURES / "sample.txt")})
    assert isinstance(result, Success)
    assert {"kind", "size", "created", "modified", "uti", "spotlight"} <= result.value.keys()


def test_archive_traversal_and_decompression_bomb_refused(reader):
    bad = read(reader, FIXTURES / "sample.zip", member="../secret.txt")
    assert "unsafe" in bad["message"].lower()
    bomb = read(reader, FIXTURES / "bomb.zip", member="bomb.txt")
    assert "limit" in bomb["message"].lower()


def test_non_regular_file_refused(reader, tmp_path):
    path = tmp_path / "fifo.txt"
    os.mkfifo(path)
    result = read(reader, path)
    assert "regular file" in result["message"]


def test_character_budget_includes_tables(reader):
    result = read(reader, FIXTURES / "sample.docx", max_chars=12)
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
