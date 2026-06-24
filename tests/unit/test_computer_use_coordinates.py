# tests/unit/test_computer_use_coordinates.py
from agent_host.computer_use.coordinates import denormalize


def test_denormalize_scales_against_points():
    assert denormalize(500, 250, 1440, 900) == (720, 225)


def test_denormalize_clamps_to_bounds():
    assert denormalize(1000, 1000, 1440, 900) == (1440, 900)
    assert denormalize(-50, -50, 1440, 900) == (0, 0)
