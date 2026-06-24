# agent_host/computer_use/coordinates.py
def denormalize(nx: int, ny: int, width_pt: int, height_pt: int) -> tuple[int, int]:
    """Gemini CU normalized 0-1000 -> display points, clamped to [0, dim]."""
    x = round(max(0, min(1000, nx)) / 1000 * width_pt)
    y = round(max(0, min(1000, ny)) / 1000 * height_pt)
    return (max(0, min(width_pt, x)), max(0, min(height_pt, y)))
