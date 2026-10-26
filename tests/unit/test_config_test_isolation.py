"""Direct Config construction must never select an owner's persistent state."""

import os
from pathlib import Path

from agent_host.config import Config


def test_direct_config_defaults_use_isolated_home():
    isolated_home = Path(os.environ["CFFIXED_USER_HOME"])
    config = Config(gemini_api_key="synthetic-test-key")
    assert config.audit_log_path.is_relative_to(isolated_home)
    assert config.memory_root.is_relative_to(isolated_home)


def test_python_and_subprocess_home_defaults_agree():
    assert Path.home() == Path(os.environ["HOME"])
    assert Path.home() == Path(os.environ["CFFIXED_USER_HOME"])
