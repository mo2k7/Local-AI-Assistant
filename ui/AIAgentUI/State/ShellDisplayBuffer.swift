//
//  ShellDisplayBuffer.swift
//  AIAgentUI
//
//  Turns streamed shell output into the text the terminal drawer draws, one
//  chunk at a time. Each chunk is processed once; the whole window is never
//  rescanned, so a noisy command costs time proportional to what it prints.
//
//  What it does, in one pass over the scalars:
//  - Strips ANSI CSI sequences (colors, erase-line, cursor moves), even when a
//    sequence is cut by a chunk boundary. Output is TERM=dumb and NO_COLOR, so
//    these are rare, but build tools print them anyway.
//  - Renders carriage-return progress the way a terminal shows it: on a line,
//    only the text after the last lone `\r` is kept. `\r\n` (and `\r\r\n`) is just
//    a newline, even when the `\r` and the `\n` arrive in different chunks, and an
//    escape sequence after a `\r` does not blank the line: only text does.
//  - Draws every other control, invisible and bidi character as a visible
//    `⟨U+XXXX⟩` escape (`ApprovalDisplayText`), after the two steps above.
//  - Keeps only the last `windowBytes` of the result.
//
//  Chunk boundaries never change the result: appending a string in pieces gives
//  exactly `render` of the whole string.
//

import Foundation

struct ShellDisplayBuffer: Equatable, Sendable {
    static let defaultWindowBytes = 64 * 1024
    /// A CSI sequence longer than this is not one. It is shown instead of swallowing output.
    private static let maxSequenceBytes = 64

    let windowBytes: Int
    /// The last ≤ `windowBytes` of the processed output (what the drawer draws).
    private(set) var text = ""
    /// Processed bytes before `text` (so a "[… N earlier bytes not shown]" line can say so).
    private(set) var hiddenBytes = 0

    private enum Sequence: Equatable, Sendable { case none, escape, csi }

    /// Finished lines (escaped), trimmed lazily to about `windowBytes`.
    private var committed = ""
    /// Everything ever committed, in bytes, including what was trimmed away.
    private var committedTotalBytes = 0
    /// The line being built (escaped). A lone `\r` clears it.
    private var current = ""
    private var pendingCR = false
    private var sequence: Sequence = .none
    private var sequenceText = ""

    init(windowBytes: Int = defaultWindowBytes) {
        self.windowBytes = max(windowBytes, 1)
    }

    /// The whole of `raw`, as if it had arrived at once and the stream had ended.
    static func render(_ raw: String, windowBytes: Int = defaultWindowBytes) -> ShellDisplayBuffer {
        var buffer = ShellDisplayBuffer(windowBytes: windowBytes)
        buffer.append(raw)
        buffer.finalize()
        return buffer
    }

    // MARK: Streaming

    mutating func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        for scalar in chunk.unicodeScalars { consume(scalar) }
        rebuild()
    }

    /// The stream ended: an escape sequence still open is shown (escaped), not hidden.
    mutating func finalize() {
        switch sequence {
        case .none: return
        case .escape: appendEscaped("\u{1B}")
        case .csi: abandonSequence()
        }
        sequence = .none
        rebuild()
    }

    // MARK: One scalar

    private mutating func consume(_ scalar: Unicode.Scalar) {
        let value = scalar.value
        switch sequence {
        case .none:
            if !pendingCR, value >= 0x20, value < 0x7F {           // plain ASCII: the common case
                current.unicodeScalars.append(scalar)
                spillIfTooLong()
                return
            }
            consumeText(scalar)
        case .escape:
            if scalar == "[" {
                sequence = .csi
                sequenceText = "\u{1B}["
            } else {
                sequence = .none
                appendEscaped("\u{1B}")
                consume(scalar)
            }
        case .csi:
            if (0x20...0x3F).contains(value) {                      // parameters and intermediates
                if sequenceText.utf8.count >= Self.maxSequenceBytes {
                    abandonSequence()
                    consume(scalar)
                } else {
                    sequenceText.unicodeScalars.append(scalar)
                }
            } else if (0x40...0x7E).contains(value) {               // the final byte: drop the sequence
                sequence = .none
                sequenceText = ""
            } else {                                                // not part of a sequence
                abandonSequence()
                consume(scalar)
            }
        }
    }

    private mutating func consumeText(_ scalar: Unicode.Scalar) {
        switch scalar {
        case "\n":
            pendingCR = false
            commitLine()
        case "\r":
            pendingCR = true                                        // the line is replaced only once text follows
        default:
            if scalar == "\u{1B}" {                                // an escape sequence alone does not blank the line
                sequence = .escape
                return
            }
            appendEscaped(scalar)
            spillIfTooLong()
        }
    }

    /// An escape that turned out not to be a sequence: show its bytes.
    private mutating func abandonSequence() {
        let pending = sequenceText
        sequence = .none
        sequenceText = ""
        appendEscaped("\u{1B}")
        for scalar in pending.unicodeScalars.dropFirst() {                // printable ASCII
            current.unicodeScalars.append(scalar)
        }
        spillIfTooLong()
    }

    /// Adds a visible character to the line. A pending `\r` returned to the start of the line,
    /// so the old text goes first.
    private mutating func appendEscaped(_ scalar: Unicode.Scalar) {
        if pendingCR {
            current = ""
            pendingCR = false
        }
        ApprovalDisplayText.append(scalar, to: &current.unicodeScalars)
    }

    // MARK: Lines and the window

    private mutating func commitLine() {
        committed.append(current)
        committed.append("\n")
        committedTotalBytes += current.utf8.count + 1
        current = ""
        trimCommitted()
    }

    /// A line longer than the window can no longer be shown whole: move it out of the
    /// editable line (a later `\r` then only affects what follows).
    private mutating func spillIfTooLong() {
        guard current.utf8.count > windowBytes else { return }
        committed.append(current)
        committedTotalBytes += current.utf8.count
        current = ""
        trimCommitted()
    }

    private mutating func trimCommitted() {
        if committed.utf8.count > 2 * windowBytes {
            committed = Self.suffix(of: committed, bytes: windowBytes)
        }
    }

    private mutating func rebuild() {
        let currentBytes = current.utf8.count
        if currentBytes >= windowBytes {
            text = Self.suffix(of: current, bytes: windowBytes)
        } else if committed.isEmpty {
            text = current
        } else {
            let room = windowBytes - currentBytes
            text = (committed.utf8.count <= room ? committed : Self.suffix(of: committed, bytes: room)) + current
        }
        hiddenBytes = committedTotalBytes + currentBytes - text.utf8.count
    }

    /// The last `bytes` UTF-8 bytes of `string`, starting on a character boundary.
    static func suffix(of string: String, bytes: Int) -> String {
        let utf8 = string.utf8
        guard utf8.count > bytes else { return string }
        let scalars = string.unicodeScalars
        var start = utf8.index(utf8.endIndex, offsetBy: -bytes)
        while start < utf8.endIndex, start.samePosition(in: scalars) == nil {
            start = utf8.index(after: start)
        }
        return String(scalars[start...])
    }
}
