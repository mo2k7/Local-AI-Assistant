"""Deterministic relevance: match tier, word coverage, recency, then folder proximity."""

from pathlib import Path

from agent_host.adapters.tools.files.query import NameMatch


def rank_key(path: Path, match: NameMatch, *, content_hit: bool, modified: float,
             folder_hint: str) -> tuple[int, int, float, int, str]:
    """Tiers: 0 exact name, 1 exact phrase in name, 2 all words in name, 3 words in
    name and folder path, 4 content only, 5 fuzzy name. Within a tier, more query
    words in the file name first, then the most recently modified."""
    tier = match.tier
    if content_hit and tier > 3:
        tier = 4
    proximity = 1000
    if folder_hint:
        hint = folder_hint.casefold().rstrip("/")
        for distance, parent in enumerate(path.parents):
            if parent.name.casefold() == hint or str(parent).casefold() == hint:
                proximity = distance
                break
    return tier, -match.coverage, -modified, proximity, str(path)
