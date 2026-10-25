"""Execute only launcher selection helpers with fully stubbed OS commands."""

from pathlib import Path
import hashlib
import os
import re
import shlex
import subprocess

import pytest

SOURCE = Path("scripts/start_latest_app.sh")


def run_helpers(body: str, tmp_path: Path):
    names = [
        "_pid_command",
        "_is_agent_process_command",
        "_has_target_pid",
        "_add_target_pid",
        "_add_target_pid_if_agent",
        "_collect_pids_by_substring",
        "_collect_related_pids",
        "_assert_backend_port_released",
        "_terminate_collected_pids",
        "cleanup",
        "_fresh_start_cleanup",
    ]
    source = SOURCE.read_text()
    definitions = []
    for name in names:
        match = re.search(r"^" + re.escape(name) + r"\(\) \{\n.*?^\}", source, re.M | re.S)
        assert match is not None, name
        definitions.append(match.group())
    marker_helper = re.search(r"^_pid_has_checkout_marker\(\) \{\n.*?^\}", source, re.M | re.S)
    if marker_helper:
        definitions.append(marker_helper.group())
    owned = tmp_path / "owned checkout"
    prelude = f"PROJECT_ROOT={shlex.quote(str(owned))}\nAI_AGENT_RUN_DIR={shlex.quote(str(owned / 'run'))}\n"
    prelude += """
TARGET_PIDS=()
TARGET_PGIDS=()
CURRENT_PGID=111
AI_AGENT_BACKEND_PORT=8765
AI_AGENT_CHECKOUT_ID=fixture-checkout-id
_collect_pids_from_pid_files() { :; }
_collect_pids_from_backend_port() { :; }
_collect_child_pids() { :; }
_clean_python_cache() { :; }
_rotate_artifacts() { :; }
sleep() { :; }
kill() { if [[ "$1" != '-0' ]]; then printf 'SIGNAL %s\\n' "$*"; fi; }
pgrep() { return 1; }
"""
    return subprocess.run(
        ["/bin/bash", "-c", "\n".join(definitions) + "\n" + prelude + body],
        capture_output=True,
        text=True,
        check=False,
        timeout=5,
    )


def test_generic_name_is_not_checkout_ownership(tmp_path):
    result = run_helpers(
        """
_is_agent_process_command '/tmp/foreign/.venv/bin/python -m agent_host.main --server'
""",
        tmp_path,
    )
    assert result.returncode != 0


@pytest.mark.parametrize("indent", ["", "  "])
def test_restart_selects_owned_backend_but_not_foreign_backend(tmp_path, indent):
    result = run_helpers(
        """
_collect_target_pgids() { :; }
ps() {
  if [[ "$*" == '-axo pid=,command=' ]]; then
    printf '%s\\n' '99991 /tmp/foreign/.venv/bin/python -m agent_host.main --server'
    printf '%s\\n' "99993 $PROJECT_ROOT/.venv/bin/python -m agent_host.main --server"
  elif [[ "$*" == '-p 99993 -o command=' ]]; then
    printf '%s\\n' "$PROJECT_ROOT/.venv/bin/python -m agent_host.main --server"
  elif [[ "$*" == '-p 99991 -o command=' ]]; then
    printf '%s\\n' '/tmp/foreign/.venv/bin/python -m agent_host.main --server'
  fi
}
_collect_related_pids
printf '%s\\n' "${TARGET_PIDS[@]}"
""".replace("'99991 ", f"'{indent}99991 ").replace('"99993 ', f'"{indent}99993 '),
        tmp_path,
    )
    assert result.returncode == 0, result.stderr
    assert "99993" in result.stdout
    assert "99991" not in result.stdout


def test_foreign_port_listener_is_left_running(tmp_path):
    result = run_helpers(
        """
lsof() { printf '%s\\n' 99992; }
_assert_backend_port_released
""",
        tmp_path,
    )
    assert "SIGNAL" not in result.stdout
    assert result.returncode != 0


def test_free_port_allows_startup(tmp_path):
    result = run_helpers(
        """
lsof() { return 1; }
_assert_backend_port_released
""",
        tmp_path,
    )
    assert result.returncode == 0
    assert "SIGNAL" not in result.stdout


