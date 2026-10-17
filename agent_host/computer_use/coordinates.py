# agent_host/computer_use/coordinates.py

# Gemini computer-use returns coordinates in a normalized 0-999 grid (verified
# against gemini-2.5-computer-use-preview-10-2025). The center of a cell of
# width W is at (i + 0.5)/1000 * W, so dividing by 1000 (not 999) and rounding
# lands on pixel centers without drifting a pixel high at the right/bottom edge.
_CU_COORD_SCALE = 1000


def denormalize(nx: int, ny: int, width_pt: int, height_pt: int) -> tuple[int, int]:
    """Gemini CU normalized 0-999 -> display points, clamped to [0, dim]."""
    x = round(max(0, min(999, nx)) / _CU_COORD_SCALE * width_pt)
    y = round(max(0, min(999, ny)) / _CU_COORD_SCALE * height_pt)
    return (max(0, min(width_pt, x)), max(0, min(height_pt, y)))
