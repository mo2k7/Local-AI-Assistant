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


# ---------------------------------------------------------------------------
# Control-sequence stripping before redaction (Ruling 62h, review C M1/L1)
# ---------------------------------------------------------------------------

ESC = "\x1b"
# Complete sequences: stripping them restores the text exactly.
COMPLETE_ESCAPES = {
    "csi_colour": f"{ESC}[1;31m",
    "csi_reset": f"{ESC}[m",
    "charset_g0_ascii": f"{ESC}(B",  # what `tput sgr0` emits
    "charset_g1": f"{ESC})0",
    "charset_g2": f"{ESC}*A",
    "charset_g3": f"{ESC}+B",
    "save_cursor": f"{ESC}7",
    "restore_cursor": f"{ESC}8",
    "keypad_app": f"{ESC}=",
    "keypad_num": f"{ESC}>",
    "reset": f"{ESC}c",
    "osc_bel": f"{ESC}]0;my title\x07",
    "osc_st": f"{ESC}]8;;https://example.com{ESC}\\",
    "dcs": f"{ESC}P1$r0m{ESC}\\",
    "csi_8bit": "\x9b33m",
    "bell": "\x07",
    "nul": "\x00",
}
SINGLE_LINE = [(n, r, g, e) for n, r, g, e in EXAMPLES if "\n" not in e and "\r" not in e]


def _secret(regex: str, group: int, example: str) -> tuple[int, int]:
    match = re.search(regex, example)
    assert match is not None
    return match.span(group)


@pytest.mark.parametrize("escape", COMPLETE_ESCAPES.values(), ids=COMPLETE_ESCAPES.keys())
def test_escape_directly_before_a_secret_never_stops_masking(escape: str) -> None:
    for name, regex, group, example in EXAMPLES:
        start, end = _secret(regex, group, example)
        secret_text = example[start:end]
        text = f"key list:\n{example[:start]}{escape}{example[start:]}\nafter"
        out = redact(text)
        assert secret_text not in out, (name, escape)
        assert "[REDACTED:" in out or "[control sequence removed]" in out, (name, escape)
        # A secret touching a stripped sequence may mask more (its whole lines, 62i).
        assert out.startswith("key list:\n"), (name, escape)


@pytest.mark.parametrize("escape", COMPLETE_ESCAPES.values(), ids=COMPLETE_ESCAPES.keys())
def test_escape_at_every_offset_inside_a_secret_is_masked(escape: str) -> None:
    for name, regex, group, example in SINGLE_LINE:
        start, end = _secret(regex, group, example)
        secret = example[start:end]
        plain = redact(f"x {example} y")
        for cut in range(start + 1, end):
            text = f"x {example[:cut]}{escape}{example[cut:]} y"
            out = redact(text)
            # Rejoined and masked as without the escape, or its whole line masked (62i)
            # or removed (an escape other than SGR/EL inside a word, 62j).
            assert out == plain or out.startswith("[REDACTED:") or out.startswith(
                "[control sequence removed]"), (name, escape, cut, out)
            assert not _leaks(secret, out), (name, escape, cut, out)


@pytest.mark.parametrize("opener", [f"{ESC}]0;title", f"{ESC}]", f"{ESC}]2;", "\x9d0;t"])
def test_unterminated_osc_before_a_secret_hides_it(opener: str) -> None:
    for name, regex, group, example in SINGLE_LINE:
        start, end = _secret(regex, group, example)
        out = redact(f"before\n{opener}{example}\nafter\n")
        assert example[start:end] not in out, name
        before, line, after = out.split("\n", 2)
        assert (before, after) == ("before", "after\n"), out
        assert line == "[control sequence removed]" or line.startswith("[REDACTED:"), out


