"""Default caps for the agents a chat starts (lead + workers, integrator's decision 2026-10-27).

Each agent a chat starts may spend at most $0.50 by default, and all the agents of one chat
request together at most $2.00. The owner edits both next to the daily limit. As with the
daily limit, raising or clearing a cap needs owner authentication and lowering never does.
"""

from __future__ import annotations

import logging
import math
import threading
from typing import Final

from agent_host.contracts.ports.spend import HelperCapsStorePort
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.mission import HelperCaps
from agent_host.core.mission.spend import MAX_LIMIT_USD

DEFAULT_PER_HELPER_USD: Final = 0.50
DEFAULT_PER_REQUEST_USD: Final = 2.00
DEFAULTS: Final = HelperCaps(DEFAULT_PER_HELPER_USD, DEFAULT_PER_REQUEST_USD)
_log = logging.getLogger(__name__)


def _looser(new: float | None, current: float | None) -> bool:
    if current is None:
        return False
    return new is None or new > current


def _field(name: str, value: object) -> float | None:
    """A cap is ``None`` (no cap) or 0 to the daily limit's maximum; 0 means chats start no
    helper agents (the strictest setting, so setting it is never a loosening)."""
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, (int, float)) \
            or not math.isfinite(value) or not 0 <= value <= MAX_LIMIT_USD:
        raise ValueError(f"{name} must be a number from 0 to {MAX_LIMIT_USD:g}, or null for "
                         "no budget (0 turns helper agents off)")
    return float(value)


class HelperCapsSettings:
    def __init__(self, store: HelperCapsStorePort) -> None:
        self._store = store
        self._lock = threading.Lock()
        self._caps = DEFAULTS

    def load(self) -> None:
        try:
            stored = self._store.load()
        except AdapterError:
            _log.warning("helper caps unreadable; using the defaults")
            self._store.quarantine()
            stored = None
        with self._lock:
            self._caps = stored if stored is not None else DEFAULTS

    def get(self) -> HelperCaps:
        with self._lock:
            return self._caps

    @staticmethod
    def validate(caps: HelperCaps) -> HelperCaps:
        return HelperCaps(_field("per_helper_usd", caps.per_helper_usd),
                          _field("per_request_usd", caps.per_request_usd))

    def is_loosening(self, caps: HelperCaps) -> bool:
        new, current = self.validate(caps), self.get()
        return (_looser(new.per_helper_usd, current.per_helper_usd)
                or _looser(new.per_request_usd, current.per_request_usd))

    def set(self, caps: HelperCaps) -> HelperCaps:
        """Validate, store, then apply. Raises ``ValueError`` or ``AdapterError``."""
        new = self.validate(caps)
        self._store.save(new)
        with self._lock:
            self._caps = new
        return new
