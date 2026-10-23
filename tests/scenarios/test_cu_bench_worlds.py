"""The benchmark's simulated apps behave like the real app's AX walk, deterministically, and
the backend's hot paths stay within their time budgets on screens of that size."""

from __future__ import annotations

import asyncio
import base64
import time
from collections.abc import Callable
from typing import Any

import pytest

from agent_host.computer_use.actions import validate_action
from agent_host.computer_use.guard import Guard
from agent_host.computer_use.ports import screen_state_from_payload
from agent_host.computer_use.reasoner import HistoryItem, build_contents, image_size
from agent_host.computer_use.screen_state import ScreenState
from tests.scenarios.cu_bench.ax import (
    MAX_ELEMENTS,
    Listed,
    Node,
    count_nodes,
    element_dict,
    fake_image,
    to_wire,
    walk,
)
from tests.scenarios.cu_bench.desktop import Desktop
from tests.scenarios.cu_bench.fake_app import FakeMacApp
from tests.scenarios.cu_bench.model import BASELINE, LANE_A, Latency
from tests.scenarios.cu_bench.virtual_clock import VirtualDeadlock, run_virtual, virtual_now
from tests.scenarios.cu_bench.worlds_native import (
    FinderWorld,
    MailSettingsWorld,
    NotesWorld,
    TextEditWorld,
)
from tests.scenarios.cu_bench.worlds_web import ArticleWorld, MailWorld, PullRequestWorld


def wire(world: Any, **kw: Any) -> tuple[dict[str, Any], list[str]]:
    result = walk(world.build(), world.menu_bar())
    return to_wire(
        result,
        perceive_id=1,
        app_name=world.app_name,
        bundle_id=world.bundle_id,
        window_title=world.window_title(),
        url=world.url(),
        screenshot_b64="",
        screenshot_mime="image/jpeg",
        **kw,
    )


# --- shape ----------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("make", "low", "high"),
    [
        (ArticleWorld, 250, 400),
        (MailWorld, 1300, 1700),
        (lambda: _files_tab(PullRequestWorld()), 1800, 2300),
        (FinderWorld, 1500, 1900),
        (TextEditWorld, 3, 20),
        (NotesWorld, 150, 400),
        (MailSettingsWorld, 10, 60),
    ],
)
def test_tree_sizes_are_real_world_shaped(make: Callable[[], Any], low: int, high: int) -> None:
    world = make()
    assert low <= count_nodes(world.build()) <= high


def _files_tab(pr: PullRequestWorld) -> PullRequestWorld:
    pr.tab = "files"
    return pr


def test_walk_lists_only_what_the_app_would() -> None:
    finder = FinderWorld()
    payload, keys = wire(finder)
    tree = count_nodes(finder.build())
    listed = payload["elements"]
    assert len(listed) < tree / 4  # off-screen rows, cells and containers are not listed
    assert [e["id"] for e in listed] == list(range(1, len(listed) + 1))  # traversal order
    names = [e["value"] for e in listed if e["role"] == "AXTextField"]
    assert "IMG_2001.jpg" in names and "IMG_2100.jpg" not in names  # below the fold: pruned
    roles = {e["role"] for e in listed}
    assert not roles & {"AXGroup", "AXCell", "AXOutline", "AXScrollArea", "AXSplitGroup"}
    assert all(e["frame"][2] > 0 and e["frame"][3] > 0 for e in listed)
    window = listed[0]
    assert window["role"] == "AXWindow" and window["ancestry"] == []
    row = next(e for e in listed if e["role"] == "AXRow" and keys[e["id"] - 1].startswith("file:"))
    assert row["ancestry"][:2] == ["AXWindow", "AXSplitGroup"]
    menu = [e for e in listed if e["role"] == "AXMenuBarItem"]
    assert menu and listed.index(menu[0]) > listed.index(row)  # the menu bar comes after the window


def test_static_text_needs_a_value_and_zero_size_hover_buttons_are_never_listed() -> None:
    mail = MailWorld()
    payload, keys = wire(mail)
    assert all(e["value"] for e in payload["elements"] if e["role"] == "AXStaticText")
    assert not any(":hover:" in k for k in keys)
    assert sum(1 for k in keys if k.startswith("row:") and k.count(":") == 1) == 16  # visible rows


