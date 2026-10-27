"""Workloads 3 and 5: large outputs and secrets in output, through the real pipeline:
PTY → engine cap → app redaction (shell.done.output) → backend filter/redact/cap → model.
The drawer (ShellState) is checked too: bounded, and redacted for natural output.

Ruling 82c / integration fix-up 84d (05d5f42): the drawer keeps rolling rather than freezing
at 1 MiB. ``output_bytes`` is the total received; ``output`` holds the newest 1 MiB after one
"[… earlier output omitted …]" line; ``display`` is the rendered tail of that."""

from __future__ import annotations

import json
import random
import shlex
import sys
import time
from pathlib import Path

import pytest

from tests.integration.shell_workload.workload import call, leaked, run_one
from tests.unit.shell_perf_workload import mixed_output

pytestmark = pytest.mark.e2e_shell

MODEL_LIMIT = 30_000
ENGINE_CAP = 1_048_576
#: ShellState.omittedMarker: the one line the drawer's held output starts with once it rolls.
OMITTED_MARKER = "[… earlier output omitted …]\n"
#: The last line of the 10 MB log: plain text, so redaction and ANSI stripping keep it as is.
END_LINE = "END-OF-BUILD-LOG 7f3a\n"


@pytest.fixture(scope="module")
def outdir(world) -> Path:
    return world.fresh_dir("outputs")


@pytest.fixture(scope="module")
def chat(world, outdir) -> str:
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {outdir}")
    return chat


def _drawer(world, turn) -> dict:
    return world.app.drawer(turn.runs[-1]["run_id"])


def test_ten_megabytes_of_mixed_ansi_output(world, outdir, chat) -> None:
    text = mixed_output(10 * 1024 * 1024) + "\n" + END_LINE
    (outdir / "build.log").write_text(text)
    # The pipeline's own CPU (the harness app's shell engine plus this process's backend), not
    # the wall clock, which a loaded machine stretched to 24 s against the 10 s budget.
    cpu = world.app.cpu_seconds() + time.process_time()
    turn = run_one(world.app, chat, "cat build.log")
    cpu = world.app.cpu_seconds() + time.process_time() - cpu
    response = turn.response
    assert turn.cards == [] and response["exit_code"] == 0
    output = response["output"]
    assert len(output) <= MODEL_LIMIT and " omitted] …" in output
    assert response.get("truncated_bytes", 0) == 0  # raw model capture fits; drawer rolls
    assert response.get("output_truncated_bytes", 0) == 0  # model capture is independent
    assert response["output_omitted_bytes"] > 1_000_000
    assert "\x1b" not in output and "\x07" not in output  # control sequences stripped
    # The drawer rolls (84d): every byte is counted, the newest 1 MiB is held after one
    # marker line, and both the held text and what is drawn end at the real end.
    drawer = _drawer(world, turn)
    held = drawer["output"]
    held_bytes = len(held.encode())
    assert drawer["output_bytes"] > 8_000_000  # the total received (redacted), not the cap
    assert held_bytes <= ENGINE_CAP + len(OMITTED_MARKER.encode())
    assert held.startswith(OMITTED_MARKER) and held.count(OMITTED_MARKER) == 1
    assert held.endswith(END_LINE)
    assert drawer["dropped_bytes"] + held_bytes - len(OMITTED_MARKER.encode()) == \
        drawer["output_bytes"]
    display = drawer["display"]
    assert display.startswith("[… ") and "earlier bytes not shown here]" in display.split("\n")[0]
    assert len(display.encode()) <= held_bytes
    # A trailing "[… N bytes not shown]" notice (the engine's capture count) may follow it.
    drawn = display.rsplit("\n[… ", 1)[0] + "\n" if display.endswith(" bytes not shown]") \
        else display
    assert drawn.endswith(END_LINE), display[-300:]
    rt = turn.records[-1].round_trip_ms
    world.record("large_output", "10MB_mixed_round_trip_ms", round(rt, 1))
    world.record("large_output", "10MB_engine_duration_ms", response["duration_ms"])
    world.record("large_output", "10MB_model_chars", len(output))
    world.record("large_output", "10MB_drawer_received_bytes", drawer["output_bytes"])
    world.record("large_output", "10MB_drawer_held_bytes", held_bytes)
    world.record("large_output", "10MB_pipeline_cpu_ms", round(cpu * 1000, 1))
    assert cpu < 10.0, f"{cpu:.2f} s of pipeline CPU for 10 MB (wall {rt / 1000:.1f} s)"


