"""Resource sampler: pmset parsing, caching, and a live read of this Mac's kernel."""

from __future__ import annotations

import sys

import pytest

from agent_host.adapters.runtime.resource_sampler import (
    MacResourceSampler,
    parse_low_power,
    parse_thermal_serious,
    sysctl_int,
)
from agent_host.contracts.types.agent_environment import MemoryPressure


def test_parse_low_power() -> None:
    assert parse_low_power(" lowpowermode         1\n")
    assert not parse_low_power(" lowpowermode         0\n")
    assert not parse_low_power("")


def test_parse_thermal() -> None:
    assert parse_thermal_serious("CPU_Speed_Limit \t= 60")
    assert not parse_thermal_serious("CPU_Speed_Limit \t= 100")
    assert not parse_thermal_serious("Note: No thermal warning level has been recorded")


def test_pmset_is_cached() -> None:
    calls: list[tuple[str, ...]] = []
    now = [0.0]

    def fake(*args: str) -> str:
        calls.append(args)
        return " lowpowermode 1\n" if args == ("-g",) else ""

    sampler = MacResourceSampler(slow_ttl_s=30, clock=lambda: now[0], pmset=fake)
    assert sampler.sample().low_power
    sampler.sample()
    assert len(calls) == 2
    now[0] = 31.0
    sampler.sample()
    assert len(calls) == 4


@pytest.mark.skipif(sys.platform != "darwin", reason="macOS kernel sysctl")
def test_live_sample_on_this_mac() -> None:
    assert sysctl_int("kern.memorystatus_vm_pressure_level") in {1, 2, 4}
    sample = MacResourceSampler(pmset=lambda *_a: "").sample()
    assert sample.memory_pressure in set(MemoryPressure)
    assert sample.cpu_load >= 0.0


def test_unknown_sysctl_is_none() -> None:
    assert sysctl_int("no.such.sysctl.name") is None
