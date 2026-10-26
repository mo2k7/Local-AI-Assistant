"""Load the install's dotenv without granting it control of security defaults (A-17)."""

import os

from dotenv import dotenv_values

from agent_host import config

# Positive list: future flags are process-only unless reviewed here. In particular,
# backend roots, IPC, auth, audit, privacy, executable paths and budgets never come
# from a file the model might previously have been allowed to change.
_DOTENV_KEYS = frozenset({
    "GOOGLE_API_KEY", "AI_AGENT_MODEL_NAME", "AI_AGENT_VERTEX_PROJECT",
    "AI_AGENT_VERTEX_LOCATION", "GOOGLE_CLOUD_PROJECT", "GOOGLE_CLOUD_LOCATION",
})


def load_dotenv() -> bool:
    """Keep launch authority intact; no ancestor search and no secret interpolation."""
    launch = dict(os.environ)
    if launch.get("PYTHON_DOTENV_DISABLED", "").lower() in {"1", "true", "t", "yes", "y"}:
        return False
    values = dotenv_values(config._get_project_root().resolve() / ".env", interpolate=False)
    for key in _DOTENV_KEYS:
        value = values.get(key)
        if key not in launch and value is not None:
            os.environ.setdefault(key, value)
    return bool(values)