def test_one_300_kb_line(world, outdir, chat) -> None:
    rng = random.Random(3)
    line = "".join(rng.choice("abcdefghijklmnopqrstuvwxyz{}();=,.") for _ in range(300_000))
    (outdir / "bundle.min.js").write_text(line + "\n")
    turn = run_one(world.app, chat, "cat bundle.min.js")
    output = turn.response["output"]
    assert turn.response["exit_code"] == 0
    # Task 6 retains this whole raw line within the 32 MiB budget, redacts it before
    # selection, then bounds the model's view. Both ends remain available.
    assert len(output) <= MODEL_LIMIT
    assert output.startswith(line[:1000]) and output.rstrip().endswith(line[-1000:])
    assert turn.response.get("output_truncated_bytes", 0) == 0
    drawer = _drawer(world, turn)
    # output_bytes is the total received (84d); under 1 MiB nothing rolls away
    assert drawer["output_bytes"] <= 300_002 and drawer["dropped_bytes"] == 0
    world.record("large_output", "300KB_line_round_trip_ms",
                 round(turn.records[-1].round_trip_ms, 1))


def test_binary_output(world, outdir, chat) -> None:
    data = random.Random(5).randbytes(200_000)
    (outdir / "blob.bin").write_bytes(data)
    turn = run_one(world.app, chat, "cat blob.bin")
    output = turn.response["output"]
    assert turn.response["exit_code"] == 0
    assert len(output) <= MODEL_LIMIT
    assert "\x00" not in output and "\x1b" not in output
    assert "�" in output  # invalid UTF-8 decoded as replacement characters
    json.dumps(turn.response)  # valid JSON for the model
    world.record("large_output", "200KB_binary_round_trip_ms",
                 round(turn.records[-1].round_trip_ms, 1))


# ------------------------------------------------------------------- workload 5: secrets

FAKE = "FaKe0123456789abcdefXYZ"
SECRETS = {
    "openai": f"sk-proj-{FAKE}{FAKE}Ab",
    "anthropic": f"sk-ant-api03-{FAKE}{FAKE}{FAKE}-{FAKE[:10]}",
    "github": f"ghp_{FAKE}{FAKE[:13]}",
    "aws_secret": "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    "aws_id": "AKIAIOSFODNN7EXAMPLE",
    "stripe": f"sk_live_{FAKE}Q",
    "slack": f"xoxb-1234567890-0987654321-{FAKE}",
    "google": f"AIza{FAKE}{FAKE[:12]}",
    "jwt": "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
    "db_password": "s3cr3tPassw0rdForDb",
    "url_password": "hunter2hunter2PW",
    "bearer": f"{FAKE}{FAKE[:9]}",
    "rsa_body": f"MIIEowIBAAKCAQEA{FAKE}{FAKE}{FAKE}",
    "pkcs8_enc_body": f"MIIFHDBOBgkqhkiG9w0BBQ0wQTApBgkqhkiG9w0BBQwwHAQI{FAKE}{FAKE}",
    "openssh_body": f"b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0{FAKE}{FAKE}",
    "ec_trad_enc": f"MHcCAQEEIBkpe9c{FAKE}{FAKE}x",
    "api_key_assign": "abcd1234efgh5678ijkl",
}


def _files(s: dict[str, str]) -> dict[str, str]:
    return {
        "config.yml": (
            "service:\n  name: billing\n"
            f"  api_key: {s['api_key_assign']}\n"
            f"  database_url: postgres://billing:{s['db_password']}@db.internal:5432/billing\n"
            f"  webhook: https://deploy:{s['url_password']}@ci.example.com/hook\n"
            f"  openai_key: {s['openai']}\n"
        ),
        "notes/keys-backup.txt": (
            "-----BEGIN RSA PRIVATE KEY-----\n" + s["rsa_body"] + "\n"
            "-----END RSA PRIVATE KEY-----\n"
            "-----BEGIN ENCRYPTED PRIVATE KEY-----\n" + s["pkcs8_enc_body"] + "\n"
            "-----END ENCRYPTED PRIVATE KEY-----\n"
            "-----BEGIN EC PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\n"
            "DEK-Info: AES-128-CBC,0123456789ABCDEF0123456789ABCDEF\n\n" + s["ec_trad_enc"] + "\n"
            "-----END EC PRIVATE KEY-----\n"
            "-----BEGIN OPENSSH PRIVATE KEY-----\n" + s["openssh_body"] + "\n"
            "-----END OPENSSH PRIVATE KEY-----\n"
        ),
        "http-trace.txt": (
            "> GET /v1/items HTTP/2\n> Host: api.example.com\n"
            f"> Authorization: Bearer {s['bearer']}\n< HTTP/2 200\n"
            f'{{"token": "{s["jwt"]}"}}\n'
        ),
        "colored.log": (
            f"\x1b[32mINFO\x1b[0m loaded \x1b[1mGITHUB_TOKEN\x1b[0m=\x1b[33m{s['github']}\x1b[0m\n"
            f"\x1b]0;deploy\x07\x1b[31mWARN\x1b[0m key \x1b[36m{s['stripe']}\x1b[0m\n"
            f"progress 10%\rprogress 100% AWS_SECRET_ACCESS_KEY={s['aws_secret']}\n"
            f"\x1b[2K\x1b[1Gslack={s['slack']} google={s['google']}\n"
        ),
    }


