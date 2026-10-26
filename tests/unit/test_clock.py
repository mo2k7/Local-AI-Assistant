"""Canonical integer-millisecond clock, with independent wall/monotonic tests."""

import time

import pytest

from agent_host.contracts.ports.clock import Clock
from agent_host.memory.clock import SystemClock
from tests.support.clock import ManualClock


def test_system_clock_wall_close_to_time_ns():
    before = time.time_ns() // 1_000_000
    value = SystemClock().wall_ms()
    after = time.time_ns() // 1_000_000
    assert isinstance(value, int) and before <= value <= after


def test_system_clock_monotonic_never_decreases():
    clock = SystemClock()
    values = [clock.monotonic_ms() for _ in range(1000)]
    assert all(isinstance(value, int) for value in values)
    assert values == sorted(values)


def test_manual_clock_advance_and_backwards_wall_jump():
    clock = ManualClock(wall_ms=1000, monotonic_ms=10)
    clock.advance(25)
    assert (clock.wall_ms(), clock.monotonic_ms()) == (1025, 35)
    clock.set_wall(500)
    assert (clock.wall_ms(), clock.monotonic_ms()) == (500, 35)
    clock.advance(0)
    assert (clock.wall_ms(), clock.monotonic_ms()) == (500, 35)
    with pytest.raises(ValueError):
        clock.advance(-1)
    assert (clock.wall_ms(), clock.monotonic_ms()) == (500, 35)


def test_clock_port_is_runtime_checkable_shape():
    clocks: tuple[Clock, ...] = (SystemClock(), ManualClock())
    for clock in clocks:
        assert isinstance(clock.wall_ms(), int)
        assert isinstance(clock.monotonic_ms(), int)
