"""Bounded document observations. Revisions are native readback hashes, not model claims."""

from dataclasses import dataclass
import re
from typing import Any, Mapping


@dataclass(frozen=True)
class DocumentRead:
    text: str
    offset: int
    next_offset: int
    total_utf16: int
    revision: str
    complete: bool

    @classmethod
    def parse(cls, value: Mapping[str, Any]) -> "DocumentRead":
        fields = {"text", "offset", "next_offset", "total_utf16", "revision", "complete"}
        if not isinstance(value, Mapping) or set(value) != fields:
            raise ValueError("Invalid document read result")
        text, revision = value["text"], value["revision"]
        if (
            not isinstance(text, str)
            or len(text.encode("utf-16-le")) // 2 > 8000
            or not isinstance(revision, str)
            or not re.fullmatch(r"[a-f0-9]{64}", revision)
            or type(value["complete"]) is not bool
        ):
            raise ValueError("Invalid document text or revision")
        start, end, total = value["offset"], value["next_offset"], value["total_utf16"]
        if (
            any(type(x) is not int for x in (start, end, total))
            or not 0 <= start <= end <= total <= 2_000_000
            or end - start != len(text.encode("utf-16-le")) // 2
            or value["complete"] != (end == total)
        ):
            raise ValueError("Invalid document range or completeness")
        return cls(text, start, end, total, revision, value["complete"])
