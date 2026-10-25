#if os(macOS)
import Foundation

/// Collects one run's output from the PTY, confined to the shell's queue.
/// The run ends when the bash process exits (`.exited`), on a timeout / Stop,
/// or on a detected prompt — all driven by `ShellProcess` (Ruling 62a: nothing
/// the command prints is parsed).
///
/// Two outputs, deliberately independent (Ruling 62h):
/// - **Model text** (`modelOutput`): the RAW bytes (up to `modelCaptureCap`) are kept and,
///   at the end of the run, turned into text by ONE redaction pass
///   (`ShellRedactor.modelText`). Nothing the drawer did — chunking, holding,
///   timeouts — can change what the model sees.
/// - **Drawer stream** (`forward`): a best-effort, low-latency display that
///   FAILS CLOSED — when unsure it masks or holds, it never emits raw:
///   - bytes are decoded incrementally (a character split across reads is
///     carried, never mangled — C2) and control sequences stripped by a
///     resumable state machine (a split escape is state, not held text; the
///     same stripper the model text uses);
///   - text is shown within `idleFlushSeconds` of arriving, even under
///     continuous output (a deadline timer, never cancelled by new reads — I1),
///     except a trailing region that could be part of a secret:
///       · an OPEN secret — a token that starts with a secret anchor
///         (`sk-`, `eyJ`, `AKIA`, …), or a value after a key context derived
///         from `secrets.json` (`KEY=`, `password:`, `Bearer `, `user:` in a
///         URL, an open quote, the line after a mask) — is held until it
///         completes; held past `maxOpenHoldSeconds` (measured from when THIS
///         region began — I2) or past `maxHoldUnits`, it is shown as ONE
///         `[REDACTED:partial_secret]` and its continuation swallowed up to the
///         next delimiter (I5);
///       · a PREFIX that could still become one (a partial anchor `s`, `AKI`,
///         `-----BEG…`, or a key context still waiting for its value) is held
///         up to `maxOpenHoldSeconds`, then shown (it holds no secret material);
///   - each shown chunk is redacted together with the last `contextUnits` of
///     what was already shown, and only the new part's masks are applied, so a
///     key shown before its value still masks the value; a match that began in
///     already-shown text is masked from the chunk start;
///   - private-key blocks: one `[REDACTED:private_key_block]`, then every line
///     up to the matching END dropped (`KeyBlockFilter`, C1);
///   - a line whose control sequence hit the strip bound, or where a secret
///     pattern on the raw (pre-strip) line overlaps a removed sequence, is
///     masked from the point it is detected (Ruling 62i);
///   - the drawer keeps rolling; its UI retains a bounded display window.
/// - optionally detects an interactive prompt left waiting on the last line;
/// - optionally captures the raw bytes (internal commands).
final class RunCollector: @unchecked Sendable {
    enum End: Equatable {
        case exited                 // the bash process exited (the normal end)
        case timeout
        case stopped
        case prompt
        /// Back-compat spelling for the process-exit end.
        static var eof: End { .exited }
    }

