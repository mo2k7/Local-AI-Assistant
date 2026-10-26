"""The protocol doc matches the wire as built (Task 14): every ruling that changed a message
has a doc example, and the new live fixtures are what the backend accepts."""

from __future__ import annotations

import asyncio
import base64
import json
from pathlib import Path
from typing import Any

from agent_host.computer_use.actions import validate_action
from agent_host.computer_use.guard import OWNER_AUTH_CATEGORIES, Guard, GuardCategory
from agent_host.computer_use.live_ipc import IPCScreenSource, PendingOps
from agent_host.computer_use.live_session import (
    OUTCOME_UNKNOWN_PREFIX,
    OWNER_HOLD_PREFIX,
    SCREEN_CHANGED_PREFIX,
)
from agent_host.computer_use.ports import act_result_from_payload, screen_state_from_payload
from agent_host.computer_use.reasoner import image_size
from tests.unit.test_cu_screen_state import doc_examples, doc_text, table_row

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "computer_use"


def load(name: str) -> dict[str, Any]:
    data: dict[str, Any] = json.loads((FIXTURES / name).read_text(encoding="utf-8"))
    return data


def test_live_screen_state_fixture_is_the_doc_example_and_parses() -> None:
    fixture = load("screen_state_live_mail.json")
    assert doc_examples()["computer.screen_state.live"] == fixture
    state = screen_state_from_payload(fixture)  # perceive_id required (Ruling 86)
    assert state.perceive_id == 3
    assert fixture["screenshot_png_b64"] == ""  # legal: no image this turn (Rulings 21/31)
    secure = state.element(5)
    assert secure is not None and secure.secure and secure.value == ""
    assert "perceive_id" in table_row("computer.screen_state")


def test_jpeg_screen_state_fixture_is_the_doc_example_and_parses() -> None:
    fixture = load("screen_state_jpeg.json")
    examples = doc_examples()
    example = examples["computer.screen_state.jpeg"]
    assert set(example) == set(fixture)
    for key in set(fixture) - {"elements"}:
        assert example[key] == fixture[key], key
    by_id = {e["id"]: e for e in fixture["elements"]}  # the doc shows an excerpt of them
    assert example["elements"] and all(el == by_id[el["id"]] for el in example["elements"])
    assert fixture["screenshot_mime"] == "image/jpeg"
    # The key name is unchanged, but it now holds the image's base64 whatever its format.
    data = base64.b64decode(fixture["screenshot_png_b64"], validate=True)
    assert data.startswith(b"\xff\xd8\xff")
    assert image_size(data, "image/jpeg") == (1, 1)  # a real 1 x 1 JPEG stands in
    state = screen_state_from_payload({**fixture, "perceive_id": 1})
    assert state.screenshot_mime == "image/jpeg"
    # The older fixtures are what a client without the field sends: png.
    old = screen_state_from_payload({**load("screen_state_textedit.json"), "perceive_id": 1})
    assert old.screenshot_mime == "image/png"
    assert "screenshot_mime" not in load("screen_state_textedit.json")
    assert "screenshot_mime" in table_row("computer.screen_state")
    assert "image b64" in table_row("computer.screen_state")
    text = doc_text()
    for needle in ("C18", "`screenshot_mime`", "missing means `image/png`", "image b64",
                   "quality 0.8", "1440 px", "SOF0", "pixels = points x"):
        assert needle in text, needle


def test_doc_does_not_claim_the_model_always_plans_on_a_full_perceive() -> None:
    # A read_text continuation screen is planned on without a fresh image (A2 ruling).
    text = doc_text()
    assert "It always plans on" not in text
    assert "except a `read_text` continuation screen" in text


