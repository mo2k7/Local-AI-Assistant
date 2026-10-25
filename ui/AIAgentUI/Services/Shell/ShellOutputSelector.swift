import Foundation

/// Selects already-redacted text for the bounded IPC payload. Raw fragments must
/// never be joined before redaction. LF is the sole line separator, as in Git diffs.
enum ShellOutputSelector {
    struct Selection {
        let text: String
        let hasGaps: Bool
        /// Source bytes removed, excluding bytes added by selection markers.
        let omittedBytes: Int
    }

    private static let error = try! NSRegularExpression(pattern: #"\b([a-z_]*error|failed|traceback|panic|fatal)\b"#,
                                                        options: .caseInsensitive)
    private static let warning = try! NSRegularExpression(pattern: #"\bwarning:"#, options: .caseInsensitive)
    private static let location = try! NSRegularExpression(pattern: #"^\S+:\d+(:\d+)?:"#)

    static func select(_ text: String, byteCap: Int) -> Selection {
        let cap = max(0, byteCap)
        guard text.utf8.count > cap else { return Selection(text: text, hasGaps: false, omittedBytes: 0) }
        let bytes = Array(text.utf8)
        let n = bytes.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + (bytes.last == 10 ? 0 : 1)
        var state = State(count: n, cap: cap)
        // Do not allocate a range per input line: even 32 MB of empty lines must
        // have bounded selection metadata, proportional to the output budget.
        eachLine(bytes) { i, range in
            if i < 40 || i >= n - 120 { state.selected[i] = range; state.used += range.count }
        }
        state.gaps = n > state.selected.count ? 1 : 0
        if cap < state.selected.count + state.gaps * state.markerCost {
            let end = prefixEnd(bytes, start: 0, end: bytes.count, limit: cap)
            return Selection(text: String(decoding: bytes[..<end], as: UTF8.self), hasGaps: true,
                             omittedBytes: bytes.count - end)
        }
        // Preserve bounded diagnostic/context space before clipping long head/tail
        // lines. Ordered contexts avoid source-sized selection metadata.
        let reserveLimit = max(0, cap - state.gaps * state.markerCost - state.selected.count) / 2
        var reserve = 0
        var lastContext = -1
        eachLine(bytes) { i, range in
            guard reserve < reserveLimit, range.count >= 5 else { return }
            let line = String(decoding: bytes[range], as: UTF8.self)
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            let isError = error.firstMatch(in: line, range: nsRange) != nil
            let diagnostic = isError || (warning.firstMatch(in: line, range: nsRange) == nil
                && location.firstMatch(in: line, range: nsRange) != nil)
            guard diagnostic else { return }
            let added = contextLines(bytes, index: i, range: range).filter {
                $0.0 > lastContext && state.selected[$0.0] == nil
            }
            if !added.isEmpty {
                reserve = min(reserveLimit, reserve + added.reduce(0) { $0 + $1.1.count }
                    + 2 * state.markerCost)
            }
            lastContext = min(n - 1, i + 2)
        }
        if state.used + state.gaps * state.markerCost + reserve > cap {
            let perLine = (cap - state.gaps * state.markerCost - reserve) / max(1, state.selected.count)
            state.used = 0
            for (i, range) in state.selected {
                let clipped = clip(bytes, range: range, cap: perLine)
                state.clipped[i] = clipped
                state.used += clipped.text.utf8.count
            }
        }
        for warnings in [false, true] {
            eachLine(bytes) { i, range in
                guard range.count >= 5 else { return }
                let line = String(decoding: bytes[range], as: UTF8.self)
                let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
                let isError = error.firstMatch(in: line, range: nsRange) != nil
                let isWarning = warning.firstMatch(in: line, range: nsRange) != nil
                let matches = warnings ? isWarning && !isError
                    : isError || (!isWarning && location.firstMatch(in: line, range: nsRange) != nil)
                guard matches else { return }
                let context = contextLines(bytes, index: i, range: range)
                if !state.add(context) { _ = state.add([(i, range)]) }
            }
        }
        var output = ""
        output.reserveCapacity(min(cap, bytes.count))
        var previous = -1
        var retained = 0
        for i in state.selected.keys.sorted() {
            if i > previous + 1 { output += gap(previous + 2, i) }
            let range = state.selected[i]!
            if let clipped = state.clipped[i] {
                output += clipped.text
                retained += clipped.retained
            } else {
                output += String(decoding: bytes[range], as: UTF8.self)
                retained += range.count
            }
            previous = i
        }
        if previous < n - 1 { output += gap(previous + 2, n) }
        return Selection(text: output, hasGaps: true, omittedBytes: bytes.count - retained)
    }

    private struct State {
        let count: Int
        let cap: Int
        var selected: [Int: Range<Int>] = [:]
        var clipped: [Int: (text: String, retained: Int)] = [:]
        var used = 0
        var gaps = 0
        var markerCost: Int { gap(count, count).utf8.count }

        mutating func add(_ lines: [(Int, Range<Int>)]) -> Bool {
            var added: [Int: Range<Int>] = [:]
            var cost = used
            var nextGaps = gaps
            for (i, range) in lines where selected[i] == nil && added[i] == nil {
                let left = i == 0 || selected[i - 1] != nil || added[i - 1] != nil
                let right = i == count - 1 || selected[i + 1] != nil || added[i + 1] != nil
                nextGaps += 1 - (left ? 1 : 0) - (right ? 1 : 0)
                cost += range.count
                added[i] = range
            }
            guard cost + nextGaps * markerCost <= cap else { return false }
            selected.merge(added) { old, _ in old }
            used = cost
            gaps = nextGaps
            return true
        }
    }

    private static func gap(_ first: Int, _ last: Int) -> String { "\n… [lines \(first)–\(last) omitted] …\n" }

    private static func eachLine(_ bytes: [UInt8], visit: (Int, Range<Int>) -> Void) {
        var start = 0, index = 0
        for end in bytes.indices where bytes[end] == 10 {
            visit(index, start..<(end + 1))
            start = end + 1
            index += 1
        }
        if start < bytes.count { visit(index, start..<bytes.count) }
    }

    private static func contextLines(_ bytes: [UInt8], index: Int, range: Range<Int>) -> [(Int, Range<Int>)] {
        var lines: [(Int, Range<Int>)] = [(index, range)]
        var start = range.lowerBound
        for offset in 1...2 where start > 0 {
            let end = start
            start -= 1  // skip the previous line's LF
            while start > 0 && bytes[start - 1] != 10 { start -= 1 }
            lines.insert((index - offset, start..<end), at: 0)
        }
        var end = range.upperBound
        for offset in 1...2 where end < bytes.count {
            let start = end
            while end < bytes.count && bytes[end] != 10 { end += 1 }
            if end < bytes.count { end += 1 }
            lines.append((index + offset, start..<end))
        }
        return lines
    }

    private static func prefixEnd(_ bytes: [UInt8], start: Int, end: Int, limit: Int) -> Int {
        var cut = min(end, start + max(0, limit))
        while cut > start && cut < end && bytes[cut] & 0xC0 == 0x80 { cut -= 1 }
        return cut
    }

    private static func clip(_ bytes: [UInt8], range: Range<Int>, cap: Int) -> (text: String, retained: Int) {
        if range.count <= cap { return (String(decoding: bytes[range], as: UTF8.self), range.count) }
        let markerBudget = "\n…[\(range.count) bytes omitted]…\n".utf8.count
        if cap < markerBudget {
            let newline = cap > 0 && bytes[range.upperBound - 1] == 10
            let end = prefixEnd(bytes, start: range.lowerBound, end: range.upperBound,
                                limit: cap - (newline ? 1 : 0))
            return (String(decoding: bytes[range.lowerBound..<end], as: UTF8.self) + (newline ? "\n" : ""),
                    end - range.lowerBound + (newline ? 1 : 0))
        }
        let keep = cap - markerBudget
        let headEnd = prefixEnd(bytes, start: range.lowerBound, end: range.upperBound, limit: (keep + 1) / 2)
        var tailStart = range.upperBound - keep / 2
        while tailStart < range.upperBound && bytes[tailStart] & 0xC0 == 0x80 { tailStart += 1 }
        let retained = headEnd - range.lowerBound + range.upperBound - tailStart
        return (String(decoding: bytes[range.lowerBound..<headEnd], as: UTF8.self)
                + "\n…[\(range.count - retained) bytes omitted]…\n"
                + String(decoding: bytes[tailStart..<range.upperBound], as: UTF8.self), retained)
    }
}
