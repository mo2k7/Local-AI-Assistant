# Shared rules (non-negotiable)

Every agent must satisfy all of these. If a surface spec seems to conflict, the rule wins and the conflict is reported in the PR.

1. **Allow and Deny weigh the same.** Equal-width, equal-style buttons on every approval, access request and setup step. No default button. Return does nothing; Esc is Deny.
2. **Risk is never color alone.** Color, CAPS label and icon together. High risk always adds Touch ID inline.
3. **Nothing runs while you decide.** Pending cards can’t be collapsed or hidden. Unanswered approvals deny themselves after 2:00 and say so.
4. **Always Allow is exact.** Same action, same place. Anything different asks again. Every rule is listed and editable in Settings › Without Asking.
5. **You can always take over.** Stop is visible while running. In Computer Use any key or mouse move pauses instantly.
6. **Corrections are first-class.** Typing while it runs adds a blue “You” node to the timeline and changes the plan without stopping.
7. **Everything can be undone or says why not.** Receipts undo per file, per folder or all, with no time limit while the file is where the task left it. Otherwise the row reads “Can’t undo” and why.
8. **Honest summaries.** Receipt sentences are built from the journal’s counts, never written by the model. Document answers say which pages they read.
9. **Calm native surfaces.** Use semantic window and content backgrounds, clear spacing and selective separators. Materials belong on transient surfaces, with an opaque fallback for Reduce Transparency and stronger separators for Increase Contrast. AppKit owns each native window’s single outer edge and shadow; do not draw a second shell stroke or shadow. The full workspace is primary; the compact panel shares its task and draft.
10. **No emoji, no illustration.** SF Symbols only, medium or semibold, 10–20pt. Unicode only for key hints (⌥ ⌘ ⏎ ⇧).

## Interaction constants

| Constant | Value |
|---|---|
| Approval auto-deny | 120 s; card says it was denied by timeout |
| Countdown turns risk color | last 20 s |
| Approval keys | Esc = Deny; Return = no-op; no default button |
| Buttons in a decision row | equal width (`flex: 1 1 0`), identical neutral style |
| High-risk Allow | Touch ID (`LAContext.evaluatePolicy(.deviceOwnerAuthentication)`) every time |
| High-risk settings | can be Ask First or Never; never Allow |
| Loosening a high-risk permission | Touch ID sheet; tightening applies instantly |
| Receipt notification | hides after 8 s when all OK (pauses on hover); stays when any problem |
| Undo | no expiry while file is still at the task's destination (same inode); else "Can't undo" + reason |
| Computer Use takeover | any key or mouse move > 24 px accumulated → pause instantly |
| Always Allow rule | exact action + exact place; anything different asks again |
| Blocked paths | `~/Library`, `~/.ssh`, Keychains (only via the keychain tool with Touch ID) |
| Shortcut | ⌥ Space opens the panel |
| Panel size | 400 × 600 ideal, 300 × 400 min, no max |

## Voice

Calm, direct, second person. Title Case for buttons, menu items and headings; sentence case for body. Agent never says "I" in chrome. No emoji. Key hints use glyphs without brackets: `⏎ Send · ⇧⏎ Newline`, `⌥ Space`. Copy is in each `reference/*.copy.md`; use it verbatim.
