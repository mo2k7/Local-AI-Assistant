"""Deterministic relevance tiers, then recency and folder proximity."""

from pathlib import Path


def rank_key(path: Path, query: str, *, content_hit: bool, modified: float,
             folder_hint: str) -> tuple[int, float, int, str]:
    query = query.casefold()
    name = path.name.casefold()
    if query in {name, path.stem.casefold()}:
        tier = 0
    elif name.startswith(query):
        tier = 1
    elif content_hit:
        tier = 2
    else:
        tier = 3
    proximity = 1000
    if folder_hint:
        hint = folder_hint.casefold().rstrip("/")
        for distance, parent in enumerate(path.parents):
            if parent.name.casefold() == hint or str(parent).casefold() == hint:
                proximity = distance
                break
    return tier, -modified, proximity, str(path)
