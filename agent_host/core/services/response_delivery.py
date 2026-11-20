"""Conservative delivery gates for incremental model answers."""

import re


_CONTEXT_ONLY = re.compile(
    r"\b(?:do not|don't|without|no)\s+(?:(?:use|using)\s+)?(?:any\s+)?tools\b|"
    r"\b(?:do not|don't)\s+(?:browse|search (?:online|the web))\b|"
    r"\bwithout\s+(?:browsing|searching (?:online|the web))\b|"
    r"\b(?:only\s+(?:from\s+)?(?:saved memory|our conversation|earlier conversation)|"
    r"(?:saved memory|our conversation|earlier conversation)\s+only)\b"
)
_EXTERNAL_INTENT = re.compile(
    r"\b(?:latest|current(?:ly)?|today|news|prices?|availability|weather|stocks?|"
    r"president|ceo|elections?|recent(?:ly)?|look up|lookup|search|browse|online|"
    r"verify|recommend(?:ations?)?|suggest(?:ions?)?|best|this week|this month|this year)\b"
    r"|https?://"
)


def needs_live_web_audit(prompt: str) -> bool:
    """Audit an unaided draft only when the owner asks for fresh facts, lookup or advice.

    A suggestion is a recommendation. An explicit local-only constraint applies to either.
    On every request the selected model can still choose tools on its first call.
    """
    text = " ".join(prompt.lower().replace("’", "'").split())
    return not _CONTEXT_ONLY.search(text) and bool(_EXTERNAL_INTENT.search(text))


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
