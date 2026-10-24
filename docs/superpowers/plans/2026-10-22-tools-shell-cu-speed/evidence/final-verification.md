# Final verification: integ/main e063f1f (2026-10-23)

| Check | Result |
|---|---|
| `poetry run pytest -q --no-cov -p no:cacheprovider` | 5409 passed, 8 skipped, 0 failed (6 min 35 s) |
| `poetry run pytest -m e2e_shell` ×3 | 49/49, 49/49, 49/49 |
| `poetry run mypy agent_host` | 1 error: the pre-existing `read_screen/handler.py:49` baseline |
| `poetry run ruff check .` | 27 findings, the same count as the c4dc0b3 baseline; none in files this wave changed |
| `swift build --package-path ui` | OK |
| `swift test --package-path ui` (1023 tests) | 2 issues, neither a regression. `idsResolveBackToSameElement` is in the AXElementMapTests group that needs a real AX window and permission (a known baseline). `deviceRegisterSendsTheShellCapabilities` timed out at 10 s under full-suite load and passed 3/3 when run on its own. |
| `swift test --package-path ui/AIAgentCore` | 574 passed, 1 skipped, 0 failed |

The app was not launched: per the owner's directive, no live tests were run overnight.