def test_osc_split_inside_a_secret_and_its_remainder_are_masked() -> None:
    secret = "sk-ant-api03-" + "FaKe0123456789abcdefXYZ" * 4 + "-FaKe012345"
    for cut in range(1, len(secret)):
        whole = f"run: {secret[:cut]}{ESC}]0;title\x07{secret[cut:]}\n"
        out = redact(whole)
        # Masked once rejoined; when the part before the OSC already matched as it came,
        # the whole line is masked instead (Ruling 62i).
        assert out in ("run: [REDACTED:anthropic_api_key]\n",
                       "[REDACTED:anthropic_api_key]\n", "[REDACTED:openai_api_key]\n",
                       "[control sequence removed]\n"), cut
        assert not _leaks(secret, out), cut
    # The drawer stream once dropped a partial OSC and left its remainder in the token.
    leftover = f"run: {secret[:30]}tle\x07{secret[30:]}\n"
    assert "[REDACTED:anthropic_api_key]" in redact(leftover)


def test_unterminated_string_sequence_drops_its_whole_line() -> None:
    """Ruling 62i: no bound can leave the rest of a token whose start was stripped, so an
    unterminated OSC/DCS/APC replaces its whole line with a fixed marker."""
    from agent_host.adapters.tools.shell.redact import CONTROL_REMOVED_MARKER, strip_controls

    assert CONTROL_REMOVED_MARKER == "[control sequence removed]"
    text = f"a\nkey {ESC}]0;" + "A" * 5_000 + "sk-ant-tail\nb\n"
    assert strip_controls(text) == "a\n[control sequence removed]\nb\n"
    for opener in (f"{ESC}]", f"{ESC}P", f"{ESC}_", f"{ESC}^", f"{ESC}X", "\x9d"):
        assert strip_controls(f"x{opener}0;t") == "[control sequence removed]", opener
        # cut by another sequence, CAN or SUB: still unterminated
        assert strip_controls(f"x{opener}0;t{ESC}[m y\nz") == (
            "[control sequence removed]\nz"), opener
    # A terminated one is dropped (an OSC 8 link, a title)...
    assert strip_controls(f"a {ESC}]8;;https://x.example/{'u' * 900}\x07b") == "a b"
    assert strip_controls(f"a {ESC}]0;title{ESC}\\b") == "a b"
    # ...unless it is longer than STRING_SEQUENCE_MAX or sits inside a word, where its
    # body may be part of a token: then its line goes as well.
    assert strip_controls(f"x\na {ESC}]8;;{'u' * 2_100}\x07b\ny") == (
        f"x\n{CONTROL_REMOVED_MARKER}\ny")
    assert strip_controls(f"AKIA{ESC}]0;tIO\x07SFODNN7EXAMPLE\n") == (
        f"{CONTROL_REMOVED_MARKER}\n")
    # ls --hyperlink with colours: a link right before a name is not inside a word.
    ls = (f"{ESC}[01;34m{ESC}]8;;file:///x/docs{ESC}\\docs{ESC}]8;;{ESC}\\{ESC}[0m  "
          f"{ESC}]8;;file:///x/a.txt\x07a.txt{ESC}]8;;\x07\n")
    assert strip_controls(ls) == "docs  a.txt\n"


def test_coloured_ls_output_reads_cleanly() -> None:
    from agent_host.adapters.tools.shell.redact import strip_controls

    ls = (f"{ESC}[1m{ESC}[36mdocs{ESC}[39;49m{ESC}[0m  {ESC}[31mrun.sh{ESC}[39;49m{ESC}[0m"
          f"  notes.txt\n{ESC}[01;34msrc{ESC}[0m  {ESC}[01;32mbuild.sh{ESC}[0m\n")
    assert strip_controls(ls) == "docs  run.sh  notes.txt\nsrc  build.sh\n"
    assert redact(ls) == "docs  run.sh  notes.txt\nsrc  build.sh\n"