def test_cap_of_400_truncates_and_stops() -> None:
    window = Node("w", "AXWindow", "Grid", frame=(0.0, 25.0, 1440.0, 875.0))
    for i in range(600):
        window.add(
            f"b{i}",
            "AXButton",
            f"Cell {i}",
            frame=(float(i % 40) * 36, 30.0 + (i // 40) * 50, 30.0, 30.0),
        )
    result = walk(window)
    assert len(result.listed) == MAX_ELEMENTS and result.truncated
    payload, _ = to_wire(
        result,
        perceive_id=1,
        app_name="Grid",
        bundle_id="com.example.grid",
        window_title="Grid",
        url="",
        screenshot_b64="",
        screenshot_mime="image/png",
    )
    assert screen_state_from_payload(payload).truncated


def test_secure_fields_never_carry_a_value_and_the_parser_drops_a_leaked_one() -> None:
    settings = MailSettingsWorld()
    settings.pane, settings.tab = "Accounts", 2
    honest, _ = wire(settings)
    field = next(e for e in honest["elements"] if e["label"] == "Password:")
    assert field["secure"] and field["value"] == "" and field["text_selection"] is None
    leaky, _ = wire(settings, leak_secure=True)
    assert "correct-horse-battery-staple" in str(leaky)  # a buggy app sends it ...
    state = screen_state_from_payload(leaky)
    assert "correct-horse-battery-staple" not in repr(state.elements)  # ... the backend drops it
    assert "correct-horse-battery-staple" not in state.to_model_text()


def test_values_are_capped_at_200_characters_on_the_wire() -> None:
    doc = TextEditWorld()
    payload, _ = wire(doc)
    area = next(e for e in payload["elements"] if e["role"] == "AXTextArea")
    assert len(doc.text) > 15_000 and len(area["value"]) == 200 and area["focused"]


def test_generators_are_deterministic() -> None:
    for make in (ArticleWorld, MailWorld, PullRequestWorld, FinderWorld, NotesWorld, TextEditWorld):
        assert wire(make()) == wire(make())


def test_fake_images_have_the_true_pixel_size_and_the_modelled_byte_size() -> None:
    lat = Latency()
    for mode in (LANE_A, BASELINE):
        size = lat.image_bytes(mode, 1.0)
        data = base64.b64decode(
            fake_image(mode.image_mime, mode.image_width, mode.image_height, size)
        )
        assert image_size(data, mode.image_mime) == (mode.image_width, mode.image_height)
        assert abs(len(data) - size) < 64
    assert lat.image_bytes(BASELINE, 1.0) > 6 * lat.image_bytes(LANE_A, 1.0)
    assert lat.image_tokens(1920, 1200) == 6 * 258 and lat.image_tokens(1440, 900) == 4 * 258


# --- time ------------------------------------------------------------------------------------


def test_virtual_clock_spends_no_real_time_and_keeps_order() -> None:
    async def main() -> list[tuple[str, float]]:
        seen: list[tuple[str, float]] = []

        async def tick(name: str, delay: float) -> None:
            await asyncio.sleep(delay)
            seen.append((name, virtual_now()))

        await asyncio.gather(tick("slow", 30.0), tick("fast", 2.5))
        try:
            await asyncio.wait_for(asyncio.sleep(100), timeout=5)
        except TimeoutError:
            seen.append(("timeout", virtual_now()))
        await asyncio.to_thread(time.sleep, 0.01)  # real work in a thread is waited for
        return seen

    started = time.perf_counter()
    seen, virtual = run_virtual(main())
    assert seen == [("fast", 2.5), ("slow", 30.0), ("timeout", 35.0)]
    assert virtual == 35.0 and time.perf_counter() - started < 1.0


def test_virtual_clock_reports_a_deadlock_instead_of_hanging() -> None:
    async def stuck() -> None:
        await asyncio.Event().wait()

    with pytest.raises(VirtualDeadlock):
        run_virtual(stuck())


def test_late_effects_land_on_the_virtual_clock() -> None:
    async def main() -> tuple[bool, bool]:
        desktop = Desktop(asyncio.get_running_loop().time)
        finder = FinderWorld()
        desktop.add(finder, front=True)
        app = FakeMacApp(desktop, LANE_A, Latency())
        state = await app.perceive()
        row = next(e for e in state.elements if e.role == "AXRow" and e.label == "")
        await app.act(
            {"type": "click", "element_id": row.id, "expect_role": "AXRow", "expect_label": ""},
            perceive_id=state.perceive_id,
        )
        await app.perceive(want_image=False)
        await app.act({"type": "key", "combo": "return"}, perceive_id=app._perceive_id)
        early = await app.perceive(want_image=False)  # 0.1 s into the perceive: not yet
        await asyncio.sleep(0.3)
        late = await app.perceive(want_image=False)
        focused = [e for e in late.elements if e.focused and e.role == "AXTextField"]
        return any(e.focused for e in early.elements if e.role == "AXTextField"), bool(focused)

    (early, late), _ = run_virtual(main())
    assert not early and late


def test_the_app_refuses_an_act_planned_on_an_older_perceive() -> None:
    async def main() -> tuple[str, str]:
        desktop = Desktop(asyncio.get_running_loop().time)
        desktop.add(NotesWorld(), front=True)
        app = FakeMacApp(desktop, LANE_A, Latency())
        old = await app.perceive()
        await app.perceive(want_image=False)
        button = next(e for e in old.elements if e.label == "New Note")
        payload = {
            "type": "click",
            "element_id": button.id,
            "expect_role": "AXButton",
            "expect_label": "New Note",
        }
        stale = await app.act(payload, perceive_id=old.perceive_id)
        fresh = await app.act(payload, perceive_id=app._perceive_id)
        return stale.error, str(fresh.ok)

    (stale, fresh), _ = run_virtual(main())
    assert stale.startswith("screen changed") and fresh == "True"


def test_baseline_states_list_400_in_tree_order() -> None:
    async def main() -> tuple[ScreenState, ScreenState]:
        desktop = Desktop(asyncio.get_running_loop().time)
        desktop.add(FinderWorld(), front=True)
        lane_a = await FakeMacApp(desktop, LANE_A, Latency()).perceive()
        baseline = await FakeMacApp(desktop, BASELINE, Latency()).perceive(want_image=False)
        return lane_a, baseline

    (lane_a, baseline), _ = run_virtual(main())
    assert len(lane_a.elements) > 200
    assert lane_a.to_model_text().count("\n#") == 199  # 200 listed, prioritised
    assert baseline.to_model_text().count("\n#") == len(baseline.elements) - 1  # all of them
    assert baseline.screenshot_png_b64  # the baseline captures even when no image is asked for
    assert base64.b64decode(baseline.screenshot_png_b64).startswith(b"\x89PNG")


# --- the backend's hot paths on screens this size (Ruling 44 d) -----------------------------


def _big_state(count: int) -> ScreenState:
    pr = _files_tab(PullRequestWorld())
    nodes = [n for n in pr.build().iter()][:count]
    elements = []
    for i, node in enumerate(nodes, start=1):
        element = element_dict(Listed(node, ("AXWindow", "AXScrollArea", "AXWebArea")), i)
        element["frame"] = [
            element["frame"][0],
            element["frame"][1] % 900,
            max(1.0, element["frame"][2]),
            max(1.0, element["frame"][3]),
        ]
        elements.append(element)
    return screen_state_from_payload(
        {
            "screenshot_png_b64": "",
            "width_pt": 1440,
            "height_pt": 900,
            "scale": 2.0,
            "app_name": "Safari",
            "bundle_id": "com.apple.Safari",
            "window_title": pr.page_title,
            "url": pr.url(),
            "elements": elements,
            "truncated": True,
            "tier": "ax",
            "perceive_id": 1,
        }
    )


def _best_ms(fn: Callable[[], object], repeat: int = 15) -> float:
    best = float("inf")
    for _ in range(repeat):
        started = time.perf_counter()
        fn()
        best = min(best, (time.perf_counter() - started) * 1000)
    return best


def test_hot_paths_stay_within_budget_on_2000_and_400_element_screens() -> None:
    big = _big_state(2000)
    assert len(big.elements) == 2000
    payload_400 = {
        "screenshot_png_b64": "",
        "width_pt": 1440,
        "height_pt": 900,
        "scale": 2.0,
        "app_name": "Safari",
        "bundle_id": "com.apple.Safari",
        "window_title": "t",
        "url": "",
        "elements": [
            element_dict(Listed(n, ()), i)
            for i, n in enumerate(
                (n for n in FinderWorld().build().iter() if n.frame[2] > 0), start=1
            )
            if i <= 400
        ],
        "truncated": True,
        "tier": "ax",
        "perceive_id": 1,
    }
    small = screen_state_from_payload(payload_400)
    button = next(e for e in big.elements if e.role == "AXButton" and e.label)
    click = validate_action("click", {"intent": "press", "element_id": button.id}, big)
    history = [HistoryItem(click, True, "") for _ in range(40)]
    budgets_ms = {
        "to_model_text(2000)": (lambda: big.to_model_text(), 15.0),
        "fingerprint(2000)": (lambda: big.fingerprint(), 25.0),
        "parse(400)": (lambda: screen_state_from_payload(payload_400), 20.0),
        "build_contents(400, 40 history)": (
            lambda: build_contents("task", small, history, ["go"]),
            20.0,
        ),
        "guard.check(2000)": (lambda: Guard().check(click, big), 15.0),
        "walk(Finder, 1,716 nodes)": (lambda: walk(FinderWorld().build()), 40.0),
    }
    spent = {name: _best_ms(fn) for name, (fn, _) in budgets_ms.items()}
    over = {name: round(ms, 2) for name, ms in spent.items() if ms > budgets_ms[name][1]}
    assert not over, f"over budget (ms): {over}; all: {spent}"
    jpeg = base64.b64decode(fake_image("image/jpeg", 1440, 900, 150_000))
    assert _best_ms(lambda: image_size(jpeg, "image/jpeg"), 50) < 0.5