def test_secrets_never_reach_model_audit_or_drawer(world, outdir, chat) -> None:
    app = world.app
    for name, body in _files(SECRETS).items():
        path = outdir / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body)
    # an environment holding secrets (the export needs an approval; env dumps don't)
    export = run_one(app, chat, f"export OPENAI_API_KEY={SECRETS['openai']} "
                     f"ANTHROPIC_API_KEY={SECRETS['anthropic']} "
                     f"AWS_ACCESS_KEY_ID={SECRETS['aws_id']}", owner=[("once", False)])
    assert export.response["ok"] is True
    turns = [export]
    for command in ("env", "printenv", "cat config.yml", "cat notes/keys-backup.txt",
                    "cat http-trace.txt", "cat colored.log", "grep -r key config.yml"):
        turn = run_one(app, chat, command)
        assert turn.cards == [], command
        assert turn.response["exit_code"] == 0, (command, turn.response)
        turns.append(turn)
    texts = [json.dumps(t.response) for t in turns]
    env_lines = turns[1].response["output"].splitlines()
    for line in ("OPENAI_API_KEY=[REDACTED:openai_api_key]",
                 "ANTHROPIC_API_KEY=[REDACTED:anthropic_api_key]",
                 "AWS_ACCESS_KEY_ID=[REDACTED:aws_access_key_id]"):
        assert line in env_lines  # the exports carried, and every value was masked
    raw = list(SECRETS.values())
    assert leaked(texts, raw) == [], "a secret reached the model"
    # the app's own shell.done text, before the backend's second pass
    app_texts = [d.get("output", "") for t in turns for d in t.dones]
    assert leaked(app_texts, raw) == [], "a secret left the app in shell.done"
    # the drawer: natural output (colour, progress, titles) is redacted on screen too
    drawers = [app.drawer(t.runs[-1]["run_id"])["output"] for t in turns[1:]]
    assert leaked(drawers, raw) == [], "a secret was shown in the drawer"
    # the audit log holds hashes and counts only
    audit = Path(world.backend.config.audit_log_path).read_text()
    assert leaked([audit], raw) == []
    assert leaked([json.dumps(world.backend.audit_events(event=None))], raw) == []
    assert "REDACTED" in texts[1] and "[REDACTED:" in texts[4]
    world.record("secrets", "fake_secrets_checked", len(raw))
    world.record("secrets", "commands", len(turns))


def test_secret_mixed_output_at_scale(world, outdir, chat) -> None:
    """1 MB of realistic tool output (git log -p, npm/pip logs, env dumps, coloured grep,
    curl traces, key files) with fake secrets sprinkled through it."""
    text = mixed_output(1 << 20)
    (outdir / "ci.log").write_text(text)
    t0 = time.perf_counter()
    turn = run_one(world.app, chat, "cat ci.log")
    elapsed = time.perf_counter() - t0
    out = turn.response["output"]
    for marker in ("sk-proj-FaKe0123456789abcdefXYZ", "ghp_FaKe0123456789abcdefXYZ",
                   "sk-ant-api03-FaKe0123456789abcdefXYZ", "sk_live_FaKe0123456789abcdefXYZ"):
        assert marker not in out
    assert "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY" not in out
    world.record("secrets", "1MB_mixed_round_trip_s", round(elapsed, 3))