def test_coloured_git_output_reads_cleanly() -> None:
    from agent_host.adapters.tools.shell.redact import strip_controls

    log = (f"{ESC}[33mcommit 3e9a7dc0b1f2a4c5d6e7f8091a2b3c4d5e6f7a8b{ESC}[m"
           f"{ESC}[33m ({ESC}[m{ESC}[1;36mHEAD -> {ESC}[m{ESC}[1;32mmain{ESC}[m{ESC}[33m)"
           f"{ESC}[m\nAuthor: Me <me@example.com>\n\n    fix it\n")
    assert strip_controls(log) == (
        "commit 3e9a7dc0b1f2a4c5d6e7f8091a2b3c4d5e6f7a8b (HEAD -> main)\n"
        "Author: Me <me@example.com>\n\n    fix it\n")
    diff = (f"{ESC}[1mdiff --git a/a.txt b/a.txt{ESC}[m\n{ESC}[36m@@ -1 +1 @@{ESC}[m\n"
            f"{ESC}[31m-old{ESC}[m\n{ESC}[32m+new{ESC}[m\n")
    assert strip_controls(diff) == "diff --git a/a.txt b/a.txt\n@@ -1 +1 @@\n-old\n+new\n"
    # `tput sgr0` / less-style output: charset reset and keypad modes around text.
    status = f"{ESC}[?1h{ESC}=On branch main{ESC}(B{ESC}[m\n{ESC}[?1l{ESC}>"
    assert strip_controls(status) == "On branch main\n"


def test_carriage_returns_are_normalised() -> None:
    from agent_host.adapters.tools.shell.redact import strip_controls

    assert strip_controls("a\r\nb\r\n") == "a\nb\n"
    # strip_controls keeps a lone \r; redact collapses it after masking (Ruling 62i).
    assert strip_controls("10%\r100%\n") == "10%\r100%\n"
    progress = "Downloading  10%\rDownloading  55%\rDownloading 100%\ndone\n"
    assert redact(progress) == "Downloading 100%\ndone\n"
    assert redact(f"{ESC}[2K\r 3/10{ESC}[2K\r10/10\r\n") == "10/10\n"
    assert redact("50%\r") == "50%"  # nothing overwrote it yet
    assert redact("\r\r\n") == "\n"
    # An overwrite never reveals a secret: it is masked before the line collapses.
    secret = "ghp_" + "a" * 36
    assert secret not in redact(f"token {secret}\rok\n")
    assert redact(f"token {secret}\r ok\n") == " ok\n"


def test_other_controls_are_removed_but_newline_and_tab_kept() -> None:
    from agent_host.adapters.tools.shell.redact import strip_controls

    assert strip_controls("a\x00b\x07c\x08d\x0be\x0cf\x7fg\x85h\tI\n") == "abcdefgh\tI\n"
    assert strip_controls(f"lone{ESC}") == "lone"
    assert strip_controls("\x9b1;31mred\x9b0m") == "red"


def test_stripping_rejoins_nested_escapes() -> None:
    from agent_host.adapters.tools.shell.redact import strip_controls

    secret = "ghp_" + "a" * 36
    # Removing ESC[31m leaves ESC(B, a new sequence: it must go as well.
    assert strip_controls(f"x {ESC}{ESC}[31m(B{secret}") == f"x {secret}"
    assert redact(f"x {ESC}{ESC}[31m(B{secret}") == "x [REDACTED:github_token]"


def test_strip_is_idempotent_and_fast() -> None:
    import time

    from agent_host.adapters.tools.shell.redact import strip_controls

    line = f"{ESC}[01;34mdir{ESC}[0m {ESC}]0;t\x07{ESC}(Bfile 50%\rdir file 100%\r\n"
    big = line * 25_000  # ~1 MB
    # The redaction's own CPU time, the fastest of 3: a loaded machine's scheduler waits can't
    # fail the 2 s bound.
    elapsed = float("inf")
    for _ in range(3):
        started = time.thread_time()
        once = redact(big)
        elapsed = min(elapsed, time.thread_time() - started)
    expected = "dir file 100%\n" * 25_000
    assert once == expected, "wrong output"  # no 1 MB diff on failure
    assert strip_controls(once) == once and redact(once) == once, "not idempotent"
    assert elapsed < 2.0