def test_one_owned_pid_does_not_authorize_killing_its_process_group(tmp_path):
    result = run_helpers(
        """
TARGET_PIDS=(99993)
TARGET_PGIDS=(777)
_terminate_collected_pids
""",
        tmp_path,
    )
    assert result.returncode == 0, result.stderr
    assert "-777" not in result.stdout


def test_shared_app_requires_a_matching_checkout_marker(tmp_path):
    result = run_helpers(
        """
ps() {
  if [[ "$1" == 'eww' ]]; then
    printf '%s\\n' '/cache/AIAgent.app/Contents/MacOS/AIAgentApp AI_AGENT_CHECKOUT_ID=other-checkout'
  else
    printf '%s\\n' '/cache/AIAgent.app/Contents/MacOS/AIAgentApp'
  fi
}
_add_target_pid_if_agent 99994
printf '%s\\n' "${TARGET_PIDS[@]}"
""",
        tmp_path,
    )
    assert "99994" not in result.stdout


def test_matching_receipt_recognizes_owned_shared_app(tmp_path):
    result = run_helpers(
        """
ps() {
  if [[ "$1" == 'eww' ]]; then
    printf '%s\\n' '/cache/AIAgent.app/Contents/MacOS/AIAgentApp AI_AGENT_CHECKOUT_ID=fixture-checkout-id'
  else
    printf '%s\\n' '/cache/AIAgent.app/Contents/MacOS/AIAgentApp'
  fi
}
_add_target_pid_if_agent 99994
printf '%s\\n' "${TARGET_PIDS[@]}"
""",
        tmp_path,
    )
    assert "99994" in result.stdout


def test_env_setup_exports_the_checkout_identity_without_launching(tmp_path):
    script = Path("scripts/dev_env.sh").resolve()
    env = dict(os.environ, AI_AGENT_RUN_DIR=str(tmp_path / "run"), AI_AGENT_CHECKOUT_ID="spoofed")
    result = subprocess.run(
        [
            "/bin/bash",
            "-c",
            'source "$1" --run-id fixture; printf "%s" "$AI_AGENT_CHECKOUT_ID"',
            "fixture",
            str(script),
        ],
        capture_output=True,
        text=True,
        env=env,
        check=True,
        timeout=5,
    )
    assert result.stdout == hashlib.sha256(str(script.parent.parent).encode()).hexdigest()


def test_mentioning_an_owned_script_is_not_process_ownership(tmp_path):
    result = run_helpers(
        """
_is_agent_process_command "echo $PROJECT_ROOT/scripts/run_backend.sh"
""",
        tmp_path,
    )
    assert result.returncode != 0


def test_default_startup_locks_are_distinct_per_checkout():
    definition = re.search(r'^LOCK_FILE=".*"$', SOURCE.read_text(), re.M).group()
    script = "unset AI_AGENT_LOCK_FILE; AI_AGENT_CHECKOUT_ID=first; " + definition
    script += '\nprintf "%s\\n" "$LOCK_FILE"\nAI_AGENT_CHECKOUT_ID=second\n' + definition
    script += '\nprintf "%s\\n" "$LOCK_FILE"\n'
    result = subprocess.run(["/bin/bash", "-c", script], capture_output=True, text=True, check=True)
    first, second = result.stdout.splitlines()
    assert first != second


def test_process_environment_receipt_does_not_expose_other_values(tmp_path):
    result = run_helpers(
        """
ps() {
  if [[ "$1" == 'eww' ]]; then
    printf '%s\\n' 'AIAgentApp AI_AGENT_CHECKOUT_ID=fixture-checkout-id FIXTURE_SECRET=do-not-log-this-value'
  else
    printf '%s\\n' '/cache/AIAgent.app/Contents/MacOS/AIAgentApp'
  fi
}
_add_target_pid_if_agent 99994
printf '%s\\n' "${TARGET_PIDS[@]}"
""",
        tmp_path,
    )
    assert "99994" in result.stdout
    assert "do-not-log-this-value" not in result.stdout + result.stderr


@pytest.mark.parametrize("managed", ["0", "1"])
def test_frontend_forwards_checkout_identity_without_launching(managed):
    source = Path("scripts/run_frontend.sh").read_text()
    block = source[source.index("open_env=(") : source.index('echo "[frontend] Launching')]
    env = dict(os.environ, AI_AGENT_CHECKOUT_ID="fixture-checkout-id")
    script = (
        f"APP_MANAGED={managed}; PROJECT_ROOT=/tmp/fixture; AI_AGENT_BACKEND_URL=ws://127.0.0.1:1\n"
    )
    script += block + '\nprintf "%s\\n" "${open_env[@]}"\n'
    result = subprocess.run(
        ["/bin/bash", "-c", script], capture_output=True, text=True, env=env, check=True, timeout=5
    )
    assert "AI_AGENT_CHECKOUT_ID=fixture-checkout-id" in result.stdout.splitlines()


