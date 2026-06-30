# Demo Video Storyboard (~88–92s)

**Active tools (ranked):** `apply_ops` · `planner` · `search_files` · `browse_web` · `read_document`. `gen_image` excluded (non-functional). Captions burned in; silent; 1920×1080. Best thumbnail frame: the Plan-Mode approval card (Beat 2).

| # | Beat | ~sec | Tools / features | On-screen captions |
|---|------|:----:|------------------|--------------------|
| 0 | Title card | 3 | — | **Local AI Assistant** — *A privacy-first, native macOS automation agent* · SwiftUI · Python · Gemini |
| 1 | Direct-mode open — finds files and summarizes a PDF | 10 | Direct, `search_files`, `read_document` (pdf), `metadata` | *Plain English → find and understand your files* |
| 2 | Plan → Approve → Apply | 22 | Plan, `planner`, `plan_ops`, `create_dir`, `apply_ops`, approval gate | *Plan Mode: the agent proposes — you approve* → *Nothing touches disk without your OK* → *Trash-safe: every delete is reversible* |
| 3 | Memory across sessions | 16 | semantic memory, encrypted SQLite | *It remembers — encrypted, on-device* → *New session — same context* |
| 4 | Security in action | 14 | `_path_security`, refusal, encrypted audit | *The LLM is treated as untrusted* → *Path sandbox blocks out-of-bounds access* → *Every action: encrypted, hash-chained audit log* |
| 5 | Web access, SSRF-guarded | 8 | `browse_web` | *Reaches the live web — SSRF-guarded* → *private-IP blocking · DNS-over-HTTPS · redirect auditing* |
| 6 | Teacher-mode flash | 4 | Teacher, `notes` | *Teacher mode: learn as it works* |
| 7 | Outro card | 5 | — | *Hexagonal architecture · 12 sandboxed tools · 53 test suites* · **github.com/mo2k7/Local-AI-Assistant** |