def test_perceive_no_image_fixture_is_the_doc_example_and_what_the_backend_sends() -> None:
    fixture = load("perceive_no_image.json")
    examples = doc_examples()
    assert examples["perceive.no_image"] == fixture
    assert set(fixture) == {"op_id", "max_elements", "want_image"}
    assert fixture["want_image"] is False and fixture["max_elements"] == 400
    assert "want_image" in table_row("perceive")
    text = doc_text()
    for needle in ("C17", "want_image", "missing `want_image` means `true`", "secure-field scan",
                   "`image_omitted` is not a wire field"):
        assert needle in text, needle
    # The full perceive is unchanged: it never carries the field.
    assert "want_image" not in examples["perceive"]

    sent: list[dict[str, Any]] = []

    class Outbox:
        async def send(self, action: str, payload: dict[str, Any]) -> bool:
            assert action == "perceive"
            sent.append(payload)
            return True

    async def perceive(*, want_image: bool | None) -> None:
        pending = PendingOps()
        source = IPCScreenSource(Outbox(), pending)  # type: ignore[arg-type]
        kwargs = {} if want_image is None else {"want_image": want_image}
        task = asyncio.ensure_future(source.perceive(**kwargs))
        while not sent or sent[-1].get("op_id") not in pending._open:
            await asyncio.sleep(0)
        reply = {**load("screen_state_live_mail.json"), "op_id": sent[-1]["op_id"]}
        assert pending.resolve(sent[-1]["op_id"], "perceive", reply) is None
        state = await task
        assert state.screenshot_png_b64 == ""
        # Set by the backend because it asked for no image, not read from the reply (the
        # reply is the same image-less fixture either way).
        assert state.image_omitted is (want_image is False)

    asyncio.run(perceive(want_image=False))
    asyncio.run(perceive(want_image=True))
    asyncio.run(perceive(want_image=None))
    assert {**sent[0], "op_id": fixture["op_id"]} == fixture  # exactly the documented message
    assert all(set(p) == {"op_id", "max_elements"} for p in sent[1:])


def test_live_act_fixture_is_the_doc_example() -> None:
    fixture = load("act_live.json")
    examples = doc_examples()
    assert examples["act"] == fixture
    assert set(fixture) == {"op_id", "action", "expires_at_ms", "perceive_id"}
    row = table_row("act")
    for field in ("expires_at_ms", "perceive_id"):
        assert field in row
    action = fixture["action"]
    assert action["expect_role"] == "AXTextArea" and action["expect_label"] == "Text"
    assert "expect_role" in doc_text() and "expect_to_label" in doc_text()
    # set_value (Ruling 57): the undo restore, sent only by the backend.
    set_value = examples["act.set_value"]
    assert set_value["type"] == "set_value"
    assert set(set_value) == {"type", "element_id", "text", "expect_role", "expect_label"}


def test_act_result_fixtures_for_each_refusal_kind() -> None:
    examples = doc_examples()
    partial = load("act_result_typed_partial.json")
    assert examples["computer.act_result.typed_partial"] == partial
    assert act_result_from_payload(partial).typed_chars == 5
    unknown = load("act_result_outcome_unknown.json")
    assert examples["computer.act_result.outcome_unknown"] == unknown
    assert unknown["error"].startswith(OUTCOME_UNKNOWN_PREFIX)
    changed = load("act_result_screen_changed.json")
    assert examples["computer.act_result.screen_changed"] == changed
    assert changed["error"].startswith(SCREEN_CHANGED_PREFIX)
    expired = load("act_result_expired.json")
    assert examples["computer.act_result.expired"] == expired
    for payload in (partial, unknown, changed, expired):
        result = act_result_from_payload(payload)
        assert not result.ok and result.after is None
    assert "typed_chars" in table_row("computer.act_result")
    text = doc_text()
    for needle in ("UTF-16", OUTCOME_UNKNOWN_PREFIX, SCREEN_CHANGED_PREFIX,
                   "expired — nothing was done", OWNER_HOLD_PREFIX):
        assert needle in text, needle


def test_guard_card_example_matches_what_the_backend_sends() -> None:
    card = doc_examples()["ui.guard"]
    assert {"what_truncated", "full_what", "owner_auth"} <= set(card)
    assert card["owner_auth"] is (GuardCategory(card["category"]) in OWNER_AUTH_CATEGORIES)
    shell = doc_examples()["ui.guard.shell"]
    assert shell["owner_auth"] is True and "task" not in shell["buttons"]
    # Ruling 109: run_shell cards carry the exact command; other cards never do.
    assert shell["command"] == shell["full_what"] == "ls -la ~/Desktop"
    assert shell["action"] == "run_shell" and card["action"] == "click"
    assert "command" not in card and "shell_rights" not in card
    # Ruling 75: the card carries the rights the act will carry (latched with the command).
    assert set(shell["shell_rights"]) == {"network", "extra_write_paths", "allow_open"}
    assert "`guard.shell_rights`" in doc_text()
    owner_auth_row = next(line for line in doc_text().splitlines()
                          if line.startswith("| `guard.owner_auth`"))
    for category in OWNER_AUTH_CATEGORIES:
        assert f"`{category.value}`" in owner_auth_row


