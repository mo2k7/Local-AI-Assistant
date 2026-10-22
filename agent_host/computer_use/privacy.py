"""Conservative secret checks for new text-read and progress surfaces."""

import re

_SECRET = re.compile(
    r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----|"
    r"\b(?:sk-[A-Za-z0-9_-]{20,}|AIza[A-Za-z0-9_-]{25,}|gh[pousr]_[A-Za-z0-9]{20,})\b|"
    r"\b(?:password|api[_ -]?key|secret[_ -]?key|access[_ -]?token)\s*[:=]\s*\S+",
    re.IGNORECASE,
)
_SENSITIVE_LABEL = re.compile(
    r"\b(?:password|passcode|cvv|cvc|card number|api key|secret key|recovery phrase|verification code)\b",
    re.I,
)


def sensitive_label(label: str) -> bool:
    return bool(_SENSITIVE_LABEL.search(label))


def contains_secret(text: str) -> bool:
    if _SECRET.search(text):
        return True
    for match in re.finditer(r"(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)", text):
        digits = [int(c) for c in match.group() if c.isdigit()]
        if len(set(digits)) < 2:
            continue
        check = sum(
            (d * 2 - 9 if d >= 5 else d * 2) if i % 2 else d for i, d in enumerate(reversed(digits))
        )
        if check % 10 == 0:
            return True
    return False
