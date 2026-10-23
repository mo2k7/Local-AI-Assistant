"""Task scope is explicitly approved host state, never a model self-grant."""

import importlib

import pytest

from agent_host.computer_use.actions import validate_action
from agent_host.computer_use.guard import Guard
from tests.unit.cu_live_fakes import el, screen


def scope_type():
    spec = importlib.util.find_spec("agent_host.contracts.types.computer_scope")
    assert spec is not None, "TaskScope contract is not implemented"
    return importlib.import_module(spec.name).TaskScope


def assess(raw, name, args, state):
    scope = scope_type().from_mapping(raw)
    module = importlib.import_module("agent_host.computer_use.permissions")
    action = validate_action(name, {"intent": "do requested work", **args}, state)
    return module.assess_permission(scope, action, state, Guard().check(action, state))


def test_research_scope_preapproves_only_named_navigation_hosts():
    raw = {"mode": "research", "hosts": ["www.example.com"]}
    state = screen(app="Safari", bundle="com.apple.Safari", url="https://old.example/")
    assert assess(
        raw, "navigate", {"url": "https://www.example.com/search?q=monitors"}, state
    ).preapproved
    assert not assess(raw, "navigate", {"url": "https://www.example.com.evil.test/"}, state).allowed


@pytest.mark.parametrize("label", ["Buy now", "Pay", "Delete", "Send", "Allow access"])
def test_research_scope_never_authorizes_consequential_buttons(label):
    state = screen(
        el(1, "AXButton", label),
        app="Safari",
        bundle="com.apple.Safari",
        url="https://www.example.com",
    )
    decision = assess(
        {"mode": "research", "hosts": ["www.example.com"]}, "click", {"element_id": 1}, state
    )
    assert not decision.allowed and not decision.preapproved


def test_research_allows_search_typing_but_not_message_composition():
    raw = {"mode": "research", "hosts": ["www.example.com"]}

    def page(role):
        return screen(
            el(1, role, "Search", focused=True),
            app="Safari",
            bundle="com.apple.Safari",
            url="https://www.example.com",
        )

    assert assess(
        raw, "type_text", {"element_id": 1, "text": "monitor"}, page("AXSearchField")
    ).allowed
    assert not assess(
        raw, "type_text", {"element_id": 1, "text": "message"}, page("AXTextArea")
    ).allowed


def test_document_scope_is_bound_to_exact_app_and_window():
    raw = {"mode": "document_edit", "apps": ["com.apple.TextEdit"], "windows": ["Draft"]}
    state = screen(el(1, "AXTextArea", "Text", focused=True), title="Draft")
    assert assess(raw, "type_text", {"element_id": 1, "text": "hello"}, state).allowed
    other = screen(el(1, "AXTextArea", "Text", focused=True), title="Private")
    assert not assess(raw, "type_text", {"element_id": 1, "text": "hello"}, other).allowed


@pytest.mark.parametrize(
    "raw",
    [
        {"mode": "research", "approved": True},
        {"mode": "research", "hosts": ["*.example.com"]},
        {"mode": "research", "hosts": ["example.com@evil.test"]},
        {"mode": "research", "hosts": []},
        {"mode": "document_edit", "apps": ["com.apple.TextEdit"]},
        {"mode": "all"},
    ],
)
def test_scope_rejects_self_grants_ambiguous_resources_and_incomplete_requests(raw):
    with pytest.raises(ValueError):
        scope_type().from_mapping(raw)


@pytest.mark.asyncio
async def test_live_scope_blocks_purchase_without_even_asking_to_expand_authority():
    from agent_host.computer_use.live_session import LiveSession
    from tests.unit.cu_live_fakes import Harness, act, done

    state = screen(
        el(1, "AXButton", "Buy now"),
        app="Safari",
        bundle="com.apple.Safari",
        url="https://www.example.com",
    )
    h = Harness([act("click", element_id=1), done("Research finished")], [state])
    h.session = LiveSession(
        h.reasoner,
        h.screen,
        h.actuator,
        h.ui,
        h.guard,
        h.prompt,
        h.audit,
        h.session._policy,
        scope=scope_type().from_mapping({"mode": "research", "hosts": ["www.example.com"]}),
    )
    await h.run("Research monitors")
    assert h.actuator.payloads == []
    assert h.prompt.asked == []
    assert "scope" in h.reasoner.calls[1]["history"][-1].note


@pytest.mark.asyncio
async def test_live_scope_preapproved_navigation_still_audits_before_act():
    from agent_host.computer_use.live_session import LiveSession
    from tests.unit.cu_live_fakes import Harness, act, done

    state = screen(app="Safari", bundle="com.apple.Safari", url="https://www.example.com")
    h = Harness([act("navigate", url="https://www.example.com/search?q=monitors"), done()], [state])
    h.session = LiveSession(
        h.reasoner,
        h.screen,
        h.actuator,
        h.ui,
        h.guard,
        h.prompt,
        h.audit,
        h.session._policy,
        scope=scope_type().from_mapping({"mode": "research", "hosts": ["www.example.com"]}),
    )
    assert (await h.run("Research monitors")).ok
    assert len(h.actuator.payloads) == 1
    assert h.prompt.asked == []
    kinds = [kind for kind, _ in h.log.events]
    assert kinds.index("audit") < kinds.index("act")
    # The scope grant replaces the card, not the guard record.
    guards = [r for r in h.audits if r.get("type") == "computer_guard"]
    assert [(g["category"], g["decision"], g.get("scope")) for g in guards] == [
        ("send_submit", "task", True)
    ]


def test_research_search_field_submit_keeps_the_guard_card():
    # Page content picks its own AX role, so "AXSearchField" is not proof of a search box.
    state = screen(
        el(1, "AXSearchField", "Search", focused=True),
        app="Safari",
        bundle="com.apple.Safari",
        url="https://www.example.com",
    )
    decision = assess(
        {"mode": "research", "hosts": ["www.example.com"]}, "key", {"combo": "return"}, state
    )
    assert decision.allowed and not decision.preapproved


@pytest.mark.parametrize(
    "destination,allowed",
    [
        ("https://www.example.com/article", True),
        ("https://outside.example/article", False),
        ("Article", False),
        ("https://www.example.com:invalid/article", False),
    ],
)
def test_research_link_requires_known_allowed_destination(destination, allowed):
    state = screen(
        el(1, "AXLink", "Article", value=destination),
        app="Safari",
        bundle="com.apple.Safari",
        url="https://www.example.com/",
    )
    assert (
        assess(
            {"mode": "research", "hosts": ["www.example.com"]}, "click", {"element_id": 1}, state
        ).allowed
        is allowed
    )


def test_research_cannot_switch_to_an_unobserved_tab():
    state = screen(app="Safari", bundle="com.apple.Safari", url="https://www.example.com/")
    assert not assess(
        {"mode": "research", "hosts": ["www.example.com"]}, "key", {"combo": "cmd+shift+]"}, state
    ).allowed


def test_document_scope_can_open_only_exact_authorized_bundle():
    raw = {"mode": "document_edit", "apps": ["com.apple.TextEdit"], "windows": ["Draft"]}
    assert assess(raw, "open_app", {"name": "com.apple.TextEdit"}, screen()).allowed
    assert not assess(raw, "open_app", {"name": "com.apple.Notes"}, screen()).allowed
