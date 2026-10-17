# tests/unit/test_computer_use_coordinates.py
from agent_host.computer_use.coordinates import denormalize


def test_denormalize_scales_against_points():
    assert denormalize(500, 250, 1440, 900) == (720, 225)


def test_denormalize_clamps_to_bounds():
    # The model's normalized grid is 0-999 (verified against the live preview
    # model). 999 lands at the far edge; anything above clamps to 999, never
    # past the display, and negatives clamp to 0.
    assert denormalize(999, 999, 1440, 900) == (1439, 899)
    assert denormalize(5000, 5000, 1440, 900) == (1439, 899)
    assert denormalize(-50, -50, 1440, 900) == (0, 0)
