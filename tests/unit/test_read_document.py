"""Regression tests for the ``read_document`` tool plugin.

Primary guard: the **PDF extraction path**, which silently broke when the
``pypdf`` dependency was undeclared in ``pyproject.toml`` — the plugin degraded
to an ``ErrorCode.DEPENDENCY`` failure at runtime while the startup health check
stayed green (see ``docs/superpowers/specs/2026-06-30-demo-video-design.md``).

These tests exercise the tool through the executor (matching
``test_tool_executor.py``) so schema validation + path sandboxing are covered
on the same path the live backend uses.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from agent_host.tools.executor import ToolExecutionError
from tests.conftest import build_tool_executor


def _minimal_pdf(text: str = "Hello PDF") -> bytes:
    """Build a minimal, valid single-page PDF whose text pypdf can extract.

    Hand-assembled (no reportlab dependency) with a correct cross-reference
    table so the regression fixture is self-contained and deterministic.
    """
    objects: list[bytes] = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 144] "
        b"/Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
    ]
    stream = b"BT /F1 24 Tf 36 96 Td (" + text.encode("latin-1") + b") Tj ET"
    objects.append(
        b"<< /Length " + str(len(stream)).encode() + b" >>\nstream\n" + stream + b"\nendstream"
    )
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")

    buf = bytearray(b"%PDF-1.4\n")
    offsets: list[int] = []
    for idx, body in enumerate(objects, start=1):
        offsets.append(len(buf))
        buf += f"{idx} 0 obj\n".encode() + body + b"\nendobj\n"

    xref_offset = len(buf)
    count = len(objects) + 1  # +1 for the free object 0
    buf += f"xref\n0 {count}\n".encode()
    buf += b"0000000000 65535 f \n"
    for off in offsets:
        buf += f"{off:010d} 00000 n \n".encode()
    buf += f"trailer\n<< /Size {count} /Root 1 0 R >>\n".encode()
    buf += f"startxref\n{xref_offset}\n%%EOF".encode()
    return bytes(buf)


def test_pypdf_dependency_is_available() -> None:
    """read_document(pdf) hard-requires pypdf — assert it is declared + installed."""
    import pypdf  # noqa: F401  (import is the assertion)


def test_read_document_pdf_extracts_text(tmp_path: Path) -> None:
    """PDF mode must extract text — the exact path that regressed without pypdf."""
    executor = build_tool_executor(tmp_path)
    pdf_path = tmp_path / "report.pdf"
    pdf_path.write_bytes(_minimal_pdf("Hello PDF"))

    result = executor.execute("read_document", {"path": str(pdf_path), "mode": "pdf"})

    assert result["ok"] is True
    output = result["output"]
    assert output["extraction_method"] == "pypdf"
    assert output["page_count"] == 1
    assert "Hello" in output["content"]


def test_read_document_text_mode_reads_content(tmp_path: Path) -> None:
    """Text mode sanity — no external deps, must always work."""
    executor = build_tool_executor(tmp_path)
    doc = tmp_path / "notes.md"
    doc.write_text("# Notes\nRevenue up 18%.\n", encoding="utf-8")

    result = executor.execute("read_document", {"path": str(doc), "mode": "text"})

    assert result["ok"] is True
    assert "Revenue up 18%" in result["output"]["content"]


def test_read_document_blocks_out_of_sandbox_path(tmp_path: Path) -> None:
    """Path sandboxing must refuse a path outside allowed_roots.

    The executor surfaces tool failures by raising ``ToolExecutionError`` rather
    than returning ``ok: False``, so the refusal manifests as an exception.
    """
    executor = build_tool_executor(tmp_path)

    with pytest.raises(ToolExecutionError):
        executor.execute("read_document", {"path": "/etc/hosts", "mode": "text"})
