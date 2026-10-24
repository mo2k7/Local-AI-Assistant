---
description: Compare a built view against its prototype state
argument-hint: <surface number 01-12>
---

1. Open `design/components/$ARGUMENTS *.dc.html` in a browser (`open`), select the chosen variant and each demo state; capture screenshots at 1x into `handoff/diff/$ARGUMENTS/proto-<state>.png`.
2. Render the matching SwiftUI Previews to PNG (`ImageRenderer`) into `handoff/diff/$ARGUMENTS/app-<state>.png`.
3. For each pair list differences > 0.5 pt or any color/copy mismatch, citing the anatomy line. Write `handoff/diff/$ARGUMENTS/report.md`.
