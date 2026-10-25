"""X-5: integer milliseconds; wall time spans restarts, monotonic time measures duration."""

from typing import Protocol


class Clock(Protocol):
    def wall_ms(self) -> int:
        """Unix epoch milliseconds; may jump with clock corrections."""
        ...

    def monotonic_ms(self) -> int:
        """Milliseconds from an arbitrary origin; only differences are meaningful."""
        ...
