"""Safe dispatch: size/format guards before invoking bounded document readers."""

import json
import logging
import os
import stat
import sys
import threading
from pathlib import Path
from typing import Any

from agent_host.adapters.tools.files.info import file_info
from agent_host.adapters.tools.files.process import run_bounded
from agent_host.contracts.types.errors import AdapterError
from agent_host.adapters.tools.files.io import open_regular, stat_nofollow
from agent_host.adapters.tools.files.read.common import IMAGE_TYPES, MAX_BYTES, unavailable
from agent_host.adapters.tools.files.read.text import read_text

TEXT_TYPES = frozenset({
    "txt", "md", "csv", "tsv", "log", "py", "swift", "js", "ts", "jsx", "tsx", "json",
    "yaml", "yml", "toml", "xml", "sh", "bash", "zsh", "c", "h", "cpp", "rs", "go",
    "java", "css", "sql", "ini", "cfg", "env", "tex", "rst", "srt", "vtt",
})
PARSER_TYPES = frozenset({
    "pdf", "docx", "xlsx", "pptx", "pages", "numbers", "key", "zip", "tar", "gz", "tgz", "bz2", "xz",
    "rtf", "rtfd", "html", "htm", "doc", "odt", "webarchive",
}) | IMAGE_TYPES


logger = logging.getLogger(__name__)
# Worker processes also import from the signed bundle. Suppress bytecode writes
# and ignore user-supplied Python configuration, keeping the package root as cwd.
_WORKER_COMMAND = (
    sys.executable, "-E", "-s", "-B", "-m", "agent_host.adapters.tools.files.read.worker",
)
#: Recognition of one image (and every other parser's read) keeps its own wall budget.
OCR_IMAGE_TIMEOUT_S = 90
PARSER_TIMEOUT_S = 15
#: The one-time OCR model compile gets its own bound, before the first image read.
OCR_WARM_UP_TIMEOUT_S = 600
OCR_TIMED_OUT = "Text recognition timed out on this image."
_WARM_LOCK = threading.Lock()
_WARMED: set[str] = set()   # native homes whose OCR model is compiled (or was tried)


def _warm_ocr() -> None:
    """Compile the OCR model once per native home before the first image read, so a cold
    compile on a busy Mac never eats an image's budget (it once returned empty text). A failed
    warm-up is logged and not retried on every read; the read still has its own budget."""
    home = os.environ.get("CFFIXED_USER_HOME") or os.environ.get("HOME", "")
    with _WARM_LOCK:
        if home in _WARMED:
            return
        try:
            run_bounded([*_WORKER_COMMAND, "--warm"], payload=b"",
                        timeout=OCR_WARM_UP_TIMEOUT_S, max_output=4096, memory_mb=512,
                        cwd=str(Path(__file__).parents[5]), isolate=True)
        except AdapterError as exc:
            logger.warning("OCR warm-up didn't finish (%s); reading anyway", exc)
        _WARMED.add(home)


def read_file(path: Path, arguments: dict[str, Any]) -> dict[str, Any]:
    status = stat_nofollow(path)
    if stat.S_ISLNK(status.st_mode):
        raise ValueError("Path changed to a symbolic link before it could be read")
    kind = path.suffix.lower().lstrip(".")
    if not stat.S_ISREG(status.st_mode):
        result = unavailable(kind, "Can't read this path: it is not a regular file.")
    elif status.st_size > MAX_BYTES and not (kind in TEXT_TYPES and "byte_range" in arguments):
        result = unavailable(kind, "Too large to read; use page/byte_range or export a smaller file.")
    else:
        with open_regular(path) as stream:
            # Check again on the opened inode, closing size-change races.
            if os.fstat(stream.fileno()).st_size > MAX_BYTES and kind not in TEXT_TYPES:
                result = unavailable(kind, "Too large to read; use page/byte_range.")
            elif kind in TEXT_TYPES:
                result = read_text(stream, arguments)
            elif kind in PARSER_TYPES:
                if kind in IMAGE_TYPES:
                    _warm_ocr()
                try:
                    output = run_bounded(
                        [*_WORKER_COMMAND, str(stream.fileno()), kind],
                        payload=json.dumps(arguments).encode(), pass_fds=(stream.fileno(),),
                        timeout=OCR_IMAGE_TIMEOUT_S if kind in IMAGE_TYPES else PARSER_TIMEOUT_S,
                        max_output=4 * 1024**2, memory_mb=512,
                        cwd=str(Path(__file__).parents[5]), isolate=True,
                    )
                    result = json.loads(output)
                except (AdapterError, ValueError) as exc:
                    timed_out = kind in IMAGE_TYPES and "time limit" in str(exc)
                    result = unavailable(kind, OCR_TIMED_OUT if timed_out else
                                         "Can't read this document within the parser limits.")
            else:
                # Extensionless UTF-8 text is useful; binary formats stay metadata-only.
                sample = stream.read(4096)
                stream.seek(0)
                try:
                    sample.decode("utf-8")
                    is_text = b"\0" not in sample
                except UnicodeDecodeError:
                    is_text = False
                result = (read_text(stream, arguments) if is_text else
                          unavailable(kind, "Can't read this binary format; metadata is available."))
    if result.get("message"):
        # Metadata (an mdls process) only when the text alone is not the answer.
        result["info"] = file_info(path)
    return result
