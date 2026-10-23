"""The test suite must keep native document frameworks out of the owner's home."""

import json
import os
import pwd
import sys
from pathlib import Path

from agent_host.adapters.tools.files import process


def test_document_worker_uses_temporary_foundation_home(tmp_path, monkeypatch):
    home = tmp_path / "native-home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("CFFIXED_USER_HOME", str(home))
    # The failing version is safe too: Foundation may resolve the owner path,
    # but the probe cannot read/write that Library or write any owner files.
    owner = pwd.getpwuid(os.getuid()).pw_dir
    profile = (
        '(version 1)(allow default)(deny network*)'
        f'(deny file* (subpath {json.dumps(owner + "/Library")}))'
        f'(deny file-write* (subpath {json.dumps(owner)}))'
        '(deny mach-lookup (global-name "com.apple.securityd"))'
    )
    monkeypatch.setattr(process, "_NO_NETWORK_PROFILE", profile)
    output = process.run_bounded(
        [sys.executable, "-c", "import Foundation; print(Foundation.NSHomeDirectory())"],
        timeout=5, max_output=4096, isolate=True,
    )
    assert Path(output.decode().strip()).resolve() == home.resolve()