    static let promptQuietSeconds: TimeInterval = 0.3
    static let captureLimit = 8 * 1_048_576
    /// The longest open secret held before it is masked whole (F9 bound).
    static let maxHoldUnits = 16_384
    /// A streaming flush runs once this much new text is waiting (batches tiny reads).
    static let flushBatchUnits = 16_384
    /// Text that can't be part of a secret is shown this soon after it arrives.
    static let idleFlushSeconds: TimeInterval = 0.12
    /// The longest a region is held before it is masked (secret) or shown (prefix).
    static let maxOpenHoldSeconds: TimeInterval = 1.0
    /// How much already-shown text a chunk is redacted with (left context).
    static let contextUnits = 1024
    /// Raw bytes of the current line kept for the 62i overlap check.
    static let rawLineLimit = 65_536
    private static let displayTailLimit = 65_536
    private static let promptPattern = try! NSRegularExpression(
        pattern: #"(?i)password[^\n]*:\s*$|\[y/n\]|\(yes/no(/\[fingerprint\])?\)\?\s*$"#)
    static let partialSecretName = "partial_secret"

    private let modelCaptureCap: Int
    private let wireCap: Int?
    private let forward: (@Sendable (String) -> Void)?
    private let capture: Bool
    private let detectPrompts: Bool
    private let queue: DispatchQueue
    private let redactor: ShellRedactor
    private let clock: ShellStreamClock
    private var completion: ((End) -> Void)?

    // Raw output (the model text's only source). Ruling 82c: the first `headLimit`
    // bytes and a rolling tail of the last `tailLimit` across the whole stream.
    private var headRaw: [UInt8] = []
    private var tailRaw: [UInt8] = []
    private let headLimit: Int
    private let tailLimit: Int
    private(set) var forwarded = 0                 // raw bytes received
    private(set) var truncated = 0                 // raw bytes in neither the head nor the tail
    private(set) var captured: [UInt8] = []
    private(set) var modelOutput = ""
    private(set) var modelOutputTruncatedBytes = 0
    private(set) var modelOutputHasGaps = false
    private(set) var modelOutputOmittedBytes = 0
    private(set) var displayTail = ""

    // Drawer pipeline (UTF-16 units, already stripped, not yet shown).
    private var pendingUTF8: [UInt8] = []
    private var stripper = TerminalControlStripper()
    private var held: [UInt16] = []
    private var heldAbs = 0                        // absolute offset of held[0] in the stripped stream
    private var heldLine = 0                       // line index of held[0] (LF and CR each end a line)
    private var ctx: [UInt16] = []                 // the last units that left `held` (raw, stripped)
    private var keyFilter = KeyBlockFilter()
    private var open: OpenRegion?
    private var prefix: (abs: Int, since: TimeInterval)?
    private var swallow: EndMode?
    private var pendingSince: TimeInterval?
    private var unflushed = 0
    private var timers: [TimeInterval] = []
    // Ruling 62i in the drawer: raw lines checked for controls overlapping a secret.
    private var rawLine: [UInt8] = []
    private var rawLineHasControl = false
    private var rawLineIndex = 0
    private var rawLineChecked = -1
    private var obscured: [Int: String] = [:]      // line index → what the line is shown as
    private var appliedLines: Set<Int> = []
    private var pendingObscure: Set<Int> = []            // lines held until complete, then decided
    private var dropFromAbs: Int?
    // Prompts.
    private var lastLine: [UInt8] = []
    private var generation = 0

    private enum EndMode: Equatable {
        case token                                 // ends at a non-token unit
        case nonWhitespace                         // ends at whitespace
        case quote(UInt16)                         // ends at the closing quote or a line end
    }

    private struct OpenRegion {
        var abs: Int                               // region start (absolute)
        var contentAbs: Int                        // where the end condition is checked from
        var end: EndMode
        var since: TimeInterval
        var scanned: Int                           // checked up to here (absolute)
    }

    init(cap: Int, modelCaptureCap: Int? = nil, wireCap: Int? = nil,
         forward: (@Sendable (String) -> Void)?, capture: Bool = false, detectPrompts: Bool,
         queue: DispatchQueue, redactor: ShellRedactor = .shared, clock: ShellStreamClock = DispatchStreamClock(),
         completion: @escaping (End) -> Void) {
        self.modelCaptureCap = max(0, modelCaptureCap ?? cap)
        self.wireCap = wireCap
        headLimit = min(65_536, self.modelCaptureCap / 4)
        tailLimit = self.modelCaptureCap - headLimit
        self.forward = forward
        self.capture = capture
        self.detectPrompts = detectPrompts
        self.queue = queue
        self.redactor = redactor
        self.clock = clock
        self.completion = completion
    }

    func ingest(_ bytes: ArraySlice<UInt8>) {
        guard completion != nil, !bytes.isEmpty else { return }
        generation += 1
        if detectPrompts {
            if let cut = bytes.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                lastLine = Array(bytes[(cut + 1)...].suffix(1024))
            } else {
                lastLine.append(contentsOf: bytes)
                if lastLine.count > 1024 { lastLine.removeFirst(lastLine.count - 1024) }
            }
        }
        // Prompt refusal is a process-lifecycle decision, independent of output
        // retention. Check even the read that crosses the cap and every later read.
        if detectPrompts { schedulePromptCheck() }
        if capture, captured.count < Self.captureLimit {
            captured.append(contentsOf: bytes.prefix(Self.captureLimit - captured.count))
        }
        keepForModel(bytes)
        // Ruling 82c: the drawer keeps rolling (no freeze at the model budget). The PTY is
        // read on this queue, so a flood is paced by how fast it is shown.
        if forward != nil { feedDisplay(bytes) }
        if unflushed >= Self.flushBatchUnits { flush(.partial) } else { armTimer() }
    }

    func finish(_ end: End) {
        guard let completion else { return }
        self.completion = nil
        flush(.end)
        if tailRaw.count > tailLimit {
            truncated += tailRaw.count - tailLimit
            tailRaw.removeFirst(tailRaw.count - tailLimit)
        }
        (modelOutput, modelOutputTruncatedBytes) = redactor.modelText(head: headRaw, tail: tailRaw,
                                                                      omittedBytes: truncated)
        modelOutputHasGaps = truncated > 0
        if let wireCap {
            let selected = ShellOutputSelector.select(modelOutput, byteCap: wireCap)
            modelOutput = selected.text
            modelOutputHasGaps = modelOutputHasGaps || selected.hasGaps
            modelOutputOmittedBytes = selected.omittedBytes
        }
        completion(end)
    }

    /// Ruling 82c: the head, then a rolling tail (trimmed in batches, amortised).
    private func keepForModel(_ bytes: ArraySlice<UInt8>) {
        forwarded += bytes.count
        var rest = bytes
        let room = headLimit - headRaw.count
        if room > 0, tailRaw.isEmpty {
            headRaw.append(contentsOf: rest.prefix(room))
            rest = rest.dropFirst(room)
        }
        guard !rest.isEmpty else { return }
        tailRaw.append(contentsOf: rest)
        if tailRaw.count > 2 * max(tailLimit, 1) {
            let drop = tailRaw.count - tailLimit
            truncated += drop
            tailRaw.removeFirst(drop)
        }
    }

