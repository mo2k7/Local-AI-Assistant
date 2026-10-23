"""Bounded macOS text conversion for supported legacy document formats."""

from typing import Any, BinaryIO

from agent_host.adapters.tools.files.process import run_bounded
from agent_host.contracts.types.errors import AdapterError

from agent_host.adapters.tools.files.read.common import paginate, unavailable


def read_fallback(stream: BinaryIO, kind: str, arguments: dict[str, Any]) -> dict[str, Any]:
    if kind not in {"rtf", "rtfd", "html", "htm", "doc", "odt", "webarchive"}:
        return unavailable(kind or "binary", "Can't read this binary format; metadata is available.")
    try:
        output = run_bounded(
            ["/usr/bin/textutil", "-convert", "txt", "-stdout", f"/dev/fd/{stream.fileno()}"],
            pass_fds=(stream.fileno(),), timeout=8, max_output=1024**2,
        )
        return paginate(kind, output.decode("utf-8", errors="replace"), arguments)
    except AdapterError:
        return unavailable(kind, "Can't read this format; metadata is available.")
