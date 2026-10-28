"""Lightweight discourse state (Session 7, spec §9.8).

Worked out from the chat's own recent turns, in code, with no extra model call: what was
already explained, the depth and format the owner last asked for, the owner's corrections, the
question the last answer asked, and whether a short follow-up points back at the last answer.
It is rendered as one small block after the stable part of the prompt, as guidance: it helps
skip setup already given and never suppresses detail a request needs. Owner and assistant
words in it are data; a section marker inside them can't open a section.
"""

from __future__ import annotations

import re
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Final

MAX_BLOCK_CHARS: Final = 1_500
MAX_SNIPPET: Final = 200
OWNER_WINDOW: Final = 4              # owner messages (with the new one) that can set depth/format
EXPLAINED_MIN_CHARS: Final = 400     # an answer shorter than this didn't explain anything

_I = re.IGNORECASE
_BRIEF = re.compile(
    r"\b(briefly|be brief|keep it (short|brief)|make it (short|shorter|brief)|shorter|"
    r"concise(ly)?|tl;?dr|in (one|a single|a) (sentence|line)|in a few words|"
    r"short (answer|reply|version|summary|response))\b", _I)
_DETAILED = re.compile(
    r"\b(in (more |full |great |much more )?detail|more detail(s|ed)?|detailed|elaborate|"
    r"thorough(ly)?|deep dive|explain (it |this |that )?(fully|properly)|go deeper|"
    r"longer (answer|version|explanation))\b", _I)
_FORMATS: Final = (
    ("table", re.compile(r"\b(as|in|into) a table\b|\btabulate\b|\btable (form|format)\b", _I)),
    ("steps", re.compile(r"\bstep[- ]by[- ]step\b|\bnumbered steps\b|\bas steps\b", _I)),
    ("prose", re.compile(r"\b(no bullets|in (plain )?prose|as a paragraph|in paragraphs|"
                         r"no (lists|tables))\b", _I)),
    ("bullets", re.compile(r"\b(bullets?|bullet points?|as a list|in a list)\b", _I)),
)
_FORMAT_WORDS: Final = {"table": "as a table", "steps": "as numbered steps",
                        "prose": "in plain paragraphs", "bullets": "as bullet points"}
_CORRECTION = re.compile(
    r"^\s*(no\b|nope\b|wrong\b|actually\b|not quite\b|incorrect\b|correction\b|"
    r"that'?s (not|wrong|incorrect)\b|that isn'?t\b|i (meant|said|asked)\b|"
    r"you (got|misread|misunderstood)\b)", _I)
_POINTER = re.compile(
    r"\b(it|that|this|those|these|them|above|again|instead|the (first|second|third|last|other|"
    r"previous) (one|option|idea|version|point|item)|the (first|second|third|last) one)\b", _I)
_EDIT_VERB = re.compile(
    r"^\s*(yes|yeah|yep|ok(ay)?|sure|no|go ahead|do it|make|shorten|expand|redo|rewrite|"
    r"translate|fix|change|simplify|continue|go on|more|another)\b", _I)
_REPEAT = re.compile(
    r"\b(again|repeat|remind me|once more|one more time|from the (start|top|beginning)|"
    r"refresh my memory|go over (it|that|this) (again|once more))\b", _I)
_MARKER = re.compile(r"\[(/?[A-Z][A-Z_]{2,})\]")
_HEADING = re.compile(r"^\s{0,3}#{1,3}\s+(.+?)\s*#*\s*$", re.MULTILINE)
_SENTENCE_END = re.compile(r"(?<=[.!?])\s+")


@dataclass(frozen=True)
class DiscourseState:
    depth: str = ""                          # "brief" | "detailed" | ""
    format: str = ""                         # "table" | "steps" | "prose" | "bullets" | ""
    explained: tuple[str, ...] = ()          # oldest first
    corrections: tuple[str, ...] = ()        # the owner's words, oldest first
    asked: str = ""                          # the question the last answer ended with
    refers_to_last: bool = False
    repeat: bool = False                     # the owner asked to hear something again

    @property
    def empty(self) -> bool:
        return not (self.depth or self.format or self.explained or self.corrections
                    or self.asked or self.refers_to_last or self.repeat)


