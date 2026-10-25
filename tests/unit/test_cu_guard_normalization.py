"""Normalization optimizations preserve full security-sensitive label matching."""

import unicodedata

import pytest

from agent_host.computer_use import guard


def _unicode_reference(text, *, split):
    """Original Unicode normalization, retained as a differential oracle."""
    text = unicodedata.normalize("NFKD", text.translate(guard._PUNCTUATION))
    kept = []
    for character in text:
        if character.isspace():
            kept.append(" ")
        elif character in guard._FILLERS:
            continue
        elif unicodedata.category(character) in guard._INVISIBLE_CATEGORIES | guard._MARK_CATEGORIES:
            continue
        else:
            kept.append(character)
    text = unicodedata.normalize("NFKC", "".join(kept).translate(guard._CONFUSABLES))
    if split:
        text = guard._CAMEL_BOUNDARY.sub(" ", text).translate(guard._IDENTIFIER_SEPARATORS)
    return " ".join(text.lower().split())


@pytest.mark.parametrize("split", [False, True])
def test_every_ascii_character_preserves_existing_normalization(split):
    for codepoint in range(128):
        for template in ("De{}leteALL", "1{}Password_Account", "{}Terminal.app (2.14)"):
            text = template.format(chr(codepoint))
            assert guard._skeleton(text, split=split) == _unicode_reference(text, split=split)


@pytest.mark.parametrize("split", [False, True])
@pytest.mark.parametrize("text", [
    "De\u200blete", "Ｄｅｌｅｔｅ", "De\u0301lete", "Dеlete", "Don’t Save",
    "API\u2800Key", "Buy\u2028now", "\ud800Password\ufeff", "Terminal…App",
])
def test_unicode_labels_preserve_existing_normalization(text, split):
    assert guard._skeleton(text, split=split) == _unicode_reference(text, split=split)


def test_long_ascii_label_does_not_repeat_unicode_classification_per_character(monkeypatch):
    original = unicodedata.category
    calls = 0

    def category(character):
        nonlocal calls
        calls += 1
        return original(character)

    monkeypatch.setattr(guard.unicodedata, "category", category)
    matched = guard._match("1 " * 9_990 + "DeLete")
    assert "delete" in matched
    # The finite ASCII alphabet can be translated once. Repeating Unicode
    # classification for every label character dominated the full guard check.
    assert calls <= 128
