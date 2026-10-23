"""The launchers' Python-env check must import only modules the lock installs.

Lane B removed unified-planning, but start_latest_app.sh and run_backend.sh still
imported it to decide whether the env was ready. The check always failed, so every
launch ran a full `poetry install --sync`. It must also cover the new runtime deps.
"""

import ast
import importlib.util
import re
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]


def _launcher_modules(script: Path) -> list[str]:
    match = re.search(r"import_module\(name\) for name in \(([^)]*)\)", script.read_text())
    assert match, f"{script.name}: dependency check not found"
    return list(ast.literal_eval("(" + match.group(1) + ")"))


@pytest.mark.parametrize("script", ["scripts/start_latest_app.sh", "scripts/run_backend.sh"])
def test_launcher_dependency_check_imports_only_installed_modules(script: str) -> None:
    """A retired dependency in the check forces a Poetry sync on every launch."""
    modules = _launcher_modules(REPO / script)
    assert "unified_planning" not in modules
    missing = [name for name in modules if importlib.util.find_spec(name) is None]
    assert missing == [], missing
    for required in ("trafilatura", "playwright", "docx", "openpyxl", "pptx"):
        assert required in modules, f"{script} does not check {required}"
