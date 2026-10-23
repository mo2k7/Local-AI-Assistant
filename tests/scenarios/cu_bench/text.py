"""Deterministic filler text (seeded), so every generated screen is identical run to run."""

from __future__ import annotations

import random

_WORDS = (
    "the a of to and in for on with that by from as at is was are be this it an or which "
    "their its into more than over after about new year market supply energy battery plant "
    "costs analysts report data growth demand price city council team project software update "
    "release users system network design research study results policy government industry "
    "company production capacity recycling materials lithium cobalt nickel factory output "
    "quarter revenue budget meeting schedule venue travel office review changes customers"
).split()

_FIRST = (
    "Alex",
    "Priya",
    "Jordan",
    "Dana",
    "Chris",
    "Morgan",
    "Sam",
    "Taylor",
    "Riley",
    "Jamie",
    "Avery",
    "Quinn",
    "Casey",
    "Drew",
    "Elliot",
    "Harper",
    "Kai",
    "Logan",
)
_LAST = (
    "Nguyen",
    "Patel",
    "Garcia",
    "Whitfield",
    "Okafor",
    "Kim",
    "Schmidt",
    "Rossi",
    "Haddad",
    "Lindqvist",
    "Moreau",
    "Tanaka",
    "Silva",
    "Brennan",
    "Kowalski",
)


def rng(seed: str) -> random.Random:
    return random.Random(seed)


def sentence(r: random.Random, words: int) -> str:
    chosen = [r.choice(_WORDS) for _ in range(words)]
    text = " ".join(chosen)
    return text[0].upper() + text[1:] + "."


def paragraph(r: random.Random, sentences: int, *, words: tuple[int, int] = (9, 18)) -> str:
    return " ".join(sentence(r, r.randint(*words)) for _ in range(sentences))


def person(r: random.Random) -> str:
    return f"{r.choice(_FIRST)} {r.choice(_LAST)}"


def title(r: random.Random, words: int = 5) -> str:
    return " ".join(w.capitalize() for w in (r.choice(_WORDS) for _ in range(words)))
