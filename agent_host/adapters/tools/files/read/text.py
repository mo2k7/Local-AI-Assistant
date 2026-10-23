"""Encoding-aware, bounded byte-range reads with lossless continuation offsets."""

import codecs
import unicodedata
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
    "mac-cyrillic", "mac-greek", "mac-turkish", "mac-iceland", "mac-latin2",
    "mac-croatian", "mac-romanian", "cp1125", "kz1048", "ptcp154", "cp775", "cp737",
    "cp720", "gb18030", "big5hkscs", "euc_jis_2004", "shift_jisx0213",
})
_MULTI_BYTE = frozenset({
    "utf-8", "utf-16-le", "utf-16-be", "utf-32-le", "utf-32-be", "big5", "gb2312", "gbk",
    "shift_jis", "euc_jp", "euc_kr", "cp932", "cp949", "cp950", "gb18030", "big5hkscs",
    "euc_jis_2004", "shift_jisx0213",
})


def _text_encoding(name: str) -> str:
    try:
        canonical = codecs.lookup(name).name
    except LookupError as exc:
        raise ValueError("Unsupported text encoding; use UTF-8 or another text encoding") from exc
    if canonical not in _TEXT_ENCODINGS:
        raise ValueError("Unsupported text encoding; use UTF-8 or another text encoding")
    return canonical


# One byte is always one character in these, so a replacement character never
# shifts the byte offset used for continuation.
_SINGLE_BYTE = _TEXT_ENCODINGS - _MULTI_BYTE
_FALLBACK = "cp1252"


def _bomless_utf16(raw: bytes) -> str | None:
    """UTF-16 without a BOM: NUL bytes concentrated in one byte position."""
    sample = raw[:4096]
    pairs = len(sample) // 2
    if pairs < 8:
        return None
    even = sample[0:pairs * 2:2].count(0)
    odd = sample[1:pairs * 2:2].count(0)
    if odd >= 0.3 * pairs and even <= 0.05 * pairs:
        return "utf-16-le"
    if even >= 0.3 * pairs and odd <= 0.05 * pairs:
        return "utf-16-be"
    return None


# Latin code pages charset_normalizer confuses on short Western text.
_LATIN_FAMILY = frozenset({
    "cp1250", "cp1252", "cp1257", "cp775", "cp850", "cp437", "latin-1", "iso8859-1",
    "iso8859-2", "iso8859-4", "iso8859-13", "iso8859-15", "mac-roman", "mac-latin2",
})


def _implausible(text: str) -> int:
    """Characters that rarely occur in real text: replacements, controls, and symbols
    in the middle of a word (cp1252 shows Polish 'ż' as '¿' inside a word)."""
    count = 0
    for index, ch in enumerate(text):
        if ch.isascii():
            continue
        if ch == "\ufffd" or unicodedata.category(ch) == "Cc":
            count += 1
        elif not ch.isalpha() and 0 < index < len(text) - 1:
            count += text[index - 1].isalpha() and text[index + 1].isalpha()
    return count


def _detect(raw: bytes) -> str | None:
    """Best supported guess for 8-bit text that is not UTF-8."""
    from charset_normalizer import from_bytes

    best = from_bytes(raw[:65536]).best()
    if best is None:
        return None
    try:
        detected = codecs.lookup(best.encoding).name
    except LookupError:
        return None
    if detected in _LATIN_FAMILY:
        # Prefer cp1252 (Mac/Windows Western exports) unless it reads less plausibly:
        # French read as cp1257 gives "crčme", cp1250 gives "naďve".
        sample = raw[:65536]
        scores = {
            name: _implausible(sample.decode(name, errors="replace"))
            for name in ("cp1252", detected)
        }
        detected = "cp1252" if scores["cp1252"] <= scores[detected] else detected
    return detected if detected in _TEXT_ENCODINGS else None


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
    message = ""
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
        encoding = _bomless_utf16(raw) if b"\0" in raw else None
        if encoding is None and b"\0" in raw:
            return unavailable("binary", "Can't read binary content; metadata is available.")
    if (not encoding and start == 0 and start + len(raw) >= end
            and (b"\x1b$B" in raw or b"\x1b$@" in raw)):
        # ISO-2022-JP is stateful (no stable byte offsets), so it is decoded only
        # when the whole file fits in this one read.
        try:
            whole = raw.decode("iso2022_jp")
        except UnicodeDecodeError:
            whole = None
        if whole is not None and len(whole) <= maximum:
            return {"kind": "text", "text": whole, "truncated": False,
                    "encoding": "iso2022_jp"}
    if not encoding:
        try:
            codecs.getincrementaldecoder("utf-8")().decode(raw, final=False)
            encoding = "utf-8"
        except UnicodeDecodeError:
            encoding = _detect(raw)
            if encoding is not None and encoding not in _SINGLE_BYTE:
                try:
                    codecs.getincrementaldecoder(encoding)().decode(raw, final=False)
                except UnicodeDecodeError:
                    encoding = None
            if encoding is None:
                encoding = _FALLBACK
                message = (
                    "Decoded with a fallback encoding (cp1252); some characters may be "
                    "wrong. Pass `encoding` if you know the file's encoding."
                )
    encoding = _text_encoding(encoding)
    final = start + bom + len(raw) >= end
    if encoding in _SINGLE_BYTE:
        # Never fails; undefined bytes become U+FFFD, still one character per byte.
        text = raw.decode(encoding, errors="replace")
        selected = text[:maximum]
        consumed = len(selected)
    else:
        decoder = codecs.getincrementaldecoder(encoding)(errors="strict")
        text = decoder.decode(raw, final=final)
        selected = text[:maximum]
        consumed = len(selected.encode(encoding))
    next_start = start + bom + consumed
    result: dict[str, Any] = {
        "kind": "text", "text": selected, "truncated": next_start < end,
        "encoding": encoding,
    }
    if message:
        result["message"] = message
    if result["truncated"]:
        result["next"] = {"byte_range": [next_start, end], "encoding": encoding}
    return result
