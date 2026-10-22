"""Unique semantic targeting and read-only state expectations."""

from collections.abc import Mapping
from typing import Any

from agent_host.computer_use.screen_state import Element, ScreenState


def validate_selector(raw: object) -> dict[str, Any]:
    if not isinstance(raw, Mapping) or set(raw) - {
        "bundle",
        "window",
        "role",
        "label",
        "ancestors",
    }:
        raise ValueError("Invalid semantic selector")
    for key in ("bundle", "window", "role", "label"):
        if (
            not isinstance(raw.get(key), str)
            or len(raw[key]) > 500
            or (key != "label" and not raw[key])
        ):
            raise ValueError("Selector requires exact bundle, window, role and label")
    ancestry = raw.get("ancestors", [])
    if (
        not isinstance(ancestry, list)
        or len(ancestry) > 64
        or any(not isinstance(a, str) or not a.startswith("AX") or len(a) > 64 for a in ancestry)
    ):
        raise ValueError("Invalid selector ancestry")
    return {**raw, "ancestors": list(ancestry)}


def resolve_selector(raw: object, state: ScreenState) -> Element:
    selector = validate_selector(raw)
    if (
        state.tier != "ax"
        or state.bundle_id != selector["bundle"]
        or state.window_title != selector["window"]
    ):
        raise ValueError("Selector app/window no longer matches")
    candidates = [
        e
        for e in state.elements
        if e.role == selector["role"]
        and e.label == selector["label"]
        and e.enabled
        and e.frame[2] > 0
        and e.frame[3] > 0
        and (not selector["ancestors"] or e.ancestry == tuple(selector["ancestors"]))
    ]
    if len(candidates) != 1:
        raise ValueError("Semantic target is missing or ambiguous; no input was sent")
    return candidates[0]


def validate_expectation(raw: object) -> dict[str, str]:
    if (
        not isinstance(raw, Mapping)
        or not raw
        or set(raw) - {"bundle", "window", "url", "text", "role", "label", "fullscreen"}
    ):
        raise ValueError("Expectation must name an app, window, URL, text or element")
    if any(not isinstance(v, str) or not v or len(v) > 2000 for v in raw.values()):
        raise ValueError("Invalid expectation value")
    if "fullscreen" in raw and raw["fullscreen"] not in {"true", "false"}:
        raise ValueError("Fullscreen expectation must be 'true' or 'false'")
    return dict(raw)


def expectation_met(raw: object, state: ScreenState) -> bool:
    expected = validate_expectation(raw)
    values = {"bundle": state.bundle_id, "window": state.window_title, "url": state.url}
    if any(expected[k] != values[k] for k in values if k in expected):
        return False
    if "fullscreen" in expected and state.window_fullscreen is not (
        expected["fullscreen"] == "true"
    ):
        return False
    elements = [e for e in state.elements if not e.secure and e.enabled]
    if "role" in expected or "label" in expected:
        elements = [
            e
            for e in elements
            if ("role" not in expected or e.role == expected["role"])
            and ("label" not in expected or e.label == expected["label"])
        ]
        if len(elements) != 1:
            return False
    return "text" not in expected or any(
        expected["text"] in v for e in elements for v in (e.label, e.value)
    )
