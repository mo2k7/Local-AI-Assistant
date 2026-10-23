"""PDFs encrypted with only an owner password open without a password (Lane B I4).

Bank statements, e-books and government forms commonly restrict printing/copying
with an owner password but an empty user password. pypdf can decrypt them with "",
but `files read` refused them as password-protected (a regression from the old
reader). A real user password must still be refused.
"""

from pathlib import Path

import pytest
from pypdf import PdfReader, PdfWriter

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.contracts.types.result import Success

FIXTURES = Path(__file__).parents[1] / "fixtures/files"


def _statement(path: Path, *, user_password: str, algorithm: str, pages: int = 3) -> Path:
    writer = PdfWriter()
    source = PdfReader(str(FIXTURES / "sample.pdf"))
    for _ in range(pages):
        writer.add_page(source.pages[0])
    writer.encrypt(user_password=user_password, owner_password="bank-owner-secret",
                   algorithm=algorithm, permissions_flag=0)
    with path.open("wb") as handle:
        writer.write(handle)
    return path


@pytest.fixture
def reader(tmp_path: Path) -> FilesPlugin:
    return FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])


def _read(reader: FilesPlugin, path: Path, **arguments) -> dict:
    result = reader.execute({"action": "read", "path": str(path), **arguments})
    assert isinstance(result, Success), result
    return result.value


@pytest.mark.parametrize("algorithm", ["RC4-40", "RC4-128", "AES-128", "AES-256"])
def test_owner_password_only_pdf_reads_normally(reader, tmp_path: Path, algorithm: str):
    path = _statement(tmp_path / f"statement-{algorithm}.pdf", user_password="",
                      algorithm=algorithm)
    assert PdfReader(str(path)).is_encrypted
    result = _read(reader, path)
    assert "message" not in result, result.get("message")
    assert "PDF reader" in result["text"]
    assert result["pages"] == 3 and result["next"]["page"] == 2
    assert "PDF reader" in _read(reader, path, page=3)["text"]


def test_user_password_pdf_is_still_refused(reader, tmp_path: Path):
    path = _statement(tmp_path / "locked.pdf", user_password="open-sesame",
                      algorithm="AES-256")
    result = _read(reader, path)
    assert "password-protected" in result["message"]
    assert result["text"] == ""
