"""Deterministic test clock; wall adjustments never move monotonic time."""


class ManualClock:
    def __init__(self, *, wall_ms: int = 1_761_200_000_000, monotonic_ms: int = 0) -> None:
        self._wall = wall_ms
        self._monotonic = monotonic_ms

    def wall_ms(self) -> int:
        return self._wall

    def monotonic_ms(self) -> int:
        return self._monotonic

    def advance(self, ms: int) -> None:
        if ms < 0:
            raise ValueError("Cannot move monotonic time backwards")
        self._wall += ms
        self._monotonic += ms

    def set_wall(self, wall_ms: int) -> None:
        self._wall = wall_ms
