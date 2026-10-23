"""Tests for shell output redaction and the output cap."""

from __future__ import annotations

import json
import re
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.output import cap_output
from agent_host.adapters.tools.shell.redact import redact

FIXTURE = Path(__file__).resolve().parents[1] / "fixtures" / "shell" / "secrets.json"
PATTERNS = json.loads(FIXTURE.read_text())
EXAMPLES = [
    (entry["name"], entry["regex"], entry.get("group", 0), example)
    for entry in PATTERNS
    for example in entry["examples"]
]


def test_fixture_shape() -> None:
    assert isinstance(PATTERNS, list) and PATTERNS
    names = [p["name"] for p in PATTERNS]
    assert len(names) == len(set(names))
    for entry in PATTERNS:
        assert set(entry) <= {"name", "regex", "group", "examples", "description"}
        assert entry["examples"], entry["name"]


@pytest.mark.parametrize("entry", PATTERNS, ids=[p["name"] for p in PATTERNS])
def test_regexes_are_portable(entry: dict) -> None:
    # Bundled for Swift's NSRegularExpression too: no Python-only syntax.
    regex = entry["regex"]
    assert "(?P" not in regex
    assert "(?<=" not in regex and "(?<!" not in regex
    assert "(?<" not in regex  # named groups in any dialect
    re.compile(regex)


REQUIRED = {
    "aws_access_key_id",
    "generic_secret_assignment",
    "github_token",
    "google_api_key",
    "slack_token",
    "private_key_block",
    "jwt",
    "bearer_token",
    "openai_api_key",
    "anthropic_api_key",
}


def test_required_patterns_present() -> None:
    assert REQUIRED <= {p["name"] for p in PATTERNS}


@pytest.mark.parametrize(("name", "regex", "group", "example"), EXAMPLES,
                         ids=[f"{n}-{i}" for i, (n, *_rest) in enumerate(EXAMPLES)])
def test_redact_masks_every_fixture_secret(name: str, regex: str, group: int,
                                           example: str) -> None:
    secret = re.search(regex, example)
    assert secret is not None, f"fixture example for {name} does not match its regex"
    secret_text = secret.group(group)
    # An unterminated key block masks to the end of the text, so it gets no suffix.
    suffix = "" if name.endswith("_unterminated") else "\nafter"
    framed = f"before\n{example}{suffix}"
    out = redact(framed)
    assert secret_text not in out
    assert f"[REDACTED:{name}]" in out
    assert out.startswith("before\n") and out.endswith(suffix)


def test_generic_assignment_keeps_key_name() -> None:
    out = redact("DB_PASSWORD=hunter2hunter2\n")
    assert out == "DB_PASSWORD=[REDACTED:generic_secret_assignment]\n"


def test_redact_leaves_ordinary_output_alone() -> None:
    text = (
        "total 8\n-rw-r--r--  1 me  staff  12 Oct 22 10:00 a.txt\n"
        "Total tokens: 1234\nskip-this-step\n"
        "commit 3e9a7dc0b1f2a4c5d6e7f8091a2b3c4d5e6f7a8b\n"
    )
    assert redact(text) == text


def test_redact_is_idempotent() -> None:
    text = "token: ghp_" + "a" * 36 + "\n"
    once = redact(text)
    assert redact(once) == once


def test_unterminated_private_key_is_masked() -> None:
    text = "-----BEGIN RSA PRIVATE KEY-----\nMIIEow" + "A" * 200
    out = redact(text)
    assert "MIIEow" not in out
    assert "[REDACTED:" in out


# ---------------------------------------------------------------------------
# cap_output
# ---------------------------------------------------------------------------


def test_cap_output_short_text_unchanged() -> None:
    assert cap_output("hello") == "hello"
    exact = "x" * 30_000
    assert cap_output(exact) is exact


def test_cap_output_keeps_head_and_tail() -> None:
    text = "HEAD" + "m" * 100_000 + "TAIL"
    out = cap_output(text)
    assert len(out) <= 30_000
    assert out.startswith("HEAD")
    assert out.endswith("TAIL")
    match = re.search(r"\n…\[(\d+) chars omitted\]…\n", out)
    assert match is not None
    omitted = int(match.group(1))
    head, tail = out.split(match.group(0))
    assert len(head) + len(tail) + omitted == len(text)
    assert text.startswith(head) and text.endswith(tail)


@pytest.mark.parametrize("limit", [40, 41, 100, 999, 1000, 30_000])
@pytest.mark.parametrize("size", [1001, 5000, 123_456])
def test_cap_output_respects_limit_and_counts_exactly(limit: int, size: int) -> None:
    text = "".join(chr(ord("a") + i % 26) for i in range(size))
    out = cap_output(text, limit=limit)
    if size <= limit:
        assert out == text
        return
    assert len(out) <= limit
    match = re.search(r"\n…\[(\d+) chars omitted\]…\n", out)
    assert match is not None
    head, tail = out.split(match.group(0))
    assert int(match.group(1)) == len(text) - len(head) - len(tail)
    assert text.startswith(head) and text.endswith(tail)


def test_cap_output_tiny_limit_never_exceeds() -> None:
    out = cap_output("x" * 500, limit=5)
    assert len(out) <= 5


# ---------------------------------------------------------------------------
# Fix round 1 (I3): redaction bypasses from the task review.
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(("text", "secret"), [
    ("api_key=\x1b[01;31mabcdef123456\x1b[m", "abcdef123456"),
    ("\x1b]0;title\x07password=hunter2hunter2", "hunter2hunter2"),
    ("MY_PASS=hunter2hunter2", "hunter2hunter2"),
    ("DB_PWD=hunter2hunter2", "hunter2hunter2"),
    ("PRIVATE_KEY=abcdefghijk123", "abcdefghijk123"),
    ("auth=abcdefghijk123", "abcdefghijk123"),
    ("password => 'hunter2hunter2'", "hunter2hunter2"),
    ('{"password":"hun ter2 hunter2"}', "hun ter2 hunter2"),
    ("secret = `hunter2hunter2`", "hunter2hunter2"),
    ("credentials: s3cr3tvalue", "s3cr3tvalue"),
    ("Authorization: Token abcdef0123456789", "abcdef0123456789"),
    ("sk-ant-api03-AAAAAAAAAA\nBBBBBBBBBBBBBBBBBBBB", "BBBBBBBBBBBBBBBBBBBB"),
    ("b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW",
     "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ"),
])
def test_fix1_redaction_bypasses(text: str, secret: str) -> None:
    out = redact(text)
    assert secret not in out, out
    assert "[REDACTED:" in out


def test_fix1_ansi_sequences_are_stripped() -> None:
    assert redact("\x1b[01;31mhello\x1b[m world") == "hello world"


@pytest.mark.parametrize("text", [
    "PWD=/Users/me/project\nOLDPWD=/Users/me\n",
    "Author: Muhammad Abdullah <me@example.com>\n",
    "tests passed: 12345678\n",
    "bypass_mode=enabled\n",
    "compass=northwest\n",
])
def test_fix1_generic_keys_no_false_positives(text: str) -> None:
    assert redact(text) == text
