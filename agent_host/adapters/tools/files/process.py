"""Bound subprocess output, lifetime and resident memory on macOS.

Darwin rejects RLIMIT_AS/RLIMIT_DATA for this interpreter. Monitor the isolated
parser's RSS instead, so malformed documents cannot exhaust the agent host.
"""

import os
import subprocess
import tempfile
import time
from collections.abc import Sequence

from agent_host.contracts.types.errors import AdapterError


_SANDBOX_EXEC = "/usr/bin/sandbox-exec"
# Parsers need files and on-device frameworks (Vision OCR), never the network.
_NO_NETWORK_PROFILE = "(version 1)(allow default)(deny network*)"
_WORKER_ENVIRONMENT = (
    "PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "USER",
    "CFFIXED_USER_HOME", "__CFPREFERENCES_AVOID_DAEMON",
)


def isolated(command: Sequence[str]) -> tuple[list[str], dict[str, str]]:
    """The command under a no-network sandbox, and an environment with no secrets
    (no API keys, no AI_AGENT_* settings): untrusted documents are parsed there."""
    environment = {key: os.environ[key] for key in _WORKER_ENVIRONMENT if key in os.environ}
    if os.path.exists(_SANDBOX_EXEC):
        return [_SANDBOX_EXEC, "-p", _NO_NETWORK_PROFILE, *command], environment
    return list(command), environment


def run_bounded(command: Sequence[str], *, timeout: float, max_output: int,
                payload: bytes | None = None, pass_fds: tuple[int, ...] = (),
                cwd: str | None = None, memory_mb: int | None = None,
                isolate: bool = False) -> bytes:
    process = None
    environment: dict[str, str] | None = None
    if isolate:
        command, environment = isolated(command)
    try:
        with tempfile.TemporaryFile() as output:
            process = subprocess.Popen(
                list(command), stdin=subprocess.PIPE if payload is not None else subprocess.DEVNULL,
                stdout=output, stderr=subprocess.DEVNULL, pass_fds=pass_fds, cwd=cwd,
                env=environment,
            )
            if payload is not None and process.stdin is not None:
                process.stdin.write(payload)
                process.stdin.close()
            deadline = time.monotonic() + timeout
            while True:
                try:
                    process.wait(timeout=min(0.1, max(0.001, deadline - time.monotonic())))
                    break
                except subprocess.TimeoutExpired:
                    if time.monotonic() >= deadline:
                        raise AdapterError("Reader time limit exceeded", source="files") from None
                    if output.tell() > max_output:
                        raise AdapterError("Reader output limit exceeded", source="files")
                    if memory_mb is not None:
                        usage = subprocess.run(
                            ["/bin/ps", "-o", "rss=", "-p", str(process.pid)],
                            capture_output=True, timeout=1, check=False,
                        )
                        if usage.stdout.strip() and int(usage.stdout) > memory_mb * 1024:
                            raise AdapterError("Reader memory limit exceeded", source="files")
            if process.returncode != 0:
                raise AdapterError("Reader process failed", source="files")
            output.seek(0)
            result = output.read(max_output + 1)
            if len(result) > max_output:
                raise AdapterError("Reader output limit exceeded", source="files")
            return result
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        raise AdapterError("Reader process unavailable", source="files", cause=exc) from exc
    finally:
        if process is not None and process.poll() is None:
            process.kill()
            process.wait()