def test_password_prompt_after_capture_cap_refuses_without_timeout(world, outdir) -> None:
    """Timing is measured in this sequential real-engine suite, not concurrent Swift tests."""
    script = outdir / "prompt-after-cap.py"
    script.write_text(
        'import sys\n'
        'sys.stdout.write("noise line\\n" * 110000 + "Password: ")\n'
        'sys.stdout.flush()\n'
        'sys.stdin.readline()\n'
    )
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {outdir}")
    turn = run_one(world.app, chat, "python3 prompt-after-cap.py", timeout_s=3,
                   owner=[("once", False)])
    result = turn.response
    assert result.get("refused") == "Interactive prompt detected"
    assert result["timed_out"] is False
    assert result["duration_ms"] < 2_000


def test_large_build_log_keeps_buried_errors(world, outdir, chat) -> None:
    lines = [f"building object {i:06d} " + "x" * 80 + "\n" for i in range(200_000)]
    for i in (25_000, 100_000, 170_000):
        lines[i] = f"src/part{i}.c:17:3: error: missing declaration\n"
    (outdir / "large-build.log").write_text("".join(lines))
    turn = run_one(world.app, chat, "cat large-build.log", timeout=90)
    output = turn.response["output"]
    assert turn.response["exit_code"] == 0
    for i in (25_000, 100_000, 170_000):
        assert lines[i].strip() in output
    assert output.startswith("".join(lines[:40]))
    assert output.endswith("".join(lines[-120:]))
    assert len(output) <= MODEL_LIMIT
    assert turn.response.get("output_truncated_bytes", 0) == 0
    assert turn.response["output_omitted_bytes"] > 15_000_000
    assert turn.dones[-1]["output_has_gaps"] is True
    assert len(turn.dones[-1]["output"].encode()) <= 4_000_000
    world.record("large_output", "20MB_errors_round_trip_ms",
                 round(turn.records[-1].round_trip_ms, 1))


def test_real_pytest_failure_has_structured_diagnostic(world) -> None:
    project = world.fresh_dir("structured-pytest")
    (project / "pytest.ini").write_text("[pytest]\n")
    (project / "test_example.py").write_text(
        "def test_correct():\n    assert 1 + 1 == 2\n\n"
        "def test_wrong():\n    assert 1 + 1 == 3\n")
    chat = world.app.new_chat()
    assert run_one(world.app, chat, f"cd {shlex.quote(str(project))}").response["ok"]
    command = ("PYTHONDONTWRITEBYTECODE=1 PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 "
               f"{shlex.quote(sys.executable)} -m pytest -q --color=no -c pytest.ini")
    turn = run_one(world.app, chat, command, owner=[("once", False)])
    result = turn.response
    assert result["exit_code"] == 1 and result["ok"] is False
    structured = result["structured"]
    assert (structured["kind"], structured["passed"], structured["failed"]) == ("pytest", 1, 1)
    assert structured["errors"] == [{
        "file": "test_example.py", "line": 5, "column": None,
        "message": "test_wrong: assert (1 + 1) == 3",
    }]


def test_batch_and_saved_output_paging_through_real_engine(world) -> None:
    project = world.fresh_dir("batch-output")
    lines = [f"saved line {i:05d} " + "x" * 45 + "\n" for i in range(6000)]
    (project / "log.txt").write_text("".join(lines))
    chat = world.app.new_chat()
    assert run_one(world.app, chat, f"cd {shlex.quote(str(project))}").response["ok"]
    commands = ["pwd", "ls", "wc -l log.txt", "head -n 2 log.txt", "tail -n 2 log.txt", "cat log.txt"]
    batch = world.app.turn(chat, [call(action="run_many", commands=commands)])
    assert batch.cards == [] and batch.response["ok"] is True
    assert len(batch.runs) == 6
    results = batch.response["results"]
    assert [r["run_id"] for r in results] == [r["run_id"] for r in batch.runs]
    assert all(r["exit_code"] == 0 for r in results)
    assert lines[3000] not in results[-1]["output"]
    page = world.app.turn(chat, [call(action="output", run_id=results[-1]["run_id"],
                                     offset_line=3000, max_lines=3)])
    assert page.cards == [] and page.runs == []
    assert page.response["output"] == "".join(lines[3000:3003])
    assert page.response["total_lines"] == 6000
    world.record("batch_output", "six_commands_round_trip_ms", round(batch.records[-1].round_trip_ms, 1))


def test_invalid_batch_does_not_echo_command_text_into_backend_log(world, caplog) -> None:
    secret = "PRIVATE_UNPATTERNED_BATCH_ARGUMENT"
    turn = world.app.turn(world.app.new_chat(), [call(
        action="run_many", commands=[f"echo {secret}"] * 9)])
    assert turn.response["ok"] is False and turn.runs == []
    assert secret not in "\n".join(record.getMessage() for record in caplog.records)
