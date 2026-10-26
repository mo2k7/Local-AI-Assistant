"""Reads the Mac's memory pressure, CPU load, heat and Low Power Mode for the governor.

Never raises: an unreadable signal reads as "normal" so a sampling failure can't stall
work. Memory pressure comes from the kernel's ``kern.memorystatus_vm_pressure_level``
(1 normal, 2 warning, 4 critical); ``pmset`` is read at most once per ``slow_ttl_s``.
"""

from __future__ import annotations

import ctypes
import ctypes.util
import os
import re
import subprocess
import time
from collections.abc import Callable

from agent_host.contracts.types.agent_environment import MemoryPressure, ResourceSample

_PRESSURE = {1: MemoryPressure.NORMAL, 2: MemoryPressure.WARNING, 4: MemoryPressure.CRITICAL}


def _libc() -> ctypes.CDLL | None:
    path = ctypes.util.find_library("c")
    try:
        return ctypes.CDLL(path) if path else None
    except OSError:
        return None


_LIBC = _libc()


def sysctl_int(name: str) -> int | None:
    if _LIBC is None:
        return None
    value, size = ctypes.c_int(0), ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    try:
        rc = _LIBC.sysctlbyname(name.encode(), ctypes.byref(value), ctypes.byref(size), None, 0)
    except (AttributeError, OSError):
        return None
    return int(value.value) if rc == 0 else None


def parse_low_power(pmset_output: str) -> bool:
    match = re.search(r"^\s*lowpowermode\s+(\d+)", pmset_output, re.MULTILINE)
    return bool(match and match.group(1) != "0")


def parse_thermal_serious(pmset_therm_output: str, *, limit_pct: int = 80) -> bool:
    match = re.search(r"CPU_Speed_Limit\s*=\s*(\d+)", pmset_therm_output)
    return bool(match and int(match.group(1)) < limit_pct)


def _pmset(*args: str) -> str:
    try:
        return subprocess.run(["/usr/bin/pmset", *args], capture_output=True, text=True,
                              timeout=2, check=False).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


class MacResourceSampler:
    def __init__(self, *, slow_ttl_s: float = 30.0,
                 clock: Callable[[], float] = time.monotonic,
                 pmset: Callable[..., str] = _pmset) -> None:
        self._ttl, self._clock, self._pmset = slow_ttl_s, clock, pmset
        self._slow_at: float | None = None
        self._low_power = False
        self._thermal = False

    def _refresh_slow(self) -> None:
        now = self._clock()
        if self._slow_at is not None and now - self._slow_at < self._ttl:
            return
        self._slow_at = now
        self._low_power = parse_low_power(self._pmset("-g"))
        self._thermal = parse_thermal_serious(self._pmset("-g", "therm"))

    def sample(self) -> ResourceSample:
        level = sysctl_int("kern.memorystatus_vm_pressure_level")
        try:
            load = os.getloadavg()[0] / max(1, os.cpu_count() or 1)
        except OSError:
            load = 0.0
        self._refresh_slow()
        return ResourceSample(
            memory_pressure=_PRESSURE.get(level or 1, MemoryPressure.NORMAL),
            cpu_load=load, thermal_serious=self._thermal, low_power=self._low_power)

    __call__ = sample