# ---------------------------------------------------------------------------
# Ruling 62i: \r overwrites and unterminated strings can't hide a secret's anchor
# ---------------------------------------------------------------------------

_AWS_SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
_KEY_BODY = ("MIIEpAIBAAKCAQEAuF4kQ2k6c9cX1mY0b7oQwZ8e3n2r5t1y9u8i7o6p5a4s3d2f\n"
             "1g0h9j8k7l6z5x4c3v2b1n0mQWERTYUIOPASDFGHJKLZXCVBNM1234567890abcd\n")


def _leaks(secret: str, out: str, width: int = 8) -> list[str]:
    return [secret[i:i + width] for i in range(len(secret) - width + 1)
            if secret[i:i + width] in out]


@pytest.mark.parametrize("text, secret", [
    ("-----BEGIN RSA PRIVATE KEY-----\r" + _KEY_BODY + "-----END RSA PRIVATE KEY-----\n",
     _KEY_BODY.replace("\n", "")),
    ("-----BEGIN OPENSSH PRIVATE KEY-----\r" + _KEY_BODY, _KEY_BODY.replace("\n", "")),
    ("Authorization: Bearer \rabcdefghijklmnopqrstuvwxyz0123\n",
     "abcdefghijklmnopqrstuvwxyz0123"),
    ("Authorization: Basic \rdXNlcjpwYXNzd29yZA==\n", "dXNlcjpwYXNzd29yZA=="),
    ("AWS_SECRET_ACCESS_KEY=\r" + _AWS_SECRET + "\n", _AWS_SECRET),
    ("aws_secret_access_key = \r" + _AWS_SECRET + "\n", _AWS_SECRET),
    ("DB_PASSWORD=\rhunter2hunter2\n", "hunter2hunter2"),
])
def test_header_overwritten_by_cr_still_anchors_the_secret(text: str, secret: str) -> None:
    out = redact(text)
    assert not _leaks(secret, out), out
    assert "[REDACTED:" in out


def test_cr_at_every_offset_never_leaves_a_secret_visible() -> None:
    for name, regex, group, example in SINGLE_LINE:
        start, end = _secret(regex, group, example)
        secret = example[start:end]
        if _leaks(secret, redact(f"pre {example} post\n")):
            continue  # a framing this pattern doesn't cover without any \r either
        for cut in range(start, end + 1):
            for text in (f"pre {example[:cut]}\r{example[cut:]} post\n",
                         f"pre {example[:cut]}\r\r{example[cut:]}\r post\n"):
                out = redact(text)
                assert not _leaks(secret, out), (name, cut, out)


def test_unterminated_string_before_or_inside_a_secret_never_leaves_it_visible() -> None:
    import random

    from agent_host.adapters.tools.shell.redact import CONTROL_REMOVED_MARKER

    rng = random.Random(62)
    for name, regex, group, example in SINGLE_LINE:
        start, end = _secret(regex, group, example)
        secret = example[start:end]
        for cut in sorted({start, end, *rng.sample(range(start, end + 1),
                                                    min(6, end - start + 1))}):
            for filler in ("", "0;title", "A" * 3_000):
                opener = rng.choice([f"{ESC}]", f"{ESC}P", f"{ESC}_", "\x9d"])
                text = f"pre\nx {example[:cut]}{opener}{filler}{example[cut:]} y\npost\n"
                out = redact(text)
                assert not _leaks(secret, out), (name, cut, len(filler), out)
                before, line, after = out.split("\n", 2)
                assert (before, after) == ("pre", "post\n"), out
                assert line == CONTROL_REMOVED_MARKER or line.startswith("[REDACTED:"), out


