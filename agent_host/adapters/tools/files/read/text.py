"""Encoding-aware, bounded byte-range reads with lossless continuation offsets."""

import codecs
from typing import Any, BinaryIO

from agent_host.adapters.tools.files.read.common import unavailable


def read_text(stream: BinaryIO, arguments: dict[str, Any]) -> dict[str, Any]:
    size = stream.seek(0, 2)
    start, end = arguments.get("byte_range", [0, size])
    end = min(end, size)
    if start < 0 or end < start:
        raise ValueError("byte_range requires 0 <= start <= end")
    maximum = int(arguments.get("max_chars", 40000))
    stream.seek(start)
    raw = stream.read(min(end - start, maximum * 4 + 8))
    encoding = arguments.get("encoding")
    bom = 0
    if not encoding:
        for marker, codec in ((codecs.BOM_UTF32_LE, "utf-32-le"),
                              (codecs.BOM_UTF32_BE, "utf-32-be"),
                              (codecs.BOM_UTF16_LE, "utf-16-le"),
                              (codecs.BOM_UTF16_BE, "utf-16-be"),
                              (codecs.BOM_UTF8, "utf-8")):
            if start == 0 and raw.startswith(marker):
                encoding, bom = codec, len(marker)
                break
    raw = raw[bom:]
    if not encoding:
        if b"\0" in raw:
            return unavailable("binary", "Can't read binary content; metadata is available.")
        try:
            codecs.getincrementaldecoder("utf-8")().decode(raw, final=False)
            encoding = "utf-8"
        except UnicodeDecodeError:
            from charset_normalizer import from_bytes
            match = from_bytes(raw[:65536]).best()
            encoding = match.encoding if match is not None else "cp1252"
    decoder = codecs.getincrementaldecoder(encoding)(errors="strict")
    text = decoder.decode(raw, final=start + bom + len(raw) >= end)
    selected = text[:maximum]
    consumed = len(selected.encode(encoding))
    next_start = start + bom + consumed
    result: dict[str, Any] = {
        "kind": "text", "text": selected, "truncated": next_start < end,
        "encoding": encoding,
    }
    if result["truncated"]:
        result["next"] = {"byte_range": [next_start, end], "encoding": encoding}
    return result
