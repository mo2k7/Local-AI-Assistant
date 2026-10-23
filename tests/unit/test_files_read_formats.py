"""Reader format and payload quality (Lane B files M7, M8, M9, M16)."""

import bz2
import gzip
import lzma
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