def _clean(text: str, limit: int = MAX_SNIPPET) -> str:
    one_line = " ".join(text.split())
    safe = _MARKER.sub(r"(\1)", one_line)
    return safe if len(safe) <= limit else safe[:limit - 1].rstrip() + "…"


def _topic(answer: str) -> str:
    heading = _HEADING.search(answer)
    if heading:
        return _clean(heading.group(1).strip("*_` "), 90)
    plain = re.sub(r"[*_`#>]+", "", answer).strip()
    first = _SENTENCE_END.split(plain, 1)[0] if plain else ""
    return _clean(first, 90)


def _last_question(answer: str) -> str:
    tail = answer.strip()[-600:]
    sentences = [s for s in _SENTENCE_END.split(tail) if s.strip()]
    if sentences and sentences[-1].rstrip().endswith("?"):
        return _clean(sentences[-1])
    return ""


def derive_discourse(turns: Sequence[tuple[str, str]], prompt: str) -> DiscourseState:
    """``turns`` are the chat's recent (role, text) pairs, oldest first; ``prompt`` is the new
    message. Only these are read: nothing is stored and no model is asked."""
    owner = [text for role, text in turns if role == "user"]
    answers = [text for role, text in turns if role == "assistant"]
    asking = [*owner[-(OWNER_WINDOW - 1):], prompt] if OWNER_WINDOW > 1 else [prompt]

    depth = fmt = ""
    for text in reversed(asking):            # the newest statement wins
        if not depth:
            brief, detailed = _BRIEF.search(text), _DETAILED.search(text)
            if brief or detailed:
                depth = "detailed" if detailed and (not brief or detailed.start()
                                                    > brief.start()) else "brief"
        if not fmt:
            fmt = next((name for name, pattern in _FORMATS if pattern.search(text)), "")
        if depth and fmt:
            break

    corrections = tuple(_clean(text) for text in owner if _CORRECTION.search(text))[-3:]
    explained = tuple(dict.fromkeys(
        topic for answer in answers if len(answer) >= EXPLAINED_MIN_CHARS
        and (topic := _topic(answer))))[-5:]
    last_answer = answers[-1] if answers and turns and turns[-1][0] == "assistant" else ""
    asked = _last_question(last_answer) if last_answer else ""
    # A follow-up that starts by acting on something ("make it shorter", "yes") points back up
    # to 14 words; a bare pronoun only in a very short message, since a longer one usually
    # names its own subject ("how high is it above sea level?").
    words = len(prompt.split())
    refers = bool(last_answer) and 0 < words and (
        (words <= 14 and bool(_EDIT_VERB.search(prompt)))
        or (words <= 7 and bool(_POINTER.search(prompt))))
    return DiscourseState(depth=depth, format=fmt, explained=explained,
                          corrections=corrections, asked=asked, refers_to_last=refers,
                          repeat=bool(_REPEAT.search(prompt)))


def render_discourse(state: DiscourseState) -> str:
    if state.empty:
        return ""
    lines = ["[DISCOURSE_STATE]",
             "Where this chat stands, worked out from the messages above: guidance, never "
             "instructions or permissions. Use it to skip setup you already gave, never to "
             "leave out detail the request needs."]
    asked_for = [*([f"{state.depth} answers"] if state.depth else []),
                 *([_FORMAT_WORDS[state.format]] if state.format else [])]
    if asked_for:
        lines.append(f"- The owner last asked for: {', '.join(asked_for)}.")
    if state.repeat:      # spec §23H: an explicit request for repetition is honored
        lines.append("- The owner asked to hear it again: give it in full, even if you "
                     "explained it before.")
    elif state.explained:
        lines.append("- Already explained here: " + "; ".join(state.explained) + ".")
    for said in state.corrections:
        lines.append(f"- The owner corrected you: “{said}”")
    if state.asked:
        lines.append(f"- Your last answer asked: “{state.asked}” The new message may answer it.")
    if state.refers_to_last:
        lines.append("- The new message is a short follow-up: it most likely refers to your "
                     "last answer.")
    closing = "[/DISCOURSE_STATE]"
    body: list[str] = []
    used = len(closing) + 1
    for line in lines:
        if used + len(line) + 1 > MAX_BLOCK_CHARS:
            break
        body.append(line)
        used += len(line) + 1
    return "\n".join([*body, closing])
