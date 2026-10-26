"""Conservative delivery gates for incremental model answers."""

import re


def needs_live_web_audit(prompt: str) -> bool:
    """Skip the extra generation only for clearly context-local requests.

    Tools and their normal authorization still apply. Ambiguous requests keep
    the existing audit, and explicit freshness/search intent takes precedence.
    """
    text = " ".join(prompt.lower().split())
    if re.search(r"\b(?:do not|don't|without|no)\s+(?:use\s+)?tools\b", text):
        return False
    if re.search(r"\b(?:saved memory|our conversation|earlier conversation)\s+only\b", text):
        return False
    if re.search(
        r"\b(?:latest|current|today|news|prices?|availability|weather|stocks?|"
        r"president|ceo|election|recent|look up|lookup|search|browse|online|"
        r"verify|recommend|best|this week|this month|this year)\b|https?://", text,
    ):
        return True
    if re.fullmatch(r"(?:hi|hello|hey|thanks|thank you)[!.? ]*", text):
        return False
    return not bool(re.search(
        r"\b(?:rewrite|rephrase|translate|summarize|shorten|proofread|"
        r"fictional|poem|story|our conversation|saved memory|initial task|"
        r"previous message|earlier message|what (?:did|have) (?:we|you)|"
        r"did you (?:finish|complete)|explain (?:how|why|what))\b", text,
    ))


class AnswerDeliveryBuffer:
    """Avoid displaying split internal prefixes or raw structured payloads."""

    _READY_PREFIX = "FINAL_ANSWER_READY:"

    def __init__(self) -> None:
        self._pending = ""
        self._decided = False
        self._withheld = False
        self.emitted = ""

    def push(self, delta: str) -> str:
        if self._withheld:
            return ""
        if self._decided:
            self.emitted += delta
            return delta
        self._pending += delta
        candidate = self._pending.lstrip()
        if not candidate or self._READY_PREFIX.startswith(candidate):
            return ""
        if candidate.startswith(self._READY_PREFIX):
            self._pending = candidate[len(self._READY_PREFIX):].lstrip()
            candidate = self._pending
            if not candidate:
                return ""
        # A leading fence may contain structured JSON. Preserve the existing
        # complete-response sanitizer rather than exposing an unfinished payload.
        if candidate.startswith(("{", "[", "`")):
            self._withheld = True
            self._pending = ""
            return ""
        self._decided = True
        self.emitted = self._pending
        self._pending = ""
        return self.emitted
