"""Shell tool: command classification, secret redaction and output capping."""

from agent_host.adapters.tools.shell.classifier import (
    APP_CONTROL_REFUSAL,
    CommandAssessment,
    classify,
)
from agent_host.adapters.tools.shell.git_output import filter_git_output
from agent_host.adapters.tools.shell.output import DEFAULT_OUTPUT_LIMIT, cap_output
from agent_host.adapters.tools.shell.redact import redact

__all__ = [
    "APP_CONTROL_REFUSAL",
    "DEFAULT_OUTPUT_LIMIT",
    "CommandAssessment",
    "cap_output",
    "classify",
    "filter_git_output",
    "redact",
]
