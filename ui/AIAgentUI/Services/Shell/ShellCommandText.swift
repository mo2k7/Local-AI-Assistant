import Foundation

/// Ruling 82a: the one rule for which characters a shell command may contain. Identical
/// to the backend's `command_text` (pinned by tests/fixtures/shell/grant_rules.json
/// "command_text"); the backend refuses before any card, and the app checks again before
/// it runs anything.
///
/// Refused: every C0 control except tab and LF (the backend turns CRLF into LF first, so
/// any carriage return here is a bare one), DEL, every C1 control, the bidi controls
/// (U+200E, U+200F, U+202A–202E, U+2066–2069) and U+2028/2029. Everything else is allowed,
/// including the emoji joiner U+200D and the variation selectors U+FE00–FE0F.
enum ShellCommandText {
    /// The shell syntax a sudo argv element may never contain (the backend's `sudo_argv`).
    static let sudoSyntax: Set<Unicode.Scalar> = Set("|;&<>()$`*?[]{}~!#\\".unicodeScalars)

    static func isRefused(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x20 { return v != 0x09 && v != 0x0A }
        if (0x7F...0x9F).contains(v) { return true }
        if v == 0x200E || v == 0x200F || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { return true }
        return v == 0x2028 || v == 0x2029
    }

    /// CRLF → LF (what the backend does before the card).
    static func normaliseNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Why `text` can't run; nil when it can.
    static func problem(_ text: String) -> String? {
        if text.unicodeScalars.contains("\r") {
            return "The command contains a carriage return (\\r) that isn't part of a line break; nothing was run."
        }
        let bad = text.unicodeScalars.filter(isRefused)
        guard !bad.isEmpty else { return nil }
        var shown: [String] = []
        for scalar in bad.prefix(8) {
            let name = String(format: "U+%04X", scalar.value)
            if !shown.contains(name) { shown.append(name) }
        }
        return "The command contains invisible control or text-direction characters (\(shown.joined(separator: ", "))); "
            + "nothing was run."
    }

    /// Why one sudo argv element can't run; nil when fine.
    static func sudoElementProblem(_ element: String) -> String? {
        if element.unicodeScalars.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" || sudoSyntax.contains($0) }) {
            return "a privileged argument contains shell syntax or a control character"
        }
        return problem(element) == nil ? nil : "a privileged argument contains shell syntax or a control character"
    }
}
