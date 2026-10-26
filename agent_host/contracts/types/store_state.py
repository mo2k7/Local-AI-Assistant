"""Typed sealed-store load state; missing is internal, damaged always fails closed."""

from typing import Final, Literal, get_args

StoreState = Literal["ok", "missing", "damaged"]
STORE_STATES: Final[frozenset[str]] = frozenset(get_args(StoreState))
