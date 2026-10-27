"""Projects (Session 4): the Ring 0 names other sessions code against.

A project is today's workspace: its id is a workspace id, its memory scope is private, and
normal chats live in the general scope. The read-set rule lives in one place
(``MemoryScope.readable``) so the memory store and its readers can't disagree.
"""

from __future__ import annotations

import dataclasses

import pytest

from agent_host.contracts.types.domain import MemoryMode, SessionRecord
from agent_host.contracts.types.projects import (
    GENERAL_SCOPE,
    MemoryScope,
    is_project_id,
    scope_for_workspace,
)


@pytest.mark.parametrize("value", ["ledger-app", "thesis", "a", "x" * 64, "v1.2_final", "Ledger"])
def test_project_ids_are_workspace_ids(value: str) -> None:
    assert is_project_id(value)


@pytest.mark.parametrize("value", ["", "x" * 65, "general", "default", ".", "..", "a b", "../x", "a/b",
                                   "été", None, 7, "a\x00"])
def test_everything_else_is_not_a_project_id(value: object) -> None:
    assert not is_project_id(value)


@pytest.mark.parametrize("value", ["ledger-app", "Ledger", "a.b", "x" * 64, "x" * 65, "a b", ".", "..", "", "\u00e9"])
def test_a_project_id_is_exactly_a_workspace_id_except_the_reserved_ones(value: str) -> None:
    from agent_host.contracts.ports.access import is_workspace_id
    assert is_project_id(value) == is_workspace_id(value)
    assert not is_project_id("general") and not is_project_id("default")


def test_scopes_have_one_wire_form_each_way() -> None:
    project = MemoryScope("ledger-app")
    assert project.wire == "project:ledger-app"
    assert GENERAL_SCOPE.wire == "general"
    assert MemoryScope.parse("project:ledger-app") == project
    assert MemoryScope.parse("general") == GENERAL_SCOPE
    assert not project.is_general and GENERAL_SCOPE.is_general


@pytest.mark.parametrize("text", ["", "project:", "project:general", "project:Bad Id", "projects:x",
                                  "General", "project:a/b", " general"])
def test_parse_refuses_anything_else(text: str) -> None:
    with pytest.raises(ValueError):
        MemoryScope.parse(text)


def test_a_project_scope_needs_a_valid_id() -> None:
    with pytest.raises(ValueError):
        MemoryScope("general")
    with pytest.raises(ValueError):
        MemoryScope("Not Valid")


def test_a_project_reads_itself_and_general_and_general_reads_only_general() -> None:
    assert MemoryScope("ledger-app").readable() == (MemoryScope("ledger-app"), GENERAL_SCOPE)
    assert GENERAL_SCOPE.readable() == (GENERAL_SCOPE,)
    assert MemoryScope("thesis") not in MemoryScope("ledger-app").readable()


@pytest.mark.parametrize(("workspace", "expected"), [
    (None, GENERAL_SCOPE), ("general", GENERAL_SCOPE), ("default", GENERAL_SCOPE),
    ("ledger-app", MemoryScope("ledger-app")),
])
def test_a_runs_workspace_picks_its_scope(workspace: str | None, expected: MemoryScope) -> None:
    assert scope_for_workspace(workspace) == expected


def test_an_invalid_workspace_id_never_becomes_a_project() -> None:
    with pytest.raises(ValueError):
        scope_for_workspace("../etc")


def test_scopes_are_frozen_values() -> None:
    scope = MemoryScope("ledger-app")
    with pytest.raises(dataclasses.FrozenInstanceError):
        scope.project_id = "thesis"  # type: ignore[misc]
    assert {scope, MemoryScope("ledger-app")} == {scope}


def test_old_sessions_have_no_project() -> None:
    record = SessionRecord(session_id="s-1", title="Old chat", memory_mode=MemoryMode.ON,
                           created_at=1.0, updated_at=1.0, last_activity=1.0)
    assert record.project_id is None
    moved = dataclasses.replace(record, project_id="ledger-app")
    assert moved.project_id == "ledger-app"
