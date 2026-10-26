"""The test suite must keep native document frameworks out of the owner's home."""

import sys
from pathlib import Path

from agent_host.adapters.tools.files import process


def test_document_worker_uses_temporary_foundation_home(tmp_path, monkeypatch):
    home = tmp_path / "native-home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("CFFIXED_USER_HOME", str(home))
    # The failing version is safe too: Foundation may resolve the owner path,
    # but the shared test sandbox denies owner-home access outside the worktree.
    output = process.run_bounded(
        [sys.executable, "-c", "import Foundation; print(Foundation.NSHomeDirectory())"],
        timeout=5, max_output=4096, isolate=True,
    )
    assert Path(output.decode().strip()).resolve() == home.resolve()


def test_document_worker_runtime_access_does_not_open_the_owner_home():
    # Query only whether directory access is refused; never print owner filenames.
    output = process.run_bounded(
        [sys.executable, "-B", "-c", """import os, pwd
try:
    os.listdir(pwd.getpwuid(os.getuid()).pw_dir)
except PermissionError:
    print("blocked")
else:
    print("escaped")
"""],
        timeout=5, max_output=4096, isolate=True,
    )
    assert output.strip() == b"blocked"
