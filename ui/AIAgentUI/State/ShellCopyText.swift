//
//  ShellCopyText.swift
//  AIAgentUI
//
//  What "Copy output" puts on the clipboard. Command output is untrusted, and
//  pasting it into another terminal, editor or chat must never carry anything a
//  terminal would act on or a reader could be misled by. So the copied text is
//  plain text only:
//
//  - Every escape sequence is removed, not just colors: CSI (`ESC [ …`, including
//    erase-line, conceal `ESC[8m`, cursor moves), OSC (including OSC 52 clipboard
//    writes and OSC 8 hyperlinks, ended by BEL or ST), DCS, APC, PM and SOS strings,
//    the two-byte and charset forms (`ESC c`, `ESC 7`, `ESC ( B`), and the 8-bit
//    (C1) introducers U+009B, U+009D, U+0090, U+0098, U+009E, U+009F. No ESC
//    scalar can survive, whatever the input.
//  - Every other control character (C0, DEL and C1) is dropped, except newline and
//    tab. A carriage return is not copied: carriage-return progress collapses the
//    way the drawer shows it (the text after the last lone `\r` on a line; `\r\n` and
//    `\r\r\n` are line endings; an escape sequence alone does not blank the line).
//  - Bidi, zero-width and other format characters, and line/paragraph separators, are
//    written as visible `⟨U+XXXX⟩` escapes (`ApprovalDisplayText`), so a pasted command
//    cannot be visually disguised.
//
//  A string sequence that is never terminated ends at the next newline (or at a new
//  ESC), so a broken one cannot swallow the rest of the output.
//

import Foundation

enum ShellCopyText {
    /// A CSI parameter run longer than this is not one; its bytes after the cap stay as text.
    private static let maxCSIParameterBytes = 64

    /// `sanitized`, computed on a background thread so even a huge output never stalls the UI.
    /// The caller puts the result on the pasteboard back on the main actor.
    static func sanitizedOffMain(_ raw: String) async -> String {
        await Task.detached(priority: .userInitiated) { sanitized(raw) }.value
    }

    static func sanitized(_ raw: String) -> String {
        let scalars = Array(raw.unicodeScalars)
        // Strings, appended to a piece at a time (amortised O(1)): never `append(contentsOf:)` on a
        // `UnicodeScalarView`, which is O(n) per call and made this quadratic.
        var committed = ""
        var line = ""
        var pendingCR = false
        var index = 0

        /// Appends text to the line. A pending `\r` returns to the start of the line first.
        func append(_ scalar: Unicode.Scalar) {
            if pendingCR {
                line.removeAll(keepingCapacity: true)
                pendingCR = false
            }
            ApprovalDisplayText.append(scalar, to: &line.unicodeScalars)
        }

        while index < scalars.count {
            let scalar = scalars[index]
            switch scalar.value {
            case 0x1B:
                index = endOfEscape(scalars, from: index)
            case 0x9B:                                       // C1 CSI
                index = endOfCSI(scalars, from: index + 1)
            case 0x9D, 0x90, 0x98, 0x9E, 0x9F:               // C1 OSC, DCS, SOS, PM, APC
                index = endOfString(scalars, from: index + 1)
            case 0x0A:
                pendingCR = false
                committed.append(line)
                committed.append("\n")
                line.removeAll(keepingCapacity: true)
                index += 1
            case 0x0D:
                pendingCR = true
                index += 1
            case 0x09:
                append(scalar)
                index += 1
            case 0x00...0x1F, 0x7F...0x9F:                   // every other control character
                index += 1
            default:
                if scalar.value < 0x7F, !pendingCR {                 // printable ASCII: the common case
                    line.unicodeScalars.append(scalar)
                } else {
                    append(scalar)
                }
                index += 1
            }
        }
        committed.append(line)
        return committed
    }

    // MARK: Sequences

    /// The index after the sequence that starts with the ESC at `start`.
    private static func endOfEscape(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        let next = start + 1
        guard next < scalars.count else { return next }
        switch scalars[next].value {
        case 0x5B:                                           // [  CSI
            return endOfCSI(scalars, from: next + 1)
        case 0x5D, 0x50, 0x58, 0x5E, 0x5F:                   // ]  OSC, P  DCS, X  SOS, ^  PM, _  APC
            return endOfString(scalars, from: next + 1)
        case 0x20...0x2F:                                    // intermediates, then a final byte (ESC ( B)
            var index = next
            while index < scalars.count, (0x20...0x2F).contains(scalars[index].value) { index += 1 }
            if index < scalars.count, (0x30...0x7E).contains(scalars[index].value) { index += 1 }
            return index
        case 0x30...0x7E:                                    // two-byte sequence (ESC c, ESC 7, ESC \)
            return next + 1
        default:                                             // ESC then a control or non-ASCII: drop the ESC only
            return next
        }
    }

    /// The index after a CSI sequence whose parameters start at `start`.
    private static func endOfCSI(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        var index = start
        while index < scalars.count, (0x20...0x3F).contains(scalars[index].value),
              index - start < maxCSIParameterBytes {
            index += 1
        }
        if index < scalars.count, (0x40...0x7E).contains(scalars[index].value) { index += 1 }
        return index
    }

    /// The index after an OSC / DCS / SOS / PM / APC string whose body starts at `start`:
    /// after BEL, ST (ESC \ or U+009C) or CAN/SUB; before a newline or a new ESC.
    private static func endOfString(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        var index = start
        while index < scalars.count {
            switch scalars[index].value {
            case 0x07, 0x9C, 0x18, 0x1A:
                return index + 1
            case 0x1B:
                if index + 1 < scalars.count, scalars[index + 1] == "\\" { return index + 2 }
                return index                                 // a new escape sequence begins
            case 0x0A:
                return index                                 // unterminated: do not swallow the next line
            default:
                index += 1
            }
        }
        return index
    }
}
