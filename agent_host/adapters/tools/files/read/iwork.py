"""Read embedded iWork previews without extracting archive paths."""

import io
import zipfile
from typing import Any, BinaryIO

from agent_host.adapters.tools.files.read.archive import OFFICE_MAX_RATIO, validate_zip
from agent_host.adapters.tools.files.read.common import unavailable
from agent_host.adapters.tools.files.read.fallback import read_fallback
from agent_host.adapters.tools.files.read.image_ocr import read_image
from agent_host.adapters.tools.files.read.pdf import read_pdf


def read_iwork(stream: BinaryIO, arguments: dict[str, Any]) -> dict[str, Any]:
    if zipfile.is_zipfile(stream):
        with zipfile.ZipFile(stream) as archive:
            problem = validate_zip(archive, max_ratio=OFFICE_MAX_RATIO)
            if problem:
                return unavailable("iwork", problem)
            names = {name.lower(): name for name in archive.namelist()}
            for preview in ("preview.pdf", "quicklook/preview.pdf", "quicklook/thumbnail.jpg",
                            "preview.jpg", "preview.png"):
                if preview in names:
                    raw = io.BytesIO(archive.read(names[preview]))
                    result = (read_pdf(raw, arguments) if preview.endswith(".pdf")
                              else read_image(raw, arguments))
                    result["kind"] = "iwork"
                    return result
    stream.seek(0)
    # textutil can read older XML-based iWork exports; modern bundles need an export.
    result = read_fallback(stream, "doc", arguments)
    result["kind"] = "iwork"
    if not result["text"]:
        result["message"] = "No readable iWork preview; export this document to PDF or Office format."
    return result
