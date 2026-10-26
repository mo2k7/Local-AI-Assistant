"""The two configurations compared, and the latency model both run under.

``LANE_A`` is the product as configured today. ``BASELINE`` reproduces the behaviour at
8851a60 (before Lane A) through configuration wherever a switch exists; where none does,
the delta is modelled here and named in ``BASELINE_GAPS`` (it is also written into the
evidence report). Every number in ``Latency`` is an input assumption at real scale, not a
measurement: the benchmark measures the WORK (model calls, perceives, captures, prompt
bytes, acts) exactly, by running the real session code, and prices that work with these
constants on a virtual clock.
"""

from __future__ import annotations

import json
import math
import random
from dataclasses import asdict, dataclass

from agent_host.computer_use.actions import function_declarations
from agent_host.computer_use.reasoner import SYSTEM_INSTRUCTION


@dataclass(frozen=True)
class Mode:
    name: str
    #: A1. Off = the low thinking level Lane A sends on every step. The baseline sent no
    #: thinking config, so the model ran at its default (high / dynamic) level; the closest
    #: switch today is the deep-think toggle, which asks for exactly that.
    deep_think: bool
    #: A2. The baseline captured and encoded a screenshot on every perceive (the pre-check,
    #: observe polls and settle reads included). Modelled at the app boundary: the fake app
    #: ignores ``want_image=False``.
    capture_always: bool
    #: A3. PNG at 1920 px on the long edge before; JPEG (quality 0.8) at 1440 px now.
    image_mime: str
    image_width: int
    image_height: int
    #: A7. ``to_model_text`` limit and prioritisation (the baseline listed the first 400 in
    #: tree order: everything the app sends, since the app caps at 400 itself).
    list_limit: int
    prioritize: bool
    #: A5. The settle re-read (0 = off, the baseline).
    settle_ms: int
    #: A4. Several function calls in one reply. The baseline rejected any reply with more
    #: than one call, so a model told so sends one call per turn: the scripted model splits
    #: its notes and action into separate turns.
    multi_call: bool
    #: A6. ``type_text`` inside a ``sequence`` routine. The baseline could not queue typing,
    #: so each field is its own model turn.
    routine_typing: bool

    def describe(self) -> dict[str, object]:
        return asdict(self)


LANE_A = Mode(
    name="lane_a",
    deep_think=False,
    capture_always=False,
    image_mime="image/jpeg",
    image_width=1440,
    image_height=900,
    list_limit=200,
    prioritize=True,
    settle_ms=300,
    multi_call=True,
    routine_typing=True,
)
BASELINE = Mode(
    name="baseline",
    deep_think=True,
    capture_always=True,
    image_mime="image/png",
    image_width=1920,
    image_height=1200,
    list_limit=400,
    prioritize=False,
    settle_ms=0,
    multi_call=False,
    routine_typing=False,
)

#: Lane A changes the baseline run does NOT reproduce (they run with today's code in both
#: modes). These are limits on historical comparisons, not measured historical runs.
BASELINE_GAPS = (
    "Post-audit freshness: both modes use today's mandatory fresh perception before an "
    "act. The capture-always baseline takes images for these additional looks even when "
    "want_image=False, so its capture count exceeds the historical baseline. The send-form "
    "Lane A absolute capture budget retains its original 16 * 0.6 limit.",
    "A8 (history meaning): today's history text (typed text shown, refusals folded) is used "
    "in both modes; the baseline's history wording is not reproduced.",
    "A9 (honest done): a done with open plan steps is refused and the session goes on in "
    "both modes; at 8851a60 it ended the session ('unfinished'), so the inbox scenario's "
    "premature done would have FAILED the baseline task.",
    "A4 parse rule: the baseline model is assumed to comply perfectly with one call per "
    "turn (no rejected multi-call replies are counted); a model that sometimes bundled "
    "calls would have paid an extra invalid turn each time.",
    "A3 encode cost: perceive latency is the same 0.6 s for PNG-1920 and JPEG-1440 (the "
    "PNG encode of a larger image is slower in reality); only upload bytes and image "
    "tokens differ.",
    "A7 prompt order: today's stable-prefix order is used in both modes (it moves no bytes, "
    "only cache hits, which the latency model does not price).",
    "A10 (owner-away notification) does not change agent work and is not modelled.",
)


