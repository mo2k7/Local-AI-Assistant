"""A closed, typed JSON codec for frozen record dataclasses (Session 7). Stdlib only.

Persistence of task state, knowledge records, plans and usage goes through this codec, never
``pickle``, ``eval`` or a class-path loader (spec §20 "safe serialization without arbitrary object
deserialization"). Decoding is driven only by the target class's declared field types: a payload
can't name a type, unknown keys are refused, and every scalar is type-checked.

Supported field types: ``str``, ``int``, ``bool``, ``float`` (finite), ``Decimal`` (as a string),
``date`` (ISO), ``StrEnum`` subclasses, nested frozen dataclasses, ``tuple[X, ...]``, ``dict[str, X]`` /
``Mapping[str, X]``, and ``X | None``.
"""

from __future__ import annotations

import dataclasses
import math
import types
import typing
from collections.abc import Mapping
from datetime import date
from decimal import Decimal, InvalidOperation
from enum import StrEnum
from functools import lru_cache
from typing import Any, Final, TypeVar, Union, get_args, get_origin

T = TypeVar("T")

MAX_DEPTH: Final = 32
MAX_STRING_CHARS: Final = 2_000_000
MAX_ITEMS: Final = 100_000


class RecordCodecError(ValueError):
    """The payload doesn't match the declared record type."""


@lru_cache(maxsize=256)
def _hints(cls: type) -> dict[str, Any]:
    return typing.get_type_hints(cls)


def encode(value: Any) -> Any:
    """A JSON-ready value (dicts, lists, str, int, bool, None). Decimals become strings."""
    return _encode(value, 0)


def _encode(value: Any, depth: int) -> Any:
    if depth > MAX_DEPTH:
        raise RecordCodecError("record nested too deeply")
    if value is None or isinstance(value, (bool, int, str)):
        return value.value if isinstance(value, StrEnum) else value
    if isinstance(value, float):
        if not math.isfinite(value):
            raise RecordCodecError("non-finite float")
        return value
    if isinstance(value, date):
        return value.isoformat()
    if isinstance(value, Decimal):
        if not value.is_finite():
            raise RecordCodecError("non-finite decimal")
        return format(value, "f") if value == value.to_integral_value() and abs(value) < 10**15 \
            else str(value)
    if dataclasses.is_dataclass(value) and not isinstance(value, type):
        return {f.name: _encode(getattr(value, f.name), depth + 1)
                for f in dataclasses.fields(value)}
    if isinstance(value, Mapping):
        return {str(key): _encode(item, depth + 1) for key, item in value.items()}
    if isinstance(value, (tuple, list)):
        return [_encode(item, depth + 1) for item in value]
    raise RecordCodecError(f"unsupported value type {type(value).__name__}")


def decode(cls: type[T], payload: Any) -> T:
    """``payload`` (parsed JSON) as an instance of the record class ``cls``."""
    return typing.cast(T, _decode(cls, payload, "$", 0))


