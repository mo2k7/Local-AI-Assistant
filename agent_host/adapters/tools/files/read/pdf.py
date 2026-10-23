"""Page-at-a-time pypdf extraction, executed in the bounded reader process."""

from typing import Any, BinaryIO

from pypdf import PdfReader

from agent_host.adapters.tools.files.read.common import paginate, unavailable


def read_pdf(stream: BinaryIO, arguments: dict[str, Any]) -> dict[str, Any]:
    reader = PdfReader(stream, strict=False)
    if reader.is_encrypted:
        return unavailable("pdf", "This PDF is password-protected.")
    count = len(reader.pages)
    number = int(arguments.get("page", 1))
    if number < 1 or number > count:
        return unavailable("pdf", f"Page must be between 1 and {count}.")
    page = reader.pages[number - 1]
    text = page.extract_text() or ""
    return paginate("pdf", text, arguments, pages=count,
                    next_page=number + 1 if number < count else None)
