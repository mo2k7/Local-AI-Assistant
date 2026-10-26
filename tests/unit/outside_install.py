"""Byte-identical copies of repo fixtures, kept outside the agent's install folder.

`files` refuses every read, find and change inside the backend's install folder (D-07,
always blocked), and the repo's `tests/fixtures` live inside it. Tests that exercise the
readers therefore read copies from a temporary folder; the rule itself stays untouched.
"""

from __future__ import annotations

import atexit
import shutil
import tempfile
from pathlib import Path

_REPO_FILES = Path(__file__).parents[1] / "fixtures/files"
_COPY_ROOT = Path(tempfile.mkdtemp(prefix="agent-test-fixtures-"))
atexit.register(shutil.rmtree, _COPY_ROOT, True)

FILES_FIXTURES = Path(shutil.copytree(_REPO_FILES, _COPY_ROOT / "files"))
