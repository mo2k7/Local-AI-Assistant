"""Review or regenerate the renderer's allowlist of page globals for the bundled WebKit.

The renderer's capability canary refuses to render when a page realm exposes a global
that is not in agent_host/adapters/tools/browse_web/webkit_globals.json, so a WebKit
upgrade that adds an API (possibly one that opens sockets directly) falls back to static
text until a person reviews the difference here.

    poetry run python scripts/webkit_globals_allowlist.py           # show the difference
    poetry run python scripts/webkit_globals_allowlist.py --write   # accept it (review first!)

Runs headless WebKit on about:blank only; it loads no URL and makes no network request.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from agent_host.adapters.tools.browse_web import render  # noqa: E402

_SNAPSHOT = """() => {
  const frame = document.createElement('iframe');
  document.documentElement.appendChild(frame);
  const names = new Set(), navigator = new Set();
  for (const realm of [window, frame.contentWindow]) {
    for (const name of Object.getOwnPropertyNames(realm)) {
      if (/^[0-9]+$/.test(name) || /^__(agent_document_|playwright|pw)/.test(name)) continue;
      let value = null;
      try { value = realm[name]; } catch (error) {}
      if (value !== undefined) names.add(name);
    }
    for (const name of Object.getOwnPropertyNames(realm.Navigator.prototype)) {
      navigator.add(name);
    }
  }
  return {window: [...names].sort(), navigator: [...navigator].sort()};
}"""


async def snapshot() -> dict[str, object]:
    from playwright.async_api import async_playwright

    async with async_playwright() as driver:
        browser = await driver.webkit.launch(headless=True)
        try:
            context = await browser.new_context(service_workers="block")
            await context.add_init_script(render._scrub_script())
            page = await context.new_page()
            current = await page.evaluate(_SNAPSHOT)
            current["webkit"] = browser.version
            return current
        finally:
            await browser.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--write", action="store_true", help="replace the allowlist")
    args = parser.parse_args()
    current = asyncio.run(snapshot())
    capable = re.compile(render._SCRUBBED_PATTERN)
    leaked = [name for name in current["window"] if capable.search(name)]
    if leaked:
        print(f"Network-capable globals survive the init script: {leaked}", file=sys.stderr)
        return 1
    path = render._ALLOWLIST_PATH
    reviewed = json.loads(path.read_text()) if path.exists() else {"window": [], "navigator": []}
    for key in ("window", "navigator"):
        added = sorted(set(current[key]) - set(reviewed[key]))
        removed = sorted(set(reviewed[key]) - set(current[key]))
        print(f"{key}: +{len(added)} {added[:50]}  -{len(removed)} {removed[:50]}")
    if args.write:
        path.write_text(json.dumps(current, indent=1, sort_keys=True) + "\n")
        print(f"Wrote {path} for WebKit {current['webkit']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
