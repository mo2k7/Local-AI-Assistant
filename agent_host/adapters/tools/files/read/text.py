"""Encoding-aware, bounded byte-range reads with lossless continuation offsets."""

import codecs
from typing import Any, BinaryIO

from agent_host.adapters.tools.files.read.common import unavailable

# Only bounded, stateless text encodings with stable byte-range continuations.
# Python's codec registry also contains bz2/zlib and other binary transforms.
_TEXT_ENCODINGS = frozenset({
    "ascii", "utf-8", "utf-16-le", "utf-16-be", "utf-32-le", "utf-32-be",
    "latin-1", "iso8859-1", "mac-roman", "koi8-r", "koi8-u",
    "big5", "gb2312", "gbk", "shift_jis", "euc_jp", "euc_kr",
    *(f"cp{number}" for number in (437, 850, 852, 855, 857, 858, 860, 861, 862, 863,
                                  864, 865, 866, 869, 874, 932, 949, 950)),
    *(f"cp{number}" for number in range(1250, 1259)),
    *(f"iso8859-{number}" for number in range(2, 17) if number != 12),
})


def _text_encoding(name: str) -> str:
    try:
        canonical = codecs.lookup(name).name
    except LookupError as exc:
        raise ValueError("Unsupported text encoding; use UTF-8 or another text encoding") from exc
    if canonical not in _TEXT_ENCODINGS:
        raise ValueError("Unsupported text encoding; use UTF-8 or another text encoding")
    return canonical


def read_text(stream: BinaryIO, arguments: dict[str, Any]) -> dict[str, Any]:
    size = stream.seek(0, 2)
    start, end = arguments.get("byte_range", [0, size])
    end = min(end, size)
    if start < 0 or end < start:
        raise ValueError("byte_range requires 0 <= start <= end")
    maximum = int(arguments.get("max_chars", 40000))
    stream.seek(start)
    raw = stream.read(min(end - start, maximum * 4 + 8))
    supplied = arguments.get("encoding")
    encoding = _text_encoding(supplied) if supplied else None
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
    encoding = _text_encoding(encoding)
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