def _decode(tp: Any, value: Any, path: str, depth: int) -> Any:
    if depth > MAX_DEPTH:
        raise RecordCodecError(f"{path}: nested too deeply")
    origin = get_origin(tp)
    if origin in (Union, types.UnionType):
        options = get_args(tp)
        if value is None:
            if type(None) in options:
                return None
            raise RecordCodecError(f"{path}: null not allowed")
        errors: list[str] = []
        for option in options:
            if option is type(None):
                continue
            try:
                return _decode(option, value, path, depth)
            except RecordCodecError as exc:
                errors.append(str(exc))
        raise RecordCodecError(errors[0] if errors else f"{path}: no matching type")
    if tp is Any:
        raise RecordCodecError(f"{path}: untyped field")
    if origin in (tuple,):
        args = get_args(tp)
        if not isinstance(value, list):
            raise RecordCodecError(f"{path}: expected a list")
        if len(value) > MAX_ITEMS:
            raise RecordCodecError(f"{path}: too many items")
        if len(args) == 2 and args[1] is Ellipsis:
            return tuple(_decode(args[0], item, f"{path}[{i}]", depth + 1)
                         for i, item in enumerate(value))
        if len(args) != len(value):
            raise RecordCodecError(f"{path}: expected {len(args)} items")
        return tuple(_decode(arg, item, f"{path}[{i}]", depth + 1)
                     for i, (arg, item) in enumerate(zip(args, value)))
    if origin in (dict, Mapping) or (origin is not None and origin.__name__ == "Mapping"):
        key_type, item_type = get_args(tp)
        if key_type is not str:
            raise RecordCodecError(f"{path}: mapping keys must be str")
        if not isinstance(value, dict):
            raise RecordCodecError(f"{path}: expected an object")
        if len(value) > MAX_ITEMS:
            raise RecordCodecError(f"{path}: too many items")
        out: dict[str, Any] = {}
        for key, item in value.items():
            if not isinstance(key, str):
                raise RecordCodecError(f"{path}: mapping keys must be str")
            out[key] = _decode(item_type, item, f"{path}.{key}", depth + 1)
        return out
    if isinstance(tp, type) and dataclasses.is_dataclass(tp):
        return _decode_dataclass(tp, value, path, depth)
    if isinstance(tp, type) and issubclass(tp, StrEnum):
        if not isinstance(value, str):
            raise RecordCodecError(f"{path}: expected a {tp.__name__} string")
        try:
            return tp(value)
        except ValueError:
            raise RecordCodecError(f"{path}: {value!r} is not a {tp.__name__}") from None
    if tp is bool:
        if not isinstance(value, bool):
            raise RecordCodecError(f"{path}: expected a bool")
        return value
    if tp is int:
        if isinstance(value, bool) or not isinstance(value, int):
            raise RecordCodecError(f"{path}: expected an int")
        return value
    if tp is float:
        if isinstance(value, bool) or not isinstance(value, (int, float)) \
                or not math.isfinite(float(value)):
            raise RecordCodecError(f"{path}: expected a finite number")
        return float(value)
    if tp is str:
        if not isinstance(value, str):
            raise RecordCodecError(f"{path}: expected a string")
        if len(value) > MAX_STRING_CHARS:
            raise RecordCodecError(f"{path}: string too long")
        return value
    if tp is date:
        if not isinstance(value, str) or len(value) != 10:
            raise RecordCodecError(f"{path}: expected a YYYY-MM-DD date")
        try:
            return date.fromisoformat(value)
        except ValueError:
            raise RecordCodecError(f"{path}: not a date") from None
    if tp is Decimal:
        if not isinstance(value, str) or len(value) > 64:
            raise RecordCodecError(f"{path}: expected a decimal string")
        try:
            number = Decimal(value)
        except InvalidOperation:
            raise RecordCodecError(f"{path}: not a decimal") from None
        if not number.is_finite():
            raise RecordCodecError(f"{path}: decimal must be finite")
        return number
    raise RecordCodecError(f"{path}: unsupported declared type {tp!r}")


def _decode_dataclass(cls: type, value: Any, path: str, depth: int) -> Any:
    if not isinstance(value, dict):
        raise RecordCodecError(f"{path}: expected an object for {cls.__name__}")
    fields = {f.name: f for f in dataclasses.fields(cls)}
    unknown = set(value) - set(fields)
    if unknown:
        raise RecordCodecError(f"{path}: unknown keys {sorted(unknown)}")
    hints = _hints(cls)
    kwargs: dict[str, Any] = {}
    for name, spec in fields.items():
        if name in value:
            kwargs[name] = _decode(hints[name], value[name], f"{path}.{name}", depth + 1)
        elif spec.default is dataclasses.MISSING and spec.default_factory is dataclasses.MISSING:
            raise RecordCodecError(f"{path}: missing required field {name!r}")
    try:
        return cls(**kwargs)
    except (TypeError, ValueError) as exc:
        raise RecordCodecError(f"{path}: {exc}") from None