@pytest.mark.parametrize("owned", [False, True])
def test_exit_cleanup_checks_pid_ownership_and_never_kills_groups(tmp_path, owned):
    pid_file = tmp_path / "frontend.pid"
    pid_file.write_text("99995")
    command = (
        '"$PROJECT_ROOT/.venv/bin/python -m agent_host.main --server"'
        if owned
        else "'/tmp/foreign/AIAgentApp'"
    )
    result = run_helpers(
        f"""
LOCK_FILE={shlex.quote(str(tmp_path / "absent-lock"))}
FRONTEND_PID_FILE={shlex.quote(str(pid_file))}
BACKEND_PID_FILE={shlex.quote(str(tmp_path / "absent-pid"))}
SKIP_BACKEND=0
ps() {{ printf '%s\\n' {command}; }}
cleanup
""",
        tmp_path,
    )
    assert result.returncode == 0, result.stderr
    assert "-- -99995" not in result.stdout
    assert ("SIGNAL" in result.stdout) == owned


def test_active_unowned_lock_is_not_permission_to_signal(tmp_path):
    source = SOURCE.read_text()
    block = source[source.index("if ! _acquire_startup_lock;") : source.index("BACKEND_PID_FILE=")]
    result = run_helpers(
        """
_acquire_startup_lock() { return 1; }
_read_lock_pid() { printf '%s' 99996; }
rm() { :; }
LOCK_FILE=/tmp/fixture-do-not-create
"""
        + block,
        tmp_path,
    )
    assert result.returncode != 0
    assert "SIGNAL" not in result.stdout


def test_frontend_pid_resolution_ignores_other_checkout(tmp_path):
    source = Path("scripts/run_frontend.sh").read_text()
    helper = re.search(r"^_find_frontend_pid\(\) \{\n.*?^\}", source, re.M | re.S)
    # Execute the existing selection expression on RED, the helper on GREEN.
    selection = re.search(r'^    FRONTEND_PID=".*"$', source, re.M)
    assert selection is not None
    script = """
APP_BUNDLE='/tmp/owned checkout/AIAgent.app'
pgrep() { printf '%s\\n' 99998; }
ps() {
  printf '%s\\n' ' 99997 /tmp/owned checkout/AIAgent.app/Contents/MacOS/AIAgentApp'
  printf '%s\\n' ' 99998 /tmp/foreign/AIAgent.app/Contents/MacOS/AIAgentApp'
}
"""
    if helper is not None:
        script += helper.group() + "\n"
    script += selection.group() + '\nprintf "%s" "$FRONTEND_PID"'
    result = subprocess.run(["/bin/bash", "-c", script], capture_output=True, text=True, check=True)
    assert result.stdout == "99997"


def test_cleanup_does_not_remove_an_active_foreign_lock(tmp_path):
    lock = tmp_path / "launcher.lock"
    lock.write_text("99996")
    result = run_helpers(
        f"""
LOCK_FILE={shlex.quote(str(lock))}
ps() {{ :; }}
lsof() {{ return 1; }}
_fresh_start_cleanup
""",
        tmp_path,
    )
    assert result.returncode == 0, result.stderr
    assert lock.read_text() == "99996"


def test_relative_launcher_is_recognized_only_with_owned_environment(tmp_path):
    result = run_helpers(
        """
ps() {
  if [[ "$*" == '-axo pid=,command=' ]]; then
    printf '%s\\n' '99999 /bin/bash scripts/start_latest_app.sh'
  elif [[ "$1" == 'eww' ]]; then
    printf '%s\\n' '/bin/bash scripts/start_latest_app.sh AI_AGENT_CHECKOUT_ID=fixture-checkout-id'
  else
    printf '%s\\n' '/bin/bash scripts/start_latest_app.sh'
  fi
}
_collect_related_pids
printf '%s\\n' "${TARGET_PIDS[@]}"
""",
        tmp_path,
    )
    assert "99999" in result.stdout