    // MARK: Decoding and stripping

    private func feedDisplay(_ bytes: ArraySlice<UInt8>) {
        trackRawLines(bytes)
        pendingUTF8.append(contentsOf: bytes)
        let valid = Self.validUTF8PrefixLength(pendingUTF8)
        guard valid > 0 else { return }
        let units = Array(String(decoding: pendingUTF8[0..<valid], as: UTF8.self).utf16)
        pendingUTF8.removeFirst(valid)
        appendStripped(units)
    }

    private func appendStripped(_ units: [UInt16]) {
        let before = held.count
        units.withUnsafeBufferPointer { stripper.strip($0, into: &held) }
        // A line the stripper marked is decided when it is complete (it may
        // still turn out to hold a key BEGIN marker); until then it is held.
        for k in stripper.markedLines where obscured[k] == nil && k >= rawLineIndex { pendingObscure.insert(k) }
        unflushed += held.count - before
        if held.count > before, pendingSince == nil { pendingSince = clock.now() }
    }

    /// Ruling 62i (drawer): raw lines that carried a control sequence are
    /// checked when they complete; one that hit the strip bound or where a
    /// secret pattern overlaps a removed sequence is masked when shown.
    private func trackRawLines(_ bytes: ArraySlice<UInt8>) {
        let base = bytes.startIndex
        bytes.withUnsafeBufferPointer { buf in
            var start = 0
            var control = false
            var i = 0
            let n = buf.count
            while i < n {
                let b = buf[i]
                if b == 0x0A {
                    appendRawLine(bytes[(base + start)..<(base + i)], control: control)
                    completeRawLine()
                    start = i + 1
                    control = false
                } else if (b < 0x20 && b != 0x09 && b != 0x0D) || b == 0x7F || b == 0xC2 {
                    control = true
                }
                i += 1
            }
            appendRawLine(bytes[(base + start)..<bytes.endIndex], control: control)
        }
    }

    private func appendRawLine(_ part: ArraySlice<UInt8>, control: Bool) {
        guard !part.isEmpty else { return }
        if control { rawLineHasControl = true }
        if rawLine.count < Self.rawLineLimit { rawLine.append(contentsOf: part.prefix(Self.rawLineLimit - rawLine.count)) }
    }

    private func completeRawLine() {
        if rawLineHasControl, obscured[rawLineIndex] == nil {
            if let text = lineReplacement(rawLine) { obscured[rawLineIndex] = text }
            else if pendingObscure.contains(rawLineIndex) { obscured[rawLineIndex] = TerminalControlStripper.boundMarker }
        }
        pendingObscure.remove(rawLineIndex)
        rawLine.removeAll(keepingCapacity: true)
        rawLineHasControl = false
        rawLineChecked = -1
        rawLineIndex += 1
    }

    /// Where (in `held`) the first line still pending a whole-line decision
    /// starts; a pending line held past the hold bound is decided now.
    private func pendingLineStart() -> Int? {
        guard let k = pendingObscure.min(), k >= heldLine else { return nil }
        var a = 0, line = heldLine
        while line < k, a < held.count { if held[a] == 0x0A { line += 1 }; a += 1 }
        guard line == k else { return nil }
        if held.count - a > Self.maxHoldUnits {
            pendingObscure.remove(k)
            obscured[k] = lineReplacement(rawLine) ?? TerminalControlStripper.boundMarker
            applyObscured()
            return nil
        }
        return a
    }

    private func lineReplacement(_ bytes: [UInt8]) -> String? {
        redactor.lineReplacement(Array(String(decoding: bytes, as: UTF8.self).utf16))
    }

    // MARK: Flushing

    private enum FlushReason { case partial, timer, cap, end }