def test_secret_touching_a_stripped_sequence_masks_its_line() -> None:
    body = "FaKe0123456789abcdefXYZ" * 4
    # ESC [ takes the token's first letter as its final byte: the stripped text no
    # longer starts with "sk-ant-", but the token matched as it came.
    out = redact(f"one\nkey: {ESC}[sk-ant-api03-{body} end\ntwo\n")
    assert out == "one\n[REDACTED:anthropic_api_key]\ntwo\n"
    out = redact(f"key: {ESC}(sk-ant-api03-{body}\n")
    assert out == "[REDACTED:anthropic_api_key]\n"
    # A line without a stripped sequence next to the secret is masked as usual.
    assert redact(f"{ESC}[1mtitle{ESC}[m\nkey sk-ant-api03-{body}\n") == (
        "title\nkey [REDACTED:anthropic_api_key]\n")


@pytest.mark.parametrize("partial", [f"{ESC}[", f"{ESC}(", ESC, f"{ESC}#", f"{ESC})"])
def test_malformed_escape_taking_a_token_character_masks_the_line(partial: str) -> None:
    """``ESC [`` / ``ESC (`` with no proper final byte takes the token's next character
    as its final byte; the lenient views still find the token and mask its line."""
    for name, regex, group, example in SINGLE_LINE:
        start, end = _secret(regex, group, example)
        secret = example[start:end]
        if _leaks(secret, redact(f"a {example} b\n")):
            continue
        for cut in range(start, end + 1):
            out = redact(f"a {example[:cut]}{partial}{example[cut:]} b\n")
            assert not _leaks(secret, out), (name, cut, out)


def _random_leaks(seed: int, escapes: list[str], count: int = 20_000) -> tuple[int, int]:
    """``(cases, leaking cases)``: each case puts up to three random ``escapes`` at random
    offsets of a fixture secret; a leak is any 8-character substring of it visible."""
    import random

    rng = random.Random(seed)
    cases = leaking = 0
    for _ in range(count):
        name, regex, group, example = rng.choice(SINGLE_LINE)
        start, end = _secret(regex, group, example)
        secret = example[start:end]
        if _leaks(secret, redact(f"a {example} b\n")):
            continue
        cuts = sorted(rng.sample(range(start, end + 1), min(3, end - start + 1)))
        text, last = "a ", 0
        for cut in cuts:
            text += example[last:cut] + rng.choice(escapes)
            last = cut
        text += example[last:] + " b\n"
        cases += 1
        leaking += bool(_leaks(secret, redact(text)))
    return cases, leaking


_WELL_FORMED = [*COMPLETE_ESCAPES.values(), "\r", "\r\r", f"{ESC}]{'A' * 2_100}",
                f"{ESC}]0;{'B' * 2_100}\x07"]


def test_random_escapes_and_overwrites_never_leave_a_secret_visible() -> None:
    """Randomized property (Rulings 62i/62j), 20,000 cases: up to three of complete
    escapes, \\r overwrites and an OSC over STRING_SEQUENCE_MAX in a token -> 0 leaks."""
    cases, leaking = _random_leaks(4096, _WELL_FORMED)
    assert cases > 15_000 and leaking == 0


def test_random_malformed_escapes_rarely_leave_a_secret_partly_visible() -> None:
    """Adds malformed escapes that take a token's characters (``ESC [``, ``ESC (``, a lone
    ESC, ``ESC [1;``, ``ESC [?25``) and a short unterminated OSC that a later BEL closes.
    Combinations of two of them in one token are the documented residual (§3.2.1):
    measured 1-5 per 20,000; this guards it at 0.05%."""
    malformed = [f"{ESC}[", f"{ESC}(", ESC, f"{ESC}[1;", f"{ESC}[?25", f"{ESC}]0;t"]
    cases, leaking = _random_leaks(4096, _WELL_FORMED + malformed)
    assert cases > 15_000 and leaking <= 10, leaking


