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

private let diagrams = """
```mermaid
sequenceDiagram
autonumber
actor O as Owner
participant A as Agent
O->>A: Tidy Downloads
A->>A: scan
Note over O,A: Owner approves the plan
A-->>O: Moved 12 files
```

```mermaid
stateDiagram-v2
[*] --> Working
Working --> Paused : pause after this step
Paused --> Working : continue
Working --> [*]
```

```mermaid
pie showData title Where the time went
"Reading" : 42.5
"Writing" : 30
"Waiting" : 27.5
```
"""

#Preview("Diagrams · Light") {
    ScrollView { RichMarkdownView(text: diagrams, isStreaming: false).padding() }
        .frame(width: 560, height: 760).preferredColorScheme(.light)
}

#Preview("Diagrams · Dark") {
    ScrollView { RichMarkdownView(text: diagrams, isStreaming: false).padding() }
        .frame(width: 560, height: 760).preferredColorScheme(.dark)
}

#Preview("Diagrams · Reduce Motion") {
    ScrollView { RichMarkdownView(text: diagrams, isStreaming: false).padding() }
        .frame(width: 560, height: 760).forceReducedMotion()
}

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
