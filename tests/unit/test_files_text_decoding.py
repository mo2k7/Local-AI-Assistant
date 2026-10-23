"""Text decoding gaps (Lane B files M6): BOM-less UTF-16 read as binary, cp1252 shown
as cp1250 ("naďve"), and unsupported detected codecs failing the whole read."""

from pathlib import Path

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.contracts.types.result import Success

LETTER = (
    "Le café était plein; elle a commandé une crème brûlée. “Très bien”, dit-il — "
    "naïve façade, déjà vu.\n"
)


@pytest.fixture
def reader(tmp_path: Path) -> FilesPlugin:
    return FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])


def _read(reader: FilesPlugin, path: Path, **arguments) -> dict:
    result = reader.execute({"action": "read", "path": str(path), **arguments})
    assert isinstance(result, Success), result
    return result.value


@pytest.mark.parametrize("codec", ["utf-16-le", "utf-16-be"])
def test_bomless_utf16_text_is_read(reader, tmp_path: Path, codec: str) -> None:
    path = tmp_path / "export.csv"
    path.write_bytes(("name,amount\nCafé,12\nNaïve,7\n" * 40).encode(codec))
    result = _read(reader, path)
    assert result["encoding"] == codec
    assert result["text"].startswith("name,amount\nCafé,12")


@pytest.mark.parametrize("text", ["café naïve résumé — “quoted”", LETTER * 8], ids=["short", "long"])
def test_western_8bit_text_prefers_cp1252(reader, tmp_path: Path, text: str) -> None:
    path = tmp_path / "letter.txt"
    path.write_bytes(text.encode("cp1252"))
    result = _read(reader, path)
    assert result["text"] == text
    assert result["encoding"] == "cp1252"


def test_central_european_text_still_reads_as_cp1250(reader, tmp_path: Path) -> None:
    text = "Zażółć gęślą jaźń. Pchnąć w tę łódź jeża lub ośm skrzyń fig. " * 8
    path = tmp_path / "polski.txt"
    path.write_bytes(text.encode("cp1250"))
    assert _read(reader, path)["text"] == text


def test_unsupported_detected_codec_falls_back_instead_of_failing(
    reader, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A stateful codec (no stable byte offsets) is never used; the read still works."""
    import charset_normalizer

    class Match:
        encoding, chaos, coherence = "hz", 0.0, 1.0

    class Matches(list):
        def best(self):
            return self[0]

    monkeypatch.setattr(charset_normalizer, "from_bytes", lambda _raw: Matches([Match()]))
    path = tmp_path / "mail.txt"
    path.write_bytes(b"Subject: caf\xe9 \x81 report\n" * 20)
    result = _read(reader, path)
    assert result["encoding"] == "cp1252"
    assert result["text"].startswith("Subject: café \ufffd report")
    assert "fallback" in result["message"].lower()


@pytest.mark.parametrize("codec,text", [
    ("mac_cyrillic", "Съешь же ещё этих мягких французских булок, да выпей чаю. " * 6),
    ("koi8_r", "Съешь же ещё этих мягких французских булок, да выпей чаю. " * 6),
    ("shift_jis", "日本語のテキストです。東京は晴れです。" * 20),
    ("gb18030", "这是一个中文文本文件，用于测试编码检测。" * 20),
])
def test_other_legacy_encodings_are_detected(reader, tmp_path: Path, codec, text) -> None:
    path = tmp_path / f"{codec}.txt"
    path.write_bytes(text.encode(codec))
    assert _read(reader, path)["text"] == text


def test_fallback_continuation_is_lossless(reader, tmp_path: Path) -> None:
    raw = bytes(range(0x80, 0x100)) * 40  # includes the 5 bytes cp1252 leaves undefined
    path = tmp_path / "legacy.txt"
    path.write_bytes(b"header line\n" + raw)
    first = _read(reader, path, max_chars=1000)
    assert first["truncated"] and first["next"]["encoding"]
    pieces = [first["text"]]
    following = first
    while following.get("next"):
        following = _read(reader, path, **following["next"], max_chars=1000)
        pieces.append(following["text"])
    assert len("".join(pieces)) == len(b"header line\n" + raw)


def test_explicit_unsupported_encoding_is_still_refused(reader, tmp_path: Path) -> None:
    path = tmp_path / "a.txt"
    path.write_text("plain")
    result = reader.execute({"action": "read", "path": str(path), "encoding": "rot13"})
    assert not isinstance(result, Success)


def test_iso2022_jp_mail_is_decoded(reader, tmp_path: Path) -> None:
    """7-bit ISO-2022-JP (old Japanese mail) decodes as UTF-8 with escape codes;
    a file that fits in one read is decoded properly."""
    text = "件名: 会議の議事録\n明日の会議は十時からです。\n" * 10
    path = tmp_path / "mail.txt"
    path.write_bytes(text.encode("iso2022_jp"))
    result = _read(reader, path)
    assert result["text"] == text
    assert result["encoding"] == "iso2022_jp" and not result["truncated"]
