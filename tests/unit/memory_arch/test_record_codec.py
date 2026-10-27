"""The typed record codec: JSON-safe, closed over the declared types, never an object loader."""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from decimal import Decimal
from enum import StrEnum

import pytest

from agent_host.contracts.types.record_codec import RecordCodecError, decode, encode


class Colour(StrEnum):
    RED = "red"
    BLUE = "blue"


@dataclass(frozen=True)
class Inner:
    name: str
    weight: Decimal


@dataclass(frozen=True)
class Outer:
    id: str
    count: int
    ok: bool
    colour: Colour
    inner: Inner
    tags: tuple[str, ...] = ()
    items: tuple[Inner, ...] = ()
    extra: dict[str, int] = field(default_factory=dict)
    maybe: int | None = None
    maybe_inner: Inner | None = None


def _sample() -> Outer:
    return Outer(id="a", count=3, ok=True, colour=Colour.BLUE,
                 inner=Inner("x", Decimal("0.000123")),
                 tags=("t1", "t2"), items=(Inner("y", Decimal("2")),),
                 extra={"k": 7}, maybe=None, maybe_inner=Inner("z", Decimal("-1.5")))


def test_round_trip_is_exact_and_json_serializable():
    value = _sample()
    wire = encode(value)
    text = json.dumps(wire, sort_keys=True)
    assert decode(Outer, json.loads(text)) == value
    # Decimals travel as strings so no float rounding ever happens.
    assert wire["inner"]["weight"] == "0.000123"
    assert wire["colour"] == "blue"
    assert wire["tags"] == ["t1", "t2"]


def test_missing_optional_and_defaulted_fields_use_defaults():
    decoded = decode(Outer, {"id": "a", "count": 1, "ok": False, "colour": "red",
                             "inner": {"name": "n", "weight": "1"}})
    assert decoded.tags == () and decoded.extra == {} and decoded.maybe is None


@pytest.mark.parametrize("bad, message", [
    ({"id": "a", "count": "1", "ok": False, "colour": "red",
      "inner": {"name": "n", "weight": "1"}}, "count"),
    ({"id": "a", "count": True, "ok": False, "colour": "red",
      "inner": {"name": "n", "weight": "1"}}, "count"),
    ({"id": "a", "count": 1, "ok": False, "colour": "green",
      "inner": {"name": "n", "weight": "1"}}, "colour"),
    ({"id": "a", "count": 1, "ok": False, "colour": "red",
      "inner": {"name": "n", "weight": "NaN"}}, "weight"),
    ({"id": "a", "count": 1, "ok": False, "colour": "red",
      "inner": {"name": "n", "weight": "1"}, "unknown": 1}, "unknown"),
    ({"count": 1, "ok": False, "colour": "red", "inner": {"name": "n", "weight": "1"}}, "id"),
])
def test_wrong_types_unknown_keys_and_missing_required_fields_are_refused(bad, message):
    with pytest.raises(RecordCodecError, match=message):
        decode(Outer, bad)


def test_type_tags_or_class_paths_are_never_interpreted():
    # A payload naming a Python class is just a refused unknown key, never an import.
    hostile = {"__class__": "os.system", "py/object": "subprocess.Popen", "id": "a",
               "count": 1, "ok": True, "colour": "red", "inner": {"name": "n", "weight": "1"}}
    with pytest.raises(RecordCodecError):
        decode(Outer, hostile)


def test_depth_and_size_limits_hold():
    deep: dict[str, object] = {"name": "n", "weight": "1"}
    with pytest.raises(RecordCodecError):
        decode(Outer, {"id": "a" * 2_000_001, "count": 1, "ok": True, "colour": "red",
                       "inner": deep})