def test_ask_examples_and_c8_vocabulary() -> None:
    examples = doc_examples()
    assert set(examples["ui.ask"]) == {"kind", "ask_id", "question"}
    assert set(examples["ui.ask_resolved"]) == {"kind", "ask_id", "reason"}
    assert examples["ui.ask_resolved"]["ask_id"] == examples["ui.ask"]["ask_id"]
    answer = examples["computer.steer.answer"]
    assert answer["ask_id"] == examples["ui.ask"]["ask_id"]
    lines = doc_text().splitlines()

    def row(field: str) -> str:
        return next(line for line in lines if line.startswith(f"| `{field}`"))

    for value in ("once", "task", "deny", "timeout", "cancelled"):
        assert f"`{value}`" in row("guard_resolved.decision")
    for value in ("answered", "timeout", "cancelled"):
        assert f"`{value}`" in row("ask_resolved.reason")
    for value in ("running", "paused", "awaiting_step", "awaiting_guard", "taken_over",
                  "stopped"):
        assert f"`{value}`" in row("state.state")


def test_doc_guard_example_is_reproducible_by_the_guard() -> None:
    # The doc's send_submit card is what the guard says for a Send button by id.
    state = screen_state_from_payload(load("screen_state_live_mail.json"))
    verdict = Guard().check(validate_action("click", {"intent": "x", "element_id": 6}, state),
                            state)
    assert verdict is not None and verdict.category is GuardCategory.SEND_SUBMIT
    assert doc_examples()["ui.guard"]["category"] == "send_submit"


def test_run_shell_act_and_result_fixtures_are_the_doc_examples() -> None:
    # S7 (C19): a run_shell act names the chat shell's sandbox; its result carries output.
    from agent_host.computer_use.live_ipc import IPCActuator

    examples = doc_examples()
    act = load("act_run_shell.json")
    assert examples["act.run_shell"] == act
    assert set(act) == {"op_id", "action", "expires_at_ms", "perceive_id", "shell"}
    assert set(act["shell"]) == {"allowed_roots", "hard_denied_writes", "home", "base_path"}
    assert "shell?" in table_row("act")

    # What the backend's actuator sends for a run_shell, field for field.
    sent: list[dict[str, Any]] = []

    class Outbox:
        async def send(self, action: str, message: dict[str, Any]) -> bool:
            sent.append(message)
            return False

    actuator = IPCActuator(Outbox(), PendingOps(), shell_sandbox=act["shell"])  # type: ignore[arg-type]
    asyncio.run(actuator.act(act["action"], perceive_id=act["perceive_id"]))
    assert set(sent[0]) == set(act) and sent[0]["shell"] == act["shell"]
    assert sent[0]["action"] == act["action"]

    # Ruling 75: the action carries its rights; the backend's payload has the same shape.
    from agent_host.computer_use.actions import PlannedAction, to_payload

    rights = act["action"]["rights"]
    assert set(rights) == {"network", "extra_write_paths", "allow_open"}
    planned = PlannedAction("run_shell", {"command": act["action"]["command"], "rights": rights},
                            "fetch")
    assert to_payload(planned) == act["action"]

    result = load("act_result_run_shell.json")
    assert examples["computer.act_result.run_shell"] == result
    parsed = act_result_from_payload(result)
    assert parsed.ok and parsed.output == result["output"]
    assert parsed.shell is not None and parsed.shell.cwd == result["shell"]["cwd"]
    assert parsed.shell.duration_ms == result["shell"]["duration_ms"]
    assert "output?" in table_row("computer.act_result") and "shell?" in table_row(
        "computer.act_result")
    # Every other act_result fixture predates the field: it parses as "".
    for name in ("act_result_ok.json", "act_result_stale.json", "act_result_expired.json"):
        assert act_result_from_payload(load(name)).output == ""
    text = doc_text()
    for needle in ("C19", "modelOutput", "4000 characters", "…[N chars omitted]…",
                   "never written to the audit log", "§3.2.1", "computer_shell_result",
                   "Needs: network", "Writes outside allowed folders (one path per line):", "R28",
                   "R75b"):
        assert needle in text, needle
