"""Query words for `files find`: folded, split on separators, matched in any order."""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from difflib import SequenceMatcher
from functools import lru_cache

# Words a request often carries that never name a file. Dropped only while at least
# one other word remains ("my march invoice file" -> "march invoice").
_FILLER = frozenset({
    "a", "an", "the", "my", "of", "for", "in", "on", "to", "and", "or", "with", "from",
    "file", "files", "folder", "folders", "named", "called", "document", "documents",
})
_SPLIT = re.compile(r"[\W_]+", re.UNICODE)


def fold(text: str) -> str:
    """Case- and accent-insensitive form (NFD names from APFS compare equal to NFC)."""
    if text.isascii():
        return text.lower()
    decomposed = unicodedata.normalize("NFKD", text)
    return "".join(ch for ch in decomposed if not unicodedata.combining(ch)).casefold()


def words(text: str) -> list[str]:
    return [word for word in _SPLIT.split(fold(text)) if word]


def query_tokens(query: str) -> list[str]:
    """Distinct folded words of the query, in order, without filler words."""
    found = list(dict.fromkeys(words(query)))
    meaningful = [word for word in found if word not in _FILLER]
    return meaningful or found


@dataclass(frozen=True)
class NameMatch:
    tier: int  # 0 exact name, 1 exact phrase, 2 all words in name, 3 name+path, 5 fuzzy
    coverage: int  # query words found in the file name itself


NO_MATCH = NameMatch(99, 0)


class QueryMatcher:
    """Matches one query against many names; per-query work is done once."""

    def __init__(self, query: str) -> None:
        self.tokens = query_tokens(query)
        self.phrase = " ".join(words(query))
        # Typo tolerance only for alphabetic words of 4+ letters (never numbers/dates).
        self._fuzzy = [
            (token, SequenceMatcher(None, b=token))
            for token in self.tokens
            if len(token) >= 4 and token.isalpha()
        ]

    def _close(self, token: str, candidates: list[str]) -> bool:
        for fuzzy_token, matcher in self._fuzzy:
            if fuzzy_token != token:
                continue
            for word in candidates:
                if abs(len(word) - len(token)) > 2:
                    continue
                matcher.set_seq1(word)
                if (matcher.real_quick_ratio() >= 0.8 and matcher.quick_ratio() >= 0.8
                        and matcher.ratio() >= 0.8):
                    return True
        return False

    def match(self, name: str, parent: str) -> NameMatch:
        """How a file name (and its folder path, relative to the root) matches."""
        tokens = self.tokens
        if not tokens:
            return NO_MATCH
        folded_name = fold(name)
        in_name = [token for token in tokens if token in folded_name]
        coverage = len(in_name)
        if coverage == len(tokens):
            name_words = _cached_words(name)
            stem = name.rsplit(".", 1)[0] if "." in name else name
            phrase = self.phrase
            if phrase and phrase in {" ".join(_cached_words(stem)), " ".join(name_words)}:
                return NameMatch(0, coverage)
            exact = bool(phrase) and f" {phrase} " in f" {' '.join(name_words)} "
            return NameMatch(1 if exact else 2, coverage)
        folded_parent = fold(parent)
        missing = [token for token in tokens if token not in folded_name]
        if all(token in folded_parent for token in missing):
            return NameMatch(3, coverage)
        if not self._fuzzy:
            return NO_MATCH
        candidates = _cached_words(name) + _cached_words(parent)
        if all(token in folded_parent or self._close(token, candidates) for token in missing):
            return NameMatch(5, coverage)
        return NO_MATCH


@lru_cache(maxsize=4096)
def _cached_words_tuple(text: str) -> tuple[str, ...]:
    return tuple(words(text))


def _cached_words(text: str) -> list[str]:
    return list(_cached_words_tuple(text))


def match_name(query: str, tokens: list[str], name: str, parent: str) -> NameMatch:
    """One-off form of QueryMatcher.match (tokens are recomputed from the query)."""
    return QueryMatcher(query).match(name, parent)


def content_snippet(tokens: list[str], text: str) -> str:
    """A short excerpt around the first query word when every word occurs, else ""."""
    folded = fold(text)
    positions = [folded.find(token) for token in tokens]
    if not tokens or min(positions) < 0:
        return ""
    index = min(positions)
    # Folding can change lengths (accents, ß); then quote the folded text.
    source = text if len(folded) == len(text) else folded
    return source[max(0, index - 60):index + 180]