# ---------------------------------------------------------------------------
# Ruling 62j: escapes inside a word, and only the views that can matter
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("escape", [
    f"{ESC}[1A", f"{ESC}[2C", f"{ESC}[?25l", f"{ESC}[1;", f"{ESC}[", f"{ESC}(B", f"{ESC}7",
    f"{ESC}=", "\x9b2J", f"{ESC}]0;t\x07",
])
def test_escape_other_than_sgr_or_el_inside_a_word_removes_the_line(escape: str) -> None:
    from agent_host.adapters.tools.shell.redact import CONTROL_REMOVED_MARKER, strip_controls

    text = f"before\nid AKIAIOSF{escape}ODNN7EXAMPLE end\nafter\n"
    assert strip_controls(text) == f"before\n{CONTROL_REMOVED_MARKER}\nafter\n"
    out = redact(text)
    assert "IOSF" not in out and "ODNN7" not in out
    # Before a word (not inside one) a complete one is stripped as usual.
    if escape not in (f"{ESC}[1;", f"{ESC}["):
        assert strip_controls(f"x {escape}word y\n") == "x word y\n"


@pytest.mark.parametrize("escape", [f"{ESC}[m", f"{ESC}[K", f"{ESC}[01;31m", f"{ESC}[0K"])
def test_sgr_and_erase_inside_a_word_keep_the_line(escape: str) -> None:
    from agent_host.adapters.tools.shell.redact import strip_controls

    assert strip_controls(f"get_{escape}token = settings.token\n") == (
        "get_token = settings.token\n")
    secret = "ghp_" + "a" * 36
    assert redact(f"export T={secret[:9]}{escape}{secret[9:]}\n") in (
        "export T=[REDACTED:github_token]\n", "[REDACTED:github_token]\n")


def test_csi_parameters_that_take_a_tokens_digits_never_leave_it_visible() -> None:
    """Residual 3 of 62i: ``ESC [1;`` before ``234…`` took the digits as parameters."""
    for name, regex, group, example in SINGLE_LINE:
        start, end = _secret(regex, group, example)
        secret = example[start:end]
        if _leaks(secret, redact(f"a {example} b\n")):
            continue
        for cut in range(start, end + 1):
            for partial in (f"{ESC}[1;", f"{ESC}[?25", f"{ESC}[0"):
                out = redact(f"a {example[:cut]}{partial}{example[cut:]} b\n")
                assert not _leaks(secret, out), (name, cut, partial, out)


def test_grep_colour_lines_are_unchanged_by_the_line_rules() -> None:
    """400 realistic ``grep --color`` lines: the 62i/62j line rules change none of them
    (masked exactly as strip + patterns would)."""
    import importlib
    import random

    from tests.unit.shell_perf_workload import _grep_colour

    module = importlib.import_module("agent_host.adapters.tools.shell.redact")
    changed = 0
    for line in _grep_colour(random.Random(3), 400):
        plain = module.collapse_overwrites(
            module._mask_patterns(module.strip_controls(line), module.PATTERNS))
        changed += redact(line) != plain
        assert "[control sequence removed]" not in redact(line), line
    assert changed == 0


# ---------------------------------------------------------------------------
# Ruling 62l: no prefilter may skip a line whose secret an escape touched
# ---------------------------------------------------------------------------

_62L_ESCAPES = [f"{ESC}[m", f"{ESC}[K", f"{ESC}[1;31m", f"{ESC}[0K", f"{ESC}(B", f"{ESC}7",
                f"{ESC}]0;t\x07", "\x07", f"{ESC}[", f"{ESC}(", ESC, f"{ESC}[1;", f"{ESC}[?25"]
_62L_LINES = [  # (line, the secret value in it)
    ("DATABASE_URL=postgres://admin:s3cr3tPassw0rd@db.example.com:5432/app",
     "s3cr3tPassw0rd"),
    ("url https://deploy:Zx9vQ2mK7pLr@git.example.com/repo.git", "Zx9vQ2mK7pLr"),
    ("API_KEY=Zx9vQ2mK7pLrT4wB8nH3", "Zx9vQ2mK7pLrT4wB8nH3"),
    ("client_secret = Zx9vQ2mK7pLrT4wB8nH3", "Zx9vQ2mK7pLrT4wB8nH3"),
    ("password: hunter2hunter2", "hunter2hunter2"),
    ("AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
     "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"),
]