    private func flush(_ reason: FlushReason) {
        guard forward != nil else { return }
        if reason == .end {
            if !pendingUTF8.isEmpty {                            // F8: an incomplete trailing char → U+FFFD
                appendStripped(Array(String(decoding: pendingUTF8, as: UTF8.self).utf16))
                pendingUTF8 = []
            }
            stripper.finish()
            for k in stripper.markedLines where obscured[k] == nil && k >= rawLineIndex { pendingObscure.insert(k) }
            if !rawLine.isEmpty || rawLineHasControl { completeRawLine() }
        } else if rawLineHasControl, obscured[rawLineIndex] == nil, rawLine.count != rawLineChecked {
            // The current (incomplete) line, once per growth: a secret touched
            // by a removed sequence holds the line until it is complete.
            rawLineChecked = rawLine.count
            if redactor.touchedSecret(Array(String(decoding: rawLine, as: UTF8.self).utf16)) != nil {
                pendingObscure.insert(rawLineIndex)
            }
        }
        unflushed = 0
        let final = reason == .end
        while true {
            applyObscured()
            applySwallow()
            if keyFilter.active {
                let step = keyFilter.consume(held[...], final: final)
                if let release = step.release {
                    dropHeld(release.lowerBound)
                    emitChunk(release.count)
                    dropHeld(step.consumed - release.upperBound)
                } else {
                    dropHeld(step.consumed)
                }
                if keyFilter.active {
                    if reason == .cap { dropHeld(held.count) }
                    break
                }
                continue
            }
            if held.isEmpty { break }
            if let begin = findKeyBegin() {
                open = nil; prefix = nil
                emitChunk(begin.lo)
                emitRaw(redactor.mask(for: KeyBlockFilter.maskName))
                dropHeld(begin.hi - begin.lo)                   // `held` now starts at the marker
                keyFilter.begin(label: begin.label)
                continue
            }
            if final { emitChunk(held.count); break }
            let now = clock.now()
            var hold = holdStart(now: now)
            if let start = pendingLineStart(), start <= hold.at {
                hold = Hold(at: start)                          // the pending line waits (no timeout mask)
            }
            if reason == .cap {
                // Fail closed: what the cap cut may be a cut secret. A short cut
                // line (≤ 1 KB) is not shown at all; a longer one loses its last
                // token (up to `maxSecretLength`) — besides any held region.
                var cut = hold.at
                while cut > 0, held[cut - 1] != 0x0A, held[cut - 1] != 0x0D { cut -= 1 }
                if hold.at - cut > 1024 {
                    cut = hold.at
                    while cut > 0, hold.at - cut < ShellRedactor.maxSecretLength,
                          !ShellRedactor.isASCIIWhitespace(held[cut - 1]) { cut -= 1 }
                }
                emitChunk(cut)
                dropHeld(held.count)
                break
            }
            if hold.maskNow {
                emitChunk(hold.at)
                emitRaw(redactor.mask(for: Self.partialSecretName))
                swallow = hold.swallow
                dropHeld(held.count)
                open = nil
                continue
            }
            emitChunk(hold.at)
            break
        }
        pendingSince = nil                                      // everything not held is shown
        if held.isEmpty || keyFilter.active { open = nil; prefix = nil }   // nothing left to time out
        if reason == .cap || reason == .end {
            held = []
            open = nil; prefix = nil
        } else {
            armTimer()
        }
    }

    /// Drops leading units of a timed-out secret's continuation (I5).
    private func applySwallow() {
        guard let mode = swallow else { return }
        var i = 0
        while i < held.count, !Self.ends(held[i], mode) { i += 1 }
        let delimited = i < held.count
        dropHeld(i)
        if delimited { swallow = nil }
    }

    // MARK: Hold analysis

    private struct Hold {
        var at: Int                     // relative index in `held` to show up to
        var maskNow = false             // an open secret timed out: mask from `at`
        var swallow: EndMode? = nil
    }

    /// Where to stop showing (relative to `held`), given the trailing region
    /// that may still be part of a secret.
    private func holdStart(now: TimeInterval) -> Hold {
        let full = ctx + held
        // Ruling 62i: analyse with lone CRs removed (a progress overwrite inside
        // a token or a key context must not hide it); `map` takes positions back.
        var w = full
        var base = ctx.count
        var map: [Int]? = nil
        if ShellRedactor.containsUnit(0x0D, full) {
            var joined: [UInt16] = []
            var m: [Int] = []
            joined.reserveCapacity(full.count); m.reserveCapacity(full.count + 1)
            var b = 0
            for (i, u) in full.enumerated() {
                if u == 0x0D && !(i + 1 < full.count && full[i + 1] == 0x0A) { continue }
                if i < ctx.count { b += 1 }
                joined.append(u); m.append(i)
            }
            m.append(full.count)
            w = joined; base = b; map = m
        }
        let ctxCount = ctx.count
        let heldAbsNow = heldAbs
        func orig(_ j: Int) -> Int { map.map { $0[min(max(j, 0), $0.count - 1)] } ?? j }
        let toAbs: (Int) -> Int = { j in heldAbsNow + (orig(j) - ctxCount) }
        // A persisted open secret: still open, or completed by a delimiter?
        if var r = open {
            var i = max(max(r.scanned, r.contentAbs) - heldAbs + ctxCount, ctxCount)
            var closed = false
            while i < full.count { if Self.ends(full[i], r.end) { closed = true; break }; i += 1 }
            if closed { open = nil } else { r.scanned = heldAbs + held.count; open = r }
        }
        if open == nil, let found = detectOpen(w, base: base, now: now, toAbs: toAbs) { open = found }
        if let r = open {
            let at = max(0, r.abs - heldAbs)
            let timedOut = now - r.since >= Self.maxOpenHoldSeconds - 1e-6 || held.count - at >= Self.maxHoldUnits
            prefix = nil
            return timedOut ? Hold(at: at, maskNow: true, swallow: r.end) : Hold(at: at)
        }
        if let p = detectPrefix(w, base: base) {
            let abs = toAbs(p)
            if prefix?.abs != abs { prefix = (abs, now) }
            if let since = prefix?.since, now - since >= Self.maxOpenHoldSeconds - 1e-6 {
                prefix = nil
                return Hold(at: held.count)                     // a prefix holds no secret: show it
            }
            return Hold(at: max(0, orig(p) - ctxCount))
        }
        prefix = nil
        return Hold(at: held.count)
    }