@dataclass(frozen=True)
class Latency:
    """Real-scale latency assumptions (seconds unless named otherwise)."""

    #: One model call at the low thinking level: the brief's 2.5 s, +/- jitter.
    model_base_s: float = 2.5
    model_jitter: float = 0.20
    #: ASSUMPTION: extra time the default (high / dynamic) thinking level spends per step
    #: over the low level. The single largest modelled term; the report also gives every
    #: total without it.
    deep_thinking_extra_s: float = 3.5
    #: Prompt processing: 12.5k input tokens per second.
    prefill_s_per_token: float = 0.00008
    text_bytes_per_token: float = 4.0
    #: Gemini image tokens: 258 per 768 x 768 tile (images over 384 px on a side).
    image_tokens_per_tile: int = 258
    image_tile_px: int = 768
    #: Request upload: a 20 Mbit/s uplink. Inline images travel base64 in JSON (x 4/3).
    uplink_bytes_per_s: float = 2.5e6
    #: Encoded size per pixel of a desktop UI screenshot, before the world's complexity
    #: factor: PNG (lossless) and JPEG at quality 0.8.
    png_bytes_per_px: float = 0.45
    jpeg_bytes_per_px: float = 0.11
    #: One perceive: AX walk + capture + encode (the brief's numbers), and when within it
    #: the AX state is read.
    perceive_image_s: float = 0.6
    perceive_text_s: float = 0.25
    ax_snapshot_at_s: float = 0.1
    #: One act round trip, plus keystroke time for typed text.
    act_s: float = 0.15
    type_s_per_char: float = 0.004
    #: The fake owner: answering a guard card, and an ask_user question.
    owner_card_s: float = 2.0
    owner_answer_s: float = 4.0

    def describe(self) -> dict[str, object]:
        return asdict(self)

    def image_bytes(self, mode: Mode, complexity: float) -> int:
        per_px = self.png_bytes_per_px if mode.image_mime == "image/png" else self.jpeg_bytes_per_px
        return int(mode.image_width * mode.image_height * per_px * complexity)

    def image_tokens(self, width: int, height: int) -> int:
        if width <= 384 and height <= 384:
            return self.image_tokens_per_tile
        tiles = math.ceil(width / self.image_tile_px) * math.ceil(height / self.image_tile_px)
        return tiles * self.image_tokens_per_tile


#: Sent on every call in both modes (system instruction + tool declarations).
FIXED_PROMPT_BYTES = len(SYSTEM_INSTRUCTION.encode("utf-8")) + len(
    json.dumps(function_declarations(), separators=(",", ":")).encode("utf-8")
)


@dataclass
class CallCost:
    """The modelled cost of one model call."""

    text_bytes: int
    image_bytes: int
    image_tokens: int
    upload_s: float
    prefill_s: float
    think_s: float
    thinking_extra_s: float

    @property
    def total_s(self) -> float:
        return self.upload_s + self.prefill_s + self.think_s + self.thinking_extra_s


def model_call_cost(
    lat: Latency,
    rng: random.Random,
    *,
    text_bytes: int,
    image_bytes: int,
    image_tokens: int,
    deep_think: bool,
) -> CallCost:
    tokens = (text_bytes + FIXED_PROMPT_BYTES) / lat.text_bytes_per_token + image_tokens
    upload = (
        text_bytes + FIXED_PROMPT_BYTES + math.ceil(image_bytes / 3) * 4
    ) / lat.uplink_bytes_per_s
    jitter = 1.0 + rng.uniform(-lat.model_jitter, lat.model_jitter)
    return CallCost(
        text_bytes=text_bytes,
        image_bytes=image_bytes,
        image_tokens=image_tokens,
        upload_s=upload,
        prefill_s=tokens * lat.prefill_s_per_token,
        think_s=lat.model_base_s * jitter,
        thinking_extra_s=(lat.deep_thinking_extra_s * jitter) if deep_think else 0.0,
    )
