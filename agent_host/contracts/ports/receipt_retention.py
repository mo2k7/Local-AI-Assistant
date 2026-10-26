from __future__ import annotations

from typing import Protocol

from agent_host.contracts.types.receipts import DEFAULT_RECEIPT_RETENTION, ReceiptRetention

class ReceiptRetentionPolicy(Protocol):
    """The owner's receipt retention (D-04). P6 implements it over privacy.bin (R12)."""

    def current(self) -> ReceiptRetention: ...

    def suspended(self) -> bool:
        """True while the settings store is damaged: purge nothing until the owner chooses
        again (P6-D15; requested by P6)."""
        ...


class FixedReceiptRetention:
    """Default until P6: always the given value, never suspended."""

    def __init__(self, value: ReceiptRetention = DEFAULT_RECEIPT_RETENTION) -> None:
        self._value: ReceiptRetention = value

    def current(self) -> ReceiptRetention:
        return self._value

    def suspended(self) -> bool:
        return False
