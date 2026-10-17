"""Every backend module must import.

Many plugin handlers are only imported lazily at server startup, so a broken
import (e.g. a re-export removed by an automated unused-import fix) would
otherwise only surface when the app is launched.
"""

from __future__ import annotations

import importlib
import pkgutil

import pytest

import agent_host

_MODULES = sorted(m.name for m in pkgutil.walk_packages(agent_host.__path__, "agent_host."))


@pytest.mark.parametrize("module_name", _MODULES)
def test_module_imports(module_name: str) -> None:
    importlib.import_module(module_name)
