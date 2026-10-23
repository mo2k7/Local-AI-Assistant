import Foundation

// Shared building blocks of the shell output pipeline (fix round 5):
// the terminal-control stripper, the private-key block filter, and the clock
// the streaming collector runs on. Both the drawer stream (`RunCollector`) and
// the model text (`ShellRedactor.modelText`, Ruling 62h) use the SAME stripper
// and key filter, so the two can't disagree about what a control sequence or a
// key body is.

// MARK: Clock

/// Time source and timer for the streaming collector. Injected so tests can
/// simulate pauses exactly (no real sleeps); production uses the dispatch clock.
protocol ShellStreamClock: Sendable {
    /// Monotonic seconds.
    func now() -> TimeInterval
    /// Runs `work` on `queue` after `delay` seconds.
    func schedule(after delay: TimeInterval, on queue: DispatchQueue, _ work: @escaping @Sendable () -> Void)
}

struct DispatchStreamClock: ShellStreamClock {
    func now() -> TimeInterval { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
    func schedule(after delay: TimeInterval, on queue: DispatchQueue, _ work: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

// MARK: Terminal control stripping

/// ECMA-48 control stripping over UTF-16 code units, resumable across reads
/// (a sequence split between two reads is carried as STATE, never as held
/// text, so the output before it is not delayed). Same rules as the backend
/// (`docs/shell-protocol.md` §3.2.1, Rulings 62h/62i/62j). Removes:
/// - CSI (`ESC [` … final, or 8-bit U+009B), also partial;
/// - string sequences OSC / DCS / SOS / PM / APC (`ESC ] P X ^ _`, U+009D …)
///   up to BEL or ST;
/// - charset designations and other nF escapes (`ESC ( X`, `ESC # 8`, …);
/// - every other two-unit escape `ESC x` (`ESC 7/8`, `ESC =/>`, `ESC c`, …);
/// - C0 controls except TAB, LF and CR, DEL, and C1 controls.
/// A line end (LF / CR) is never consumed by a sequence, so the stripped text
/// has exactly the raw text's line ends (line k of one is line k of the other).
///
/// Lines whose WHOLE text must become `boundMarker` are reported in
/// `markedLines` (line index = number of LF units before it; a CR overwrite
/// stays part of its line): a string
/// sequence that is unterminated (cut by CR, LF, CAN, SUB, ESC, an 8-bit
/// introducer, or the end of the text), longer than `maxStringUnits`, or
/// inside a word (a visible character right before and right after it); and a
/// CSI whose final byte is not `m`/`K` sitting inside a word.
struct TerminalControlStripper {
    static let maxCSIUnits = 64
    static let maxStringUnits = 2048
    static let boundMarker = "[control sequence removed]"

    /// One removed run, relative to the input of the last `strip` call.
    struct Removed: Equatable {
        var lo: Int
        var hi: Int
        var isCSI: Bool
        /// For a CSI: where its parameters end (intermediates + final follow).
        var paramEnd: Int
    }

    private enum State { case ground, esc, escThird, csi, string, stringEsc, dropToLineEnd }
    private var state: State = .ground
    private var count = 0
    private var third: UInt16 = 0
    private var seqStart = 0              // start of the current sequence (input index; -1 when carried)
    private var csiParamEnd = 0
    private var seqIsCSI = false
    private var lastOut: UInt16?          // the last unit output on the current line
    private var pendingWord = false       // a sequence ended right after a visible unit
    private(set) var lineIndex = 0
    private(set) var markedLines: Set<Int> = []
    /// The removed runs of the last `strip` call (only with `recordRanges`).
    private(set) var removed: [Removed] = []
    private let record: Bool

    init(recordRanges: Bool = false) { record = recordRanges }

    @inline(__always) private static func isLineEnd(_ u: UInt16) -> Bool { u == 0x0A || u == 0x0D }
    @inline(__always) static func isVisible(_ u: UInt16) -> Bool {
        !(u <= 0x20 || u == 0x7F || (u >= 0x80 && u <= 0xA0) || u == 0x2028 || u == 0x2029 || u == 0x3000)
    }

    /// Strips `input`, appending the kept units to `out`.
    mutating func strip(_ input: UnsafeBufferPointer<UInt16>, into out: inout [UInt16]) {
        removed.removeAll(keepingCapacity: true)
        if state != .ground { seqStart = -1 }          // the sequence began in an earlier read
        let n = input.count
        var i = 0
        while i < n {
            if state == .ground, !pendingWord {
                // Fast path: copy a run of plain text (no control, no line end).
                var j = i
                while j < n {
                    let u = input[j]
                    if u < 0x20 { if u != 0x09 { break } }
                    else if u == 0x7F || (u >= 0x80 && u <= 0x9F) { break }
                    j += 1
                }
                if j > i { out.append(contentsOf: input[i..<j]); lastOut = input[j - 1]; i = j }
                if i >= n { break }
            }
            step(input[i], at: i, out: &out)
            i += 1
        }
        if record, state != .ground { note(seqStart, n) }
    }

    /// Convenience over a whole array.
    mutating func strip(_ input: [UInt16]) -> [UInt16] {
        var out: [UInt16] = []
        out.reserveCapacity(input.count)
        input.withUnsafeBufferPointer { strip($0, into: &out) }
        return out
    }

    /// End of input: a partial sequence is dropped (it was never output); an
    /// unterminated string sequence marks its line.
    mutating func finish() {
        if state == .string || state == .stringEsc { markedLines.insert(lineIndex) }
        state = .ground
        count = 0
        pendingWord = false
    }

    private mutating func note(_ lo: Int, _ hi: Int) {
        guard record else { return }
        let l = max(0, lo)
        guard hi > l else { return }
        removed.append(Removed(lo: l, hi: hi, isCSI: seqIsCSI, paramEnd: max(l, min(csiParamEnd, hi))))
    }

    private mutating func emit(_ u: UInt16, _ out: inout [UInt16]) {
        out.append(u)
        if Self.isLineEnd(u) {
            if u == 0x0A { lineIndex += 1 }
            lastOut = nil
            pendingWord = false
            return
        }
        if pendingWord, Self.isVisible(u) { markedLines.insert(lineIndex) }
        pendingWord = false
        lastOut = u
    }

    private mutating func begin(_ i: Int, csi: Bool = false) {
        seqStart = i; count = 1; seqIsCSI = csi; csiParamEnd = i + 2
    }

    /// The current sequence ends (`inclusive`: unit i is part of it).
    private mutating func end(at i: Int, inclusive: Bool, wordCheck: Bool = false) {
        note(seqStart, inclusive ? i + 1 : i)
        state = .ground
        count = 0
        seqIsCSI = false
        if wordCheck, let last = lastOut, Self.isVisible(last) { pendingWord = true }
    }

    private mutating func step(_ u: UInt16, at i: Int, out: inout [UInt16]) {
        switch state {
        case .ground:
            if u == 0x1B { state = .esc; begin(i); return }
            if u == 0x9B { state = .csi; begin(i, csi: true); csiParamEnd = i + 1; return }
            if u == 0x9D || u == 0x90 || u == 0x98 || u == 0x9E || u == 0x9F { state = .string; begin(i); return }
            if u < 0x20 && u != 0x09 && u != 0x0A && u != 0x0D { seqIsCSI = false; note(i, i + 1); return }
            if u == 0x7F || (u >= 0x80 && u <= 0x9F) { seqIsCSI = false; note(i, i + 1); return }
            emit(u, &out)
        case .esc:
            switch u {
            case 0x5B: state = .csi; seqIsCSI = true; csiParamEnd = i + 1; count += 1          // [
            case 0x5D, 0x50, 0x58, 0x5E, 0x5F: state = .string; count += 1                      // ] P X ^ _
            case 0x20...0x2F: state = .escThird; third = u; count += 1                           // nF intermediate
            case 0x1B: note(seqStart, i); begin(i)                                               // ESC ESC: restart
            case 0x30...0x7E: end(at: i, inclusive: true)                                        // ESC x
            default:                                                                            // drop the ESC only
                end(at: i, inclusive: false)
                step(u, at: i, out: &out)
            }
        case .escThird:
            if u >= 0x20 && u <= 0x2F {                                                         // more intermediates
                count += 1
                if count > 16 { end(at: i, inclusive: true) }
            } else if u >= 0x30 && u <= 0x7E {
                end(at: i, inclusive: true)
            } else {
                end(at: i, inclusive: false)                                                     // partial: dropped
                step(u, at: i, out: &out)
            }
        case .csi:
            if u >= 0x30 && u <= 0x3F {
                count += 1; csiParamEnd = i + 1
                if count > Self.maxCSIUnits { end(at: i, inclusive: true) }
            } else if u >= 0x20 && u <= 0x2F {
                count += 1
                if count > Self.maxCSIUnits { end(at: i, inclusive: true) }
            } else if u >= 0x40 && u <= 0x7E {
                end(at: i, inclusive: true, wordCheck: u != 0x6D && u != 0x4B)                  // not `m` / `K`
            } else if u == 0x1B {
                note(seqStart, i); state = .esc; begin(i)
            } else if u == 0x18 || u == 0x1A {
                end(at: i, inclusive: true)
            } else {
                end(at: i, inclusive: false)                                                     // partial: keep the unit
                step(u, at: i, out: &out)
            }
        case .string:
            if u == 0x07 || u == 0x9C {
                end(at: i, inclusive: true, wordCheck: true)
            } else if u == 0x1B {
                state = .stringEsc
            } else if Self.isLineEnd(u) || u == 0x18 || u == 0x1A
                        || u == 0x9B || u == 0x9D || u == 0x90 || u == 0x98 || u == 0x9E || u == 0x9F {
                markedLines.insert(lineIndex)                                                    // unterminated
                let isControl = u == 0x18 || u == 0x1A
                end(at: i, inclusive: isControl)
                if !isControl { step(u, at: i, out: &out) }
            } else {
                count += 1
                if count > Self.maxStringUnits {                                                 // over-long
                    markedLines.insert(lineIndex)
                    note(seqStart, i + 1)
                    state = .dropToLineEnd
                }
            }
        case .stringEsc:
            if u == 0x5C {                                                                      // ESC \ (ST)
                end(at: i, inclusive: true, wordCheck: true)
            } else {
                markedLines.insert(lineIndex)                                                    // cut by ESC
                note(seqStart, i - 1)
                state = .esc; begin(i - 1)
                step(u, at: i, out: &out)
            }
        case .dropToLineEnd:
            if Self.isLineEnd(u) {
                state = .ground; count = 0
                emit(u, &out)
            } else {
                note(i, i + 1)
            }
        }
    }
}

extension TerminalControlStripper {
    /// Strips a whole text (not resumable): the kept units, the removed runs
    /// (input coordinates) and the lines to replace with `boundMarker`.
    static func stripAll(_ units: [UInt16]) -> (text: [UInt16], removed: [Removed], marked: Set<Int>) {
        var s = TerminalControlStripper(recordRanges: true)
        let out = s.strip(units)
        let removed = s.removed
        s.finish()
        return (out, removed, s.markedLines)
    }
}

// MARK: Private-key blocks (C1)

/// Drops a private-key block, line by line, from its BEGIN marker to the
/// MATCHING END marker. Everything in between is part of the block: headers
/// (`Proc-Type:`, `DEK-Info:`, `Version:`, `Comment:`), blank lines, CRLF,
/// indentation, quoting, `+`/`grep -n` prefixes. A line ends at LF or CR.
///
/// If END never comes, output resumes only after `resumeProseLines`
/// consecutive CLEARLY-PROSE lines (they are released, not dropped), after
/// `maxDroppedUnits` of dropped body, or at the end of the run. A clearly-prose
/// line contains a space, is not a `Name: value` header, holds no run of 16+
/// base64 characters, and is not a BEGIN/END line — so no key body line (with
/// or without trailing text) ever resumes output.
struct KeyBlockFilter {
    static let resumeProseLines = 2
    static let maxDroppedUnits = 65_536
    static let beginRegex = try! NSRegularExpression(pattern: "-----BEGIN ([A-Z0-9 ]*PRIVATE KEY[A-Z ]*)-----")
    static let maskName = "private_key_block"

    private(set) var active = false
    private var anyEnd = false
    private var endMarker: [UInt16] = []
    private var dropped = 0
    private var proseUnits = 0
    private var proseLines = 0
    /// Start (relative index of the current call's input) of the buffered prose lines.
    private var proseStart: Int?

    /// The label a masked line that held a BEGIN marker gets (Ruling 62i: a
    /// control sequence that swallowed a BEGIN line must not let the key body
    /// through); such a block ends at ANY private-key END line.
    static let obscuredLabel = "OBSCURED PRIVATE KEY"
    static let obscuredBegin = "-----BEGIN \(obscuredLabel)-----"

    mutating func begin(label: String) {
        active = true
        anyEnd = label == Self.obscuredLabel
        endMarker = Array("-----END \(label)-----".utf16)
        dropped = 0
        proseUnits = 0
        proseLines = 0
        proseStart = nil
    }

    struct Step {
        /// Units of the input consumed (dropped or released).
        var consumed: Int
        /// The released (shown) range, if any: buffered prose lines that let
        /// output resume. Always ends at `consumed`.
        var release: Range<Int>?
    }

    /// Consumes block content from the front of `text` (which starts inside the
    /// block). Stops when the block ends (`active` turns false) or more input
    /// is needed (`final` false). Buffered prose lines stay unconsumed until
    /// they are released or dropped, so the caller keeps them held.
    mutating func consume(_ text: ArraySlice<UInt16>, final: Bool) -> Step {
        let base = text.startIndex
        let end = text.endIndex
        var i = base
        proseStart = nil
        proseLines = 0
        proseUnits = 0
        func rel(_ x: Int) -> Int { x - base }
        while active {
            // The line [i, e) and its terminator.
            var e = i
            while e < end, text[e] != 0x0A, text[e] != 0x0D { e += 1 }
            // The END marker anywhere on this (possibly partial) line.
            if let m = anyEnd ? Self.findAnyEnd(in: text, from: i, to: e) : Self.find(endMarker, in: text, from: i, to: e) {
                active = false
                return Step(consumed: rel(m), release: nil)
            }
            if e == end {
                if final {
                    let line = text[i..<e]
                    if !line.isEmpty, Self.isProse(line) {
                        if proseStart == nil { proseStart = i }
                    } else if !line.isEmpty {
                        proseStart = nil
                    }
                    active = false
                    if let p = proseStart { return Step(consumed: rel(end), release: rel(p)..<rel(end)) }
                    return Step(consumed: rel(end), release: nil)
                }
                // Incomplete line: wait — unless it alone exceeds the drop bound.
                if dropped + (e - i) > Self.maxDroppedUnits, proseStart == nil {
                    active = false
                    return Step(consumed: rel(e), release: nil)
                }
                return Step(consumed: rel(proseStart ?? i), release: nil)
            }
            // A CR at the very end might be the first half of CRLF: wait.
            if text[e] == 0x0D, e + 1 == end, !final { return Step(consumed: rel(proseStart ?? i), release: nil) }
            let termLen = (text[e] == 0x0D && e + 1 < end && text[e + 1] == 0x0A) ? 2 : 1
            let line = text[i..<e]
            let next = e + termLen
            if Self.isProse(line) {
                if proseStart == nil { proseStart = i }
                proseLines += 1
                if proseLines >= Self.resumeProseLines {
                    active = false
                    return Step(consumed: rel(next), release: rel(proseStart!)..<rel(next))
                }
            } else {
                if let p = proseStart { dropped += i - p }
                proseStart = nil
                proseLines = 0
                dropped += next - i
                if dropped >= Self.maxDroppedUnits {
                    active = false
                    return Step(consumed: rel(next), release: nil)
                }
            }
            i = next
        }
        return Step(consumed: rel(i), release: nil)
    }

    private static func findAnyEnd(in text: ArraySlice<UInt16>, from: Int, to: Int) -> Int? {
        guard to > from else { return nil }
        let line = Array(text[from..<to])
        let ns = NSString(characters: line, length: line.count)
        guard let m = ShellRedactor.keyBlockEnd.firstMatch(in: ns as String, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        return from + m.range.location + m.range.length
    }

    private static func find(_ needle: [UInt16], in text: ArraySlice<UInt16>, from: Int, to: Int) -> Int? {
        guard !needle.isEmpty, to - from >= needle.count else { return nil }
        let first = needle[0]
        var i = from
        let last = to - needle.count
        while i <= last {
            if text[i] == first {
                var k = 1
                while k < needle.count, text[i + k] == needle[k] { k += 1 }
                if k == needle.count { return i + needle.count }
            }
            i += 1
        }
        return nil
    }

    /// A line that cannot be key material (see the type comment).
    static func isProse(_ line: ArraySlice<UInt16>) -> Bool {
        var lo = line.startIndex, hi = line.endIndex
        while lo < hi, line[lo] == 0x20 || line[lo] == 0x09 { lo += 1 }
        while hi > lo, line[hi - 1] == 0x20 || line[hi - 1] == 0x09 || line[hi - 1] == 0x0D { hi -= 1 }
        guard hi > lo else { return false }
        // A line already replaced by a mask or the control-sequence marker is
        // not prose (it may stand for a key line).
        if line[lo] == 0x5B { return false }                     // "[REDACTED:…]", "[control sequence removed]"
        var hasSpace = false
        var run = 0
        for k in lo..<hi {
            let u = line[k]
            if u == 0x20 || u == 0x09 { hasSpace = true }
            let b64 = (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || (u >= 0x30 && u <= 0x39)
                || u == 0x2B || u == 0x2F || u == 0x3D
            run = b64 ? run + 1 : 0
            if run >= 16 { return false }
        }
        guard hasSpace else { return false }
        // `Name: value` header (Proc-Type:, DEK-Info:, Version:, Comment:, …).
        var k = lo
        if k < hi, (line[k] >= 0x41 && line[k] <= 0x5A) || (line[k] >= 0x61 && line[k] <= 0x7A) {
            k += 1
            while k < hi, (line[k] >= 0x41 && line[k] <= 0x5A) || (line[k] >= 0x61 && line[k] <= 0x7A)
                    || (line[k] >= 0x30 && line[k] <= 0x39) || line[k] == 0x2D { k += 1 }
            if k < hi, line[k] == 0x3A { return false }
        }
        let s = String(decoding: line[lo..<hi], as: UTF16.self)
        if s.contains("-----BEGIN") || s.contains("-----END") { return false }
        return true
    }

    /// Whole-text use (the model text): the key-block spans of `units`, each to
    /// be replaced by one `[REDACTED:private_key_block]`.
    static func blockSpans(in units: [UInt16]) -> [Range<Int>] {
        let ns = NSString(characters: units, length: units.count)
        var spans: [Range<Int>] = []
        var pos = 0
        while pos < units.count,
              let m = beginRegex.firstMatch(in: ns as String, range: NSRange(location: pos, length: units.count - pos)) {
            let label = ns.substring(with: m.range(at: 1))
            var f = KeyBlockFilter()
            f.begin(label: label)
            let after = m.range.location + m.range.length
            let step = f.consume(units[after...], final: true)
            let consumedEnd = after + step.consumed
            let dropEnd = step.release.map { after + $0.lowerBound } ?? consumedEnd
            spans.append(m.range.location..<dropEnd)
            pos = max(consumedEnd, m.range.location + 1)
        }
        return spans
    }
}
