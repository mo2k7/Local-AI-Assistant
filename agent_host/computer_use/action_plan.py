"""Short routines amortize model calls; every step still crosses the live safety path."""

from collections.abc import Mapping
from typing import Any
from agent_host.computer_use.targets import validate_expectation, validate_selector

ROUTINE_ACTIONS = frozenset({"click", "scroll", "read_text", "key", "type_text"})
#: A queued type_text may only insert or replace the whole value: never a selection edit.
ROUTINE_TYPE_MODES = frozenset({"insert", "replace_all"})
_ROUTINE_TYPE_ARGS = frozenset({"selector", "text", "mode"})
#: Return or Tab inside typed text submits or moves focus to a field nobody checked.
_ROUTINE_TYPE_FORBIDDEN = frozenset("\n\r\t")
ROUTINE_KEYS = frozenset(
    {
        "tab",
        "shift+tab",
        "escape",
        "up",
        "down",
        "left",
        "right",
        "pageup",
        "pagedown",
        "home",
        "end",
        "cmd+shift+[",
        "cmd+shift+]",
    }
)


def type_step_problem(args: Mapping[str, Any]) -> str | None:
    """Why a queued ``type_text`` step's ``text``/``mode`` cannot be batched, else ``None``.

    Never echoes the text: it may be private.
    """
    text, mode = args.get("text"), args.get("mode", "insert")
    if not isinstance(text, str):
        return "A queued type_text step needs text"
    if _ROUTINE_TYPE_FORBIDDEN.intersection(text):
        return "Queued text cannot contain a newline, return or tab; type it as a separate step"
    if not isinstance(mode, str) or mode not in ROUTINE_TYPE_MODES:
        return "Queued typing may only insert or replace_all"
    return None


def validate_plan(raw: object) -> list[dict[str, Any]]:
    if not isinstance(raw, list) or not 2 <= len(raw) <= 5:
        raise ValueError("A routine requires 2–5 bounded steps")
    result = []
    for step in raw:
        if not isinstance(step, dict) or set(step) != {"action", "args", "expect"}:
            raise ValueError("Every routine step needs action, args and expected state")
        name, args = step["action"], step["args"]
        if not isinstance(name, str) or name not in ROUTINE_ACTIONS or not isinstance(args, dict):
            raise ValueError("This action is not eligible for a routine")
        if name == "key":
            if set(args) - {"combo", "intent"} or args.get("combo") not in ROUTINE_KEYS:
                raise ValueError("Only navigation keys can be queued")
        else:
            if "element_id" in args or "x" in args or "y" in args or "selector" not in args:
                raise ValueError(
                    "Queued targets require semantic selectors, never stale IDs or points"
                )
            validate_selector(args["selector"])
            if name == "type_text":
                if set(args) - _ROUTINE_TYPE_ARGS:
                    raise ValueError("Queued typing takes only a selector, text and mode")
                problem = type_step_problem(args)
                if problem is not None:
                    raise ValueError(problem)
        expectation = validate_expectation(step["expect"])
        result.append({"action": name, "args": dict(args), "expect": expectation})
    return result