@pytest.mark.parametrize(("line", "value"), _62L_LINES)
@pytest.mark.parametrize("escape", _62L_ESCAPES)
def test_escape_at_every_offset_of_an_anchored_line_never_leaks(
    line: str, value: str, escape: str
) -> None:
    """Escapes inside ``://``, ``user:pass@`` or between ``KEY`` and ``=``: every offset
    of the whole line, not only of the secret."""
    assert not _leaks(value, redact(line + "\n"))
    for cut in range(len(line) + 1):
        out = redact(f"{line[:cut]}{escape}{line[cut:]}\n")
        assert not _leaks(value, out), (escape, cut, out)


_DIGIT_TOKENS = [
    "ghp_FaKe0123m4567890123456789abcdefXYZab",
    "ghp_FaKe01234567890K123456789abcdefXYZab",
    "AKIA1234K5678ABCDEFG",
    "AKIA12345678ABCDEFGH",
    "sk-ant-api03-12m34FaKe0123456789abcdefXYZFaKe0123456789",
]


@pytest.mark.parametrize("token", _DIGIT_TOKENS)
@pytest.mark.parametrize("partial", [f"{ESC}[", f"{ESC}[1;", f"{ESC}[0;", "\x9b"])
def test_sgr_or_el_made_from_a_tokens_tail_never_leaks(token: str, partial: str) -> None:
    """A partial CSI right after a token character whose parameters swallow the token's
    digits and whose final byte is the token's ``m`` or ``K`` looks like SGR/EL."""
    assert "[REDACTED:" in redact(f"x {token} y\n"), token
    for cut in range(1, len(token)):
        out = redact(f"x {token[:cut]}{partial}{token[cut:]} y\n")
        assert not _leaks(token, out), (cut, out)


# ---------------------------------------------------------------------------
# Ruling 62m: the three parser differentials from the review of f711271
# ---------------------------------------------------------------------------


def test_fast_skip_compares_positions_not_counts() -> None:
    """The same secret twice: once broken in the view but whole once stripped
    (``K ESC[m EY``), once whole in the view but broken once stripped (``_ ESC[K EY``,
    the EL took the ``K``). Equal counts must not hide the second."""
    value = "Zx9vQ2mK7pLrT4wB8nH3"
    line = f"a API_K{ESC}[mEY={value} b API_{ESC}[KEY={value}\n"
    out = redact(line)
    assert not _leaks(value, out), out


@pytest.mark.parametrize("partial", [f"{ESC}[1:", f"{ESC}[38:5:", f"{ESC}[1;2:", "\x9b4:"])
@pytest.mark.parametrize("token", _DIGIT_TOKENS)
def test_csi_parameters_ending_in_a_colon_never_leak(token: str, partial: str) -> None:
    """Colon sub-parameters (``ESC [38:5:``) swallow a token's digits like ``;`` does."""
    for cut in range(1, len(token)):
        out = redact(f"x {token[:cut]}{partial}{token[cut:]} y\n")
        assert not _leaks(token, out), (cut, out)


@pytest.mark.parametrize("partial", [f"{ESC}[", f"{ESC}[1;", "\x9b"])
@pytest.mark.parametrize("token", _DIGIT_TOKENS)
def test_cr_between_a_token_and_an_escape_is_transparent(token: str, partial: str) -> None:
    """A ``\\r`` (kept until after masking) between the token's head and the escape that
    swallowed its tail still selects the line for the lenient views."""
    for cut in range(1, len(token)):
        out = redact(f"x {token[:cut]}\r{partial}{token[cut:]} y\n")
        assert not _leaks(token, out), (cut, out)
