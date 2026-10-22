"""Native browser navigation must not inherit risk from untrusted page titles."""

from dataclasses import asdict, replace

import pytest

from agent_host.computer_use.actions import validate_action
from agent_host.computer_use.guard import Guard, GuardCategory
from agent_host.computer_use.screen_state import parse_element
from tests.unit.test_cu_guard import el, screen


def tab(*, ancestry=("AXWindow", "AXTabGroup"), role="AXRadioButton"):
    payload = asdict(el(1, role, "Results for: dell s2722qc | Best Buy Canada"))
    payload["frame"] = list(payload["frame"])
    payload["actions"] = list(payload["actions"])
    payload["ancestry"] = list(ancestry)
    return parse_element(payload)


def verdict(state, name="click", **args):
    action = validate_action(name, {"intent": "Switch to Best Buy Canada tab", **args}, state)
    return Guard().check(action, state)


def test_best_buy_native_tab_is_navigation_not_a_purchase():
    assert verdict(screen(tab(), url="https://www.dell.com"), element_id=1) is None


@pytest.mark.parametrize(
    "ancestry,role",
    [
        ((), "AXRadioButton"),
        (("AXWindow", "AXWebArea", "AXTabGroup"), "AXRadioButton"),
        (("AXWindow", "AXTabGroup"), "AXButton"),
        (("AXGroup", "AXTabGroup"), "AXRadioButton"),
    ],
)
def test_website_or_unknown_control_named_best_buy_is_not_exempt(ancestry, role):
    result = verdict(screen(tab(ancestry=ancestry, role=role)), element_id=1)
    assert result is not None and result.category == GuardCategory.PURCHASE


def test_native_tab_provenance_does_not_exempt_other_apps():
    state = screen(tab(), app="Shop", bundle="com.example.shop")
    assert verdict(state, element_id=1).category == GuardCategory.PURCHASE


def test_native_tab_does_not_hide_an_overlapping_buy_button():
    state = screen(tab(), el(2, "AXButton", "Buy now"))
    assert verdict(state, element_id=1).category == GuardCategory.PURCHASE


@pytest.mark.parametrize("combo", ["cmd+shift+[", "cmd+shift+]"])
def test_browser_tab_shortcut_does_not_classify_retailer_name_in_intent(combo):
    state = screen(el(9, "AXWindow", "Dell"), url="https://www.dell.com")
    assert verdict(state, "key", combo=combo) is None


def test_tab_shortcut_keeps_credential_and_terminal_guards():
    secret = screen(el(2, "AXTextField", "Password", focused=True, secure=True))
    assert verdict(secret, "key", combo="cmd+shift+[").category == GuardCategory.CREDENTIAL
    terminal = screen(app="Terminal", bundle="com.apple.Terminal")
    assert verdict(terminal, "key", combo="cmd+shift+[").category == GuardCategory.SHELL


@pytest.mark.parametrize("combo", ["return", "space", "cmd+return"])
def test_purchase_activation_is_still_guarded(combo):
    state = screen(el(1, "AXButton", "Buy now", focused=True))
    assert verdict(state, "key", combo=combo).category == GuardCategory.PURCHASE


@pytest.mark.parametrize("ancestry", ["AXWindow", [1], ["AXWindow"] * 65])
def test_malformed_native_ancestry_is_rejected(ancestry):
    payload = asdict(el(1, "AXButton", "Buy now"))
    payload.update(
        frame=list(payload["frame"]), actions=list(payload["actions"]), ancestry=ancestry
    )
    with pytest.raises(ValueError, match="ancestry"):
        parse_element(payload)


def test_truncated_map_does_not_hide_possible_purchase_landing():
    state = replace(screen(tab()), truncated=True)
    assert verdict(state, element_id=1).category == GuardCategory.PURCHASE