    // Secret anchors (the start of every whole-match secret pattern); `boundary`
    // = the pattern requires a word boundary before it.
    private static let anchors: [(units: [UInt16], boundary: Bool, minPartial: Int)] = {
        var a: [(String, Bool, Int)] = [("aia-proxy-", true, 1), ("sk-", true, 1), ("sk_live_", true, 1), ("sk_test_", true, 1),
                                        ("rk_live_", true, 1), ("rk_test_", true, 1),
                                        ("ghp_", true, 1), ("gho_", true, 1), ("ghu_", true, 1), ("ghs_", true, 1),
                                        ("ghr_", true, 1), ("github_pat_", true, 1), ("AIza", true, 1),
                                        ("ya29.", true, 1), ("eyJ", true, 1), ("MII", true, 1),
                                        ("b3BlbnNzaC1rZXktdjE", false, 4),
                                        ("https://hooks.slack.com/services/", false, 9)]
        for p in ["AKIA", "ASIA", "ABIA", "ACCA", "AGPA", "AIDA", "AIPA", "ANPA", "ANVA", "AROA", "APKA", "ASCA"] {
            a.append((p, true, 1))
        }
        for p in ["xoxb-", "xoxa-", "xoxp-", "xoxr-", "xoxs-"] { a.append((p, true, 1)) }
        return a.map { (Array($0.0.utf16), $0.1, $0.2) }
    }()

    private static let anchorsByFirst: [[Int]] = {
        var t = [[Int]](repeating: [], count: 128)
        for (i, a) in anchors.enumerated() where a.units[0] < 128 { t[Int(a.units[0])].append(i) }
        return t
    }()

    /// The rule names whose pattern starts at one of `anchors` (kept in sync by a test).
    static let anchoredRuleNames: Set<String> = ["shell_proxy_token", "openssh_key_body", "pem_body_line", "anthropic_api_key",
        "openai_api_key", "stripe_key", "aws_access_key_id", "github_token", "google_api_key",
        "google_oauth_token", "slack_token", "slack_webhook", "jwt"]

