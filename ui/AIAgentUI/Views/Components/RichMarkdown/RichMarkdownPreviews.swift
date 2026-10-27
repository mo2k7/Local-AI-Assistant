//
//  RichMarkdownPreviews.swift
//  AIAgentUI
//

#if DEBUG
import SwiftUI

private let sample = """
## Area under $y = x^2$

The integral is $\\int_0^1 x^2\\,dx = \\frac{1}{3}$, which you can check:

$$
\\int_0^1 x^2\\,dx = \\left[\\frac{x^3}{3}\\right]_0^1 = \\frac{1}{3}
$$

| $x$ | $x^2$ |
|---|---|
| 1 | 1 |
| 2 | 4 |

```python
print(sum(x * x for x in range(3)))
```

And while it streams: $\\frac{1
"""

#Preview("Rich Markdown · Light") {
    RichMarkdownView(text: sample, isStreaming: true).padding().frame(width: 520).preferredColorScheme(.light)
}

#Preview("Rich Markdown · Dark") {
    RichMarkdownView(text: sample, isStreaming: true).padding().frame(width: 520).preferredColorScheme(.dark)
}

#Preview("Rich Markdown · Reduce Motion") {
    RichMarkdownView(text: sample, isStreaming: false).padding().frame(width: 520).forceReducedMotion()
}
#endif
