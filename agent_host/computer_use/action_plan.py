"""Short routines amortize model calls; every step still crosses the live safety path."""

from typing import Any
from agent_host.computer_use.targets import validate_expectation, validate_selector

ROUTINE_ACTIONS = frozenset({"click", "scroll", "read_text", "key"})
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
        expectation = validate_expectation(step["expect"])
        result.append({"action": name, "args": dict(args), "expect": expectation})
    return result
