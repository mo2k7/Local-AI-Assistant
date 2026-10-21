"""Ruling 112: a computer-use session is exempt from the prompt timeout."""

from __future__ import annotations

import asyncio

import pytest

from agent_host.core.reliability import (
    TimeoutBudget,
    exempt_from_prompt_timeout,
    run_with_prompt_timeout,
)


@pytest.mark.asyncio
async def test_exempt_time_is_not_counted_by_the_prompt_timeout() -> None:
    async def computer_use_then_answer() -> str:
        with exempt_from_prompt_timeout():
            await asyncio.sleep(0.4)  # the computer-use session (owner + agent time)
        await asyncio.sleep(0.05)
        return "answered"

    assert await run_with_prompt_timeout(computer_use_then_answer(), 0.2) == "answered"


@pytest.mark.asyncio
async def test_prompt_timeout_still_applies_outside_the_exemption() -> None:
    async def slow_model() -> None:
        await asyncio.sleep(0.5)

    with pytest.raises(asyncio.TimeoutError):
        await run_with_prompt_timeout(slow_model(), 0.1)

    async def exempt_then_slow() -> None:
        with exempt_from_prompt_timeout():
            await asyncio.sleep(0.2)
        await asyncio.sleep(0.5)  # agent time after the session counts again

    with pytest.raises(asyncio.TimeoutError):
        await run_with_prompt_timeout(exempt_then_slow(), 0.2)


@pytest.mark.asyncio
async def test_budget_remaining_ignores_exempt_time() -> None:
    seen: dict[str, float] = {}

    async def body() -> None:
        budget = TimeoutBudget(
            request_id="r", prompt_timeout_seconds=0.3, model_timeout_seconds=10.0,
            tool_timeout_seconds=10.0, db_timeout_seconds=10.0,
            confirmation_timeout_seconds=10.0, image_timeout_seconds=10.0,
        )
        with exempt_from_prompt_timeout():
            await asyncio.sleep(0.4)
        seen["remaining"] = budget.remaining_prompt_seconds()

    await run_with_prompt_timeout(body(), 0.3)
    assert seen["remaining"] > 0.2  # the 0.4 s session did not use up the budget


@pytest.mark.asyncio
async def test_computer_session_is_exempt_from_the_prompt_timeout() -> None:
    from tests.unit.test_cu_live_ipc import call, make, mail_state, Model

    model = Model([
        call("click", intent="Send", element_id=6),
        call("done", intent="Finish", summary="Sent", evidence="title"),
    ])
    infra, app, audit, client = make(model)
    titles = {"t": "New Message"}
    app.on_perceive = lambda op_id, n: mail_state(op_id, titles["t"])

    def act(action: dict) -> dict:
        titles["t"] = "Sent"
        return {"ok": True, "error": "", "used": "ax", "precheck": {"found": True},
                "after": None}

    app.on_act = act

    def answer_late(card: dict) -> None:
        async def later() -> None:
            await asyncio.sleep(0.5)  # the owner reads the card longer than the budget
            await app.confirm(card["guard_id"], True, "once")
        asyncio.get_running_loop().create_task(later())

    app.on_guard = answer_late  # type: ignore[assignment]
    outcome = await run_with_prompt_timeout(
        infra.run_computer_session(task="Send it", client=client,
                                   envelope_request_id="req-1", model="gemini-3.8-flash"),
        0.2,
    )
    assert outcome["ok"] is True