    /// Units a secret token can be made of; a token region stays open while
    /// only these (and CR, a progress overwrite) arrive.
    @inline(__always) static func isTokenUnit(_ u: UInt16) -> Bool {
        (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || (u >= 0x30 && u <= 0x39)
            || u == 0x5F || u == 0x2D || u == 0x2E || u == 0x2F || u == 0x2B || u == 0x3D || u == 0x7E || u == 0x0D
    }

    @inline(__always) private static func isWordUnit(_ u: UInt16) -> Bool {
        (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || (u >= 0x30 && u <= 0x39) || u == 0x5F
    }

    @inline(__always) private static func ends(_ u: UInt16, _ mode: EndMode) -> Bool {
        switch mode {
        case .token: return !isTokenUnit(u)
        case .nonWhitespace: return u != 0x0D && ShellRedactor.isASCIIWhitespace(u)   // a CR overwrite doesn't end it
        case .quote(let q): return u == q || u == 0x0A || u == 0x0D
        }
    }

    @inline(__always) private static func isQuote(_ u: UInt16) -> Bool { u == 0x22 || u == 0x27 || u == 0x60 }
    @inline(__always) private static func isSeparator(_ u: UInt16) -> Bool {
        u == 0x3D || u == 0x3A || u == 0x3E || isQuote(u)
    }

    /// The earliest open secret region touching the end of `w` that starts in
    /// the not-yet-shown part (or straddles into it).
    private func detectOpen(_ w: [UInt16], base: Int, now: TimeInterval, toAbs: (Int) -> Int) -> OpenRegion? {
        let end = w.count
        guard end > base else { return nil }
        var best: OpenRegion?
        func consider(_ start: Int, _ content: Int, _ mode: EndMode) {
            let abs = toAbs(max(start, base))
            if best == nil || abs < best!.abs {
                best = OpenRegion(abs: abs, contentAbs: toAbs(content), end: mode, since: now,
                                  scanned: heldAbs + held.count)
            }
        }
        // (a) A whole-match anchor whose token runs to the end.
        var u = end
        let lowest = max(0, base - 64)
        while u > lowest, Self.isTokenUnit(w[u - 1]) { u -= 1 }
        let from = max(0, u - 40)                   // an open anchor ends at or after the run start
        if from < end {
            var a = from
            w.withUnsafeBufferPointer { wb in
                while a < end, best == nil {
                    let first = wb[a]
                    if first < 128 {
                        for idx in Self.anchorsByFirst[Int(first)] {
                            let units = Self.anchors[idx].units
                            let n = units.count
                            guard a + n <= end, a + n >= u else { continue }
                            if Self.anchors[idx].boundary, a > 0, Self.isWordUnit(wb[a - 1]) { continue }
                            var k = 1
                            while k < n, wb[a + k] == units[k] { k += 1 }
                            if k == n { consider(a, a + k, .token); break }
                        }
                    }
                    a += 1
                }
            }
        }
        // (b) A value after a key context (derived from the group rules).
        if let v = valueRegion(w, base: base) { consider(v.start, v.content, v.mode) }
        return best
    }

    private struct ValueStart { var start: Int; var content: Int; var mode: EndMode }

    /// A value (still arriving) right after a key context.
    private func valueRegion(_ w: [UInt16], base: Int) -> ValueStart? {
        let end = w.count
        var n = end
        while n > 0, w[n - 1] == 0x0D || !ShellRedactor.isASCIIWhitespace(w[n - 1]), end - n < 32_768 { n -= 1 }
        var candidates: [Int] = []
        if n < end { candidates.append(n) }
        var seps = 0
        var p = end - 1
        while p >= n, seps < 64 {
            if Self.isSeparator(w[p]) { candidates.append(p + 1); seps += 1 }
            p -= 1
        }
        if let q = openQuote(w) { candidates.append(q) }
        // Continuation (the line after a line ending in a mask): handled below.
        candidates = Array(Set(candidates)).filter { $0 >= base && $0 < end }.sorted()
        for v in candidates {
            if contextEnds(at: v, in: w) {
                let mode: EndMode = Self.isQuote(w[v]) ? .quote(w[v]) : .nonWhitespace
                return ValueStart(start: v, content: Self.isQuote(w[v]) ? v + 1 : v, mode: mode)
            }
        }
        // The line after a line that ends in a secret (the continuation rule):
        // the trailing line is a bare token run and the previous line, masked,
        // ends in a mask.
        var ls = end
        while ls > 0, w[ls - 1] != 0x0A, w[ls - 1] != 0x0D { ls -= 1 }
        if ls > 0, ls >= base, ls < end, (ls..<end).allSatisfy({ Self.isTokenUnit(w[$0]) && w[$0] != 0x0D }) {
            var ps = ls - 1
            if ps > 0, w[ps] == 0x0A, w[ps - 1] == 0x0D { ps -= 1 }
            var pl = ps
            while pl > 0, w[pl - 1] != 0x0A, w[pl - 1] != 0x0D, ps - pl < 4096 { pl -= 1 }
            if pl < ps {
                let prev = String(decoding: w[pl..<ps], as: UTF16.self)
                if redactor.mask(prev).hasSuffix("]"), redactor.mask(prev) != prev {
                    return ValueStart(start: ls, content: ls, mode: .nonWhitespace)
                }
            }
        }
        return nil
    }

    /// The position of an opening quote on the last line with no closing quote after it.
    private func openQuote(_ w: [UInt16]) -> Int? {
        var ls = w.count
        while ls > 0, w[ls - 1] != 0x0A, w[ls - 1] != 0x0D, w.count - ls < 4096 { ls -= 1 }
        var openAt: [UInt16: Int] = [:]
        for i in ls..<w.count where Self.isQuote(w[i]) {
            if openAt[w[i]] != nil { openAt[w[i]] = nil } else { openAt[w[i]] = i }
        }
        return openAt.values.min()
    }

    /// True when some group rule's context (`(?:prefix)$`) ends exactly at `v`.
    private func contextEnds(at v: Int, in w: [UInt16]) -> Bool {
        let lo = max(0, v - 256)
        let window = Array(w[lo..<v])
        let present = window.withUnsafeBufferPointer { redactor.scanner.scan($0) }
        let ns = NSString(characters: w, length: w.count)
        for rule in redactor.rules where rule.group > 0 {
            guard let ctxRegex = rule.context else { continue }
            if let spec = rule.spec, !spec.literalIDs.contains(where: { !present[$0].isEmpty }) { continue }
            let range = NSRange(location: lo, length: v - lo)
            var hit = false
            ctxRegex.enumerateMatches(in: ns as String, options: [.withTransparentBounds], range: range) { m, _, stop in
                if let m, m.range.location + m.range.length == v { hit = true; stop.pointee = true }
            }
            if hit { return true }
        }
        return false
    }

    /// A trailing prefix that could still become a secret or a key context:
    /// a partial anchor, a partial `-----BEGIN …` line, or a key context whose
    /// value hasn't started. Returns its start in `w`, if it lies (partly) in
    /// the unshown part.
    private func detectPrefix(_ w: [UInt16], base: Int) -> Int? {
        let end = w.count
        guard end > base else { return nil }
        var best: Int?
        for anchor in Self.anchors {
            let maxK = min(anchor.units.count - 1, end)
            guard maxK >= anchor.minPartial else { continue }
            var k = maxK
            while k >= anchor.minPartial {
                let a = end - k
                var ok = true
                for j in 0..<k where w[a + j] != anchor.units[j] { ok = false; break }
                if ok, !(anchor.boundary && a > 0 && Self.isWordUnit(w[a - 1])) {
                    if best == nil || a < best! { best = a }
                    break
                }
                k -= 1
            }
        }
        let tailLo = max(0, end - 80)
        let tail = NSString(characters: Array(w[tailLo..<end]), length: end - tailLo)
        if let m = Self.beginPartial.firstMatch(in: tail as String, range: NSRange(location: 0, length: tail.length)) {
            let a = tailLo + m.range.location
            if best == nil || a < best! { best = a }
        }
        // A key context at the very end, still waiting for its value.
        if end > 0, ShellRedactor.isASCIIWhitespace(w[end - 1]) || Self.isSeparator(w[end - 1]) {
            if let s = contextStart(endingAt: end, in: w), best == nil || s < best! { best = s }
        }
        return best.map { max($0, base) }
    }

    private static let beginPartial = try! NSRegularExpression(
        pattern: "(?:-{3,5}|-----(?:B|BE|BEG|BEGI|BEGIN|BEGIN [A-Z0-9 ]*-{0,4}))$")

    /// Where a group rule's context ending at `v` starts, if one does.
    private func contextStart(endingAt v: Int, in w: [UInt16]) -> Int? {
        let lo = max(0, v - 256)
        let window = Array(w[lo..<v])
        let present = window.withUnsafeBufferPointer { redactor.scanner.scan($0) }
        let ns = NSString(characters: w, length: w.count)
        var best: Int?
        for rule in redactor.rules where rule.group > 0 {
            guard let ctxRegex = rule.context else { continue }
            if let spec = rule.spec, !spec.literalIDs.contains(where: { !present[$0].isEmpty }) { continue }
            ctxRegex.enumerateMatches(in: ns as String, options: [.withTransparentBounds],
                                      range: NSRange(location: lo, length: v - lo)) { m, _, stop in
                if let m, m.range.location + m.range.length == v {
                    if best == nil || m.range.location < best! { best = m.range.location }
                    stop.pointee = true
                }
            }
        }
        return best
    }

    /// A `-----BEGIN … PRIVATE KEY…-----` marker that ends in the unshown part
    /// (also one split by a lone CR overwrite — Ruling 62i).
    private func findKeyBegin() -> (lo: Int, hi: Int, label: String)? {
        let tail = Array(ctx.suffix(80))
        let full = tail + held
        // Search with lone CRs removed; `map` takes a joined index back.
        var w: [UInt16] = full
        var map: [Int] = []
        let joined = ShellRedactor.containsUnit(0x0D, full)
        if joined {
            w = []
            w.reserveCapacity(full.count); map.reserveCapacity(full.count + 1)
            for (i, u) in full.enumerated() where !(u == 0x0D && !(i + 1 < full.count && full[i + 1] == 0x0A)) {
                w.append(u); map.append(i)
            }
            map.append(full.count)
        }
        let ns = NSString(characters: w, length: w.count)
        var pos = 0
        while pos < w.count,
              let m = KeyBlockFilter.beginRegex.firstMatch(in: ns as String, range: NSRange(location: pos, length: w.count - pos)) {
            let lo = joined ? map[m.range.location] : m.range.location
            let hi = joined ? map[m.range.location + m.range.length - 1] + 1 : m.range.location + m.range.length
            if hi > tail.count {
                let label = ns.substring(with: m.range(at: 1))
                return (max(0, lo - tail.count), hi - tail.count, label)
            }
            pos = m.range.location + m.range.length
        }
        return nil
    }

    // MARK: Showing

    /// Removes `n` units from the front of `held` without showing them.
    private func dropHeld(_ n: Int) {
        guard n > 0 else { return }
        let k = min(n, held.count)
        heldLine += Self.lineEnds(held, k)
        heldAbs += k
        // The left context is the RAW text that left `held` (shown or dropped),
        // so a key shown (or masked) earlier still anchors the value after it.
        ctx.append(contentsOf: held[0..<k])
        if ctx.count > Self.contextUnits {
            ctx.removeFirst(ctx.count - Self.contextUnits)
            if let f = ctx.first, f >= 0xDC00, f <= 0xDFFF { ctx.removeFirst() }   // never start mid-pair
        }
        held.removeFirst(k)
    }

    /// Shows the first `n` held units: obscured lines (62i) masked, the rest
    /// redacted with the already-shown context; then drops them from `held`.
    /// Line ends (LF / CR) in the first `n` units (no generic iteration in debug builds).
    private static func lineEnds(_ units: [UInt16], _ n: Int) -> Int {
        units.withUnsafeBufferPointer { buf in
            var c = 0, i = 0
            while i < n { if buf[i] == 0x0A { c += 1 }; i += 1 }
            return c
        }
    }

    private func emitChunk(_ n: Int) {
        guard n > 0 else { return }
        let chunk = Array(held[0..<n])
        let shown = redactChunk(chunk)                      // with the context before it
        dropHeld(n)
        emitUnits(shown)
    }

    /// Ruling 62i/62j (drawer): rewrites the not-yet-shown part of every line
    /// that must be masked whole — its content becomes the replacement once,
    /// and the rest of that line is dropped as it arrives. Runs before any
    /// other analysis, so a synthetic BEGIN marker starts a key block here too.
    private func applyObscured() {
        var changed = false
        // The applied line is still arriving: drop its new units up to the LF.
        if let from = dropFromAbs {
            let a = max(0, from - heldAbs)
            if a < held.count {
                var e = a
                while e < held.count, held[e] != 0x0A { e += 1 }
                if e > a { held.removeSubrange(a..<e); changed = true }
                if a < held.count { dropFromAbs = nil }            // reached the line's LF
            }
        }
        let pending = obscured.keys.filter { !appliedLines.contains($0) }
        if !pending.isEmpty {
            let last = heldLine + Self.lineEnds(held, held.count)
            for line in pending.sorted() {
                guard line <= last else { continue }               // not in held yet
                appliedLines.insert(line)
                guard line >= heldLine, let text = obscured[line] else { continue }
                // The range of `line` in held.
                var a = 0, k = heldLine
                while k < line, a < held.count { if held[a] == 0x0A { k += 1 }; a += 1 }
                var b = a
                while b < held.count, held[b] != 0x0A { b += 1 }
                let units = Array(text.utf16)
                held.replaceSubrange(a..<b, with: units)
                changed = true
                if a + units.count == held.count { dropFromAbs = heldAbs + held.count }   // still arriving
            }
        }
        if changed { open = nil; prefix = nil; swallow = nil }  // positions changed: re-detect; the
                                                                // replaced line is not a continuation
    }

    /// Redacts `chunk` together with the shown context; returns the chunk with
    /// the masks that fall in it (a match that began in shown text is masked
    /// from the chunk start).
    private func redactChunk(_ chunk: [UInt16]) -> [UInt16] {
        let s = ctx + chunk
        let base = ctx.count
        let spans = redactor.viewSpans(s).compactMap { sp -> ShellRedactor.Span? in
            guard sp.hi > base else { return nil }
            return ShellRedactor.Span(lo: max(sp.lo, base) - base, hi: sp.hi - base, name: sp.name)
        }
        return spans.isEmpty ? chunk : redactor.apply(spans, to: chunk[...])
    }

    private func emitRaw(_ text: String) { emitUnits(Array(text.utf16)) }

    private func emitUnits(_ units: [UInt16]) {
        guard !units.isEmpty else { return }
        let shown = String(decoding: units, as: UTF16.self)
        displayTail += shown
        if displayTail.utf8.count > Self.displayTailLimit {
            displayTail = String(displayTail.suffix(Self.displayTailLimit / 2))
        }
        forward?(shown)
    }

    // MARK: Timers

    /// Arms the next deadline: new text is shown `idleFlushSeconds` after it
    /// arrived (regardless of later reads — I1); a held region is resolved
    /// `maxOpenHoldSeconds` after it began.
    private func armTimer() {
        guard completion != nil, forward != nil else { return }
        var deadline: TimeInterval?
        if let p = pendingSince { deadline = p + Self.idleFlushSeconds }
        if let r = open { deadline = min(deadline ?? .infinity, r.since + Self.maxOpenHoldSeconds) }
        if let p = prefix { deadline = min(deadline ?? .infinity, p.since + Self.maxOpenHoldSeconds) }
        if !held.isEmpty, open == nil, prefix == nil, !keyFilter.active, pendingSince == nil {
            deadline = min(deadline ?? .infinity, clock.now() + Self.idleFlushSeconds)
        }
        guard let wanted = deadline else { return }
        let d = max(wanted, clock.now() + 0.001)                // a past deadline fires now, never in a loop
        if timers.contains(where: { $0 <= d + 1e-9 }) { return }
        timers.append(d)
        clock.schedule(after: max(0, d - clock.now()), on: queue) { [weak self] in
            guard let self else { return }
            self.timers.removeAll { $0 == d }
            guard self.completion != nil else { return }
            self.flush(.timer)
        }
    }

    // MARK: UTF-8

    /// The length of the longest prefix of `bytes` that does not end inside a
    /// multi-byte sequence (C2: never negative; a complete trailing character
    /// is kept; stray continuation bytes are left for the decoder's U+FFFD).
    static func validUTF8PrefixLength(_ bytes: [UInt8]) -> Int {
        let n = bytes.count
        var i = n
        var back = 0
        while i > 0, back < 4 {
            let b = bytes[i - 1]
            if b & 0xC0 == 0x80 { back += 1; i -= 1; continue }      // continuation byte
            if b & 0x80 == 0 || b >= 0xF8 { return n }                // ASCII / invalid lead: complete
            let need = b >= 0xF0 ? 4 : (b >= 0xE0 ? 3 : (b >= 0xC0 ? 2 : 1))
            return back + 1 >= need ? n : i - 1
        }
        return n
    }

    // MARK: Prompts

    private func schedulePromptCheck() {
        guard isPrompt() else { return }
        let seen = generation
        queue.asyncAfter(deadline: .now() + Self.promptQuietSeconds) { [weak self] in
            guard let self, self.completion != nil, self.generation == seen, self.isPrompt() else { return }
            self.finish(.prompt)
        }
    }

    /// The unterminated last line looks like a password or confirmation prompt.
    private func isPrompt() -> Bool {
        guard !lastLine.isEmpty else { return false }
        let text = String(decoding: lastLine, as: UTF8.self)
        return Self.promptPattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
#endif
