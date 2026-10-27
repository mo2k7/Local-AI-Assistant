# SwiftMath (vendored)

- Upstream: https://github.com/mgriebling/SwiftMath, tag `1.7.3`, revision
  `fa8244ed032f4a1ade4cb0571bf87d2f1a9fd2d7`. MIT (`LICENSE`); Latin Modern Math is under the
  GUST Font License (`Sources/SwiftMath/mathFonts.bundle/GUST-FONT-LICENSE.txt`).
- Owner approved SwiftMath for chat math on 2026-10-27 (power features Session 1).

## Licensing (docs/licensing_policy.md: third-party parts keep their own licenses)

- **SwiftMath code: MIT.** Use and modification in this proprietary app are allowed; the
  condition is that the copyright and permission notice travel with copies, so `LICENSE` stays
  in this folder and a copy (`Sources/SwiftMath/SwiftMath-LICENSE.txt`) is a package resource:
  it ships inside the app in `SwiftMath_SwiftMath.bundle`, and the launcher's verify step
  refuses an app bundle without it.
- **Latin Modern Math font: GUST Font License** (LPPL 1.3c). The font ships unmodified, with
  `GUST-FONT-LICENSE.txt` beside it in the same resource bundle (so it's inside the app too). The
  license asks that modified fonts be renamed; this copy isn't modified.

## Differences from upstream

1. **Asserts compiled out** (`-assert-config Release` in `Package.swift`). The app is built in
   debug, and 29 `assert`s in the parser and typesetter trap on malformed TeX a model can write
   (a fuzz run hit `MTMathListBuilder.swift:240` and `MTMathListDisplay.swift:314` within a few
   hundred random inputs). With asserts off, 50,000 random inputs typeset without a crash.
2. **One font.** Only `latinmodern-math` (the default `MTMathUILabel` uses) ships; the other 13
   upstream fonts are dropped (7.1 MB). Fonts load by name on demand.
3. No test target, examples or images.
4. `SwiftMath-LICENSE.txt` (a copy of `LICENSE`) is an added resource, so the notice ships in the app.

Swift sources are byte-identical to the tag. `\textcolor` after another atom still traps in
upstream code (an array index and a force-unwrap); the app never passes any `\…color` macro
(`SwiftMathTypesetter.accepts`). To upgrade: copy `Sources/SwiftMath/{MathRender,MathBundle}`
from the new tag, keep this manifest, rerun `SwiftMathTypesetterTests`, and fuzz again:
`FUZZ_SEED=1 FUZZ_COUNT=5000 swift test --package-path ui --filter SwiftMathFuzzTests` (several seeds).
