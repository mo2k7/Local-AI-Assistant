import Foundation

/// Masks known secret patterns in shell output, using the shared
/// `secrets.json` (the Python backend's `redact.py` uses the same file). The
/// file is a top-level array of `{name, regex, examples, [group]}`; each match
/// (or only capture `group` when given) is replaced with `[REDACTED:<name>]`,
/// patterns applied in file order, each over the text the earlier ones left.
/// Loading is fail-loud: a missing or malformed file is a fatal error, because
/// silently skipping redaction would leak secrets.
///
/// Fix round 5:
/// - The engine finds the literal every match of a known pattern must contain
///   (one pass over the text) and runs the pattern only where a match could
///   start, instead of scanning the whole text once per pattern. The literal
///   specs are pinned to the exact pattern source: a pattern that changes in
///   `secrets.json` loses its spec and is simply run over the whole text again
///   (slower, never weaker). Results are identical to whole-text matching.
/// - Masks are computed as SPANS in the input's coordinates, so callers can
///   match on a view of the text (Ruling 62i: lone `\r` as `\n`) and mask the
///   original, or mask only the part of a chunk not yet shown (the drawer).
/// - `modelText` builds the model's text from the raw output (Rulings 62h, 62i).
struct ShellRedactor: @unchecked Sendable {      // NSRegularExpression is immutable and thread-safe
    struct Rule {
        let name: String
        let regex: NSRegularExpression
        let group: Int
        /// A pattern that can match across many lines (`[\s\S]*`) — the
        /// private-key blocks (the collector handles those incrementally).
        let isUnbounded: Bool
        let source: String
        /// Where a match can start: the literal(s) it must contain (indices into
        /// the scanner) and how far before the literal the match may begin.
        let spec: Spec?
        /// For a group rule: the pattern up to the group, anchored at the end
        /// (`(?:prefix)$`) — the "context" a secret value follows. The drawer
        /// uses it to hold a value that is still arriving.
        let context: NSRegularExpression?
    }

    struct Spec {
        let literalIDs: [Int]
        let maxBack: Int
        /// Matches lie inside the non-whitespace token around the literal
        /// (`url_credentials`): search that token instead of anchoring.
        let tokenRange: Bool
    }

    struct Sample: Sendable, Equatable {
        let text: String
        let secret: String
    }

    /// One masked span, in the coordinates of the text the spans were computed on.
    struct Span: Equatable {
        var lo: Int
        var hi: Int
        var name: String
    }

    static let maxSecretLength = 512

    let rules: [Rule]
    /// The `examples` from the file, used by the redaction round-trip test.
    let samples: [Sample]
    let scanner: LiteralScanner
    /// Some rule has no literal spec (its source changed): never skip a line on the literal gate.
    let hasUnscannedRule: Bool

    enum LoadError: Error, CustomStringConvertible {
        case missing
        case malformed(String)
        var description: String {
            switch self {
            case .missing: return "shell secret patterns resource (secrets.json) is missing"
            case .malformed(let why): return "shell secret patterns are malformed: \(why)"
            }
        }
    }

    /// The process-wide redactor. Fail-loud: a bad resource traps at first use
    /// rather than letting output through unredacted.
    static let shared: ShellRedactor = {
        do { return try load(from: bundledPatternsURL) }
        catch { fatalError("ShellRedactor: \(error)") }
    }()

    static var bundledPatternsURL: URL? {
        #if SWIFT_PACKAGE
        Bundle.module.url(forResource: "secrets", withExtension: "json")
        #else
        Bundle.main.url(forResource: "secrets", withExtension: "json")
        #endif
    }

    static func load(from url: URL?) throws -> ShellRedactor {
        guard let url, let data = try? Data(contentsOf: url) else { throw LoadError.missing }
        return try parse(data)
    }

    // MARK: Literal specs (pinned to the exact pattern source)

    /// For each known pattern (keyed by name AND exact source): the literals
    /// every match contains, whether they are case-insensitive, how many
    /// characters before the literal a match may start, and whether to search
    /// the literal's token instead. A source that differs gets no spec.
    private static let knownSpecs: [String: (source: String, literals: [String], ci: Bool, back: Int, token: Bool)] = [
        "private_key_block": (#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----"#,
                              ["-----BEGIN "], false, 0, false),
        "private_key_unterminated": (#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----[\s\S]*"#, ["-----BEGIN "], false, 0, false),
        "openssh_key_body": (#"b3BlbnNzaC1rZXktdjE[A-Za-z0-9+/=]*"#, ["b3BlbnNzaC1rZXktdjE"], false, 0, false),
        "pem_body_line": (#"\bMII[A-Za-z0-9+/]{60,}={0,2}"#, ["MII"], false, 0, false),
        "anthropic_api_key": (#"\bsk-ant-[A-Za-z0-9_\-]{20,}"#, ["sk-ant-"], false, 0, false),
        "openai_api_key": (#"\bsk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_\-]{20,}"#, ["sk-"], false, 0, false),
        "stripe_key": (#"\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"#,
                       ["sk_live_", "sk_test_", "rk_live_", "rk_test_"], false, 0, false),
        "aws_access_key_id": (#"\b(?:AKIA|ASIA|ABIA|ACCA|AGPA|AIDA|AIPA|ANPA|ANVA|AROA|APKA|ASCA)[A-Z0-9]{16}\b"#,
                              ["AKIA", "ASIA", "ABIA", "ACCA", "AGPA", "AIDA", "AIPA", "ANPA", "ANVA", "AROA", "APKA", "ASCA"],
                              false, 0, false),
        "aws_secret_access_key": (#"(?i)aws_?secret_?access_?key[\"']?\s*[:=]\s*[\"']?([A-Za-z0-9/+=]{40})"#,
                                  ["aws"], true, 0, false),
        "github_token": (#"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36,}|\bgithub_pat_[A-Za-z0-9_]{22,}"#,
                         ["ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_"], false, 0, false),
        "google_api_key": (#"\bAIza[0-9A-Za-z_\-]{35}"#, ["AIza"], false, 0, false),
        "google_oauth_token": (#"\bya29\.[0-9A-Za-z_\-]{20,}"#, ["ya29."], false, 0, false),
        "slack_token": (#"\bxox[baprs]-[A-Za-z0-9\-]{10,}"#, ["xoxb-", "xoxa-", "xoxp-", "xoxr-", "xoxs-"], false, 0, false),
        "slack_webhook": (#"https://hooks\.slack\.com/services/[A-Za-z0-9/_\-]+"#,
                          ["https://hooks.slack.com/services/"], false, 0, false),
        "jwt": (#"\beyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#, ["eyJ"], false, 0, false),
        "bearer_token": (#"(?i)\bbearer\s+([A-Za-z0-9\-._~+/]{8,}=*)"#, ["bearer"], true, 0, false),
        "basic_auth_header": (#"(?i)\bauthorization:\s*basic\s+([A-Za-z0-9+/]{8,}=*)"#, ["authorization:"], true, 0, false),
        "url_credentials": (#"\b[A-Za-z][A-Za-z0-9+.\-]*://[^\s:/@]+:([^\s:/@]+)@"#, ["://"], false, 0, true),
        "authorization_token": (#"(?i)\bauthorization:\s*token\s+([A-Za-z0-9\-._~+/]{8,}=*)"#,
                                ["authorization:"], true, 0, false),
        "generic_secret_assignment": (#"(?i)(?:(?:api[_\-]?key|apikey|access[_\-]?key|private[_\-]?key|client[_\-]?secret|secret|token|passwd|password|credentials?)[A-Za-z0-9_\-]*|(?:\b|[_\-.])(?:pass|auth)(?:\b|[_\-.][A-Za-z0-9_\-]*)|[_\-.]pwd(?:\b|[_\-.][A-Za-z0-9_\-]*))[\"']?\s*(?:=>|[:=])\s*(\"[^\"\n\[][^\"\n]{3,}\"|'[^'\n\[][^'\n]{3,}'|`[^`\n\[][^`\n]{3,}`|[^\s\"'`,;&\[\]]{6,})"#,
                                      ["key", "secret", "token", "pass", "auth", "pwd", "credential"], true, 8, false),
        "redacted_continuation": (#"(?m)\[REDACTED:[a-z0-9_]+\]\r?\n([A-Za-z0-9+/=_\-]{16,})$"#,
                                  ["[REDACTED:"], false, 0, false),
    ]

    static func parse(_ data: Data) throws -> ShellRedactor {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], !array.isEmpty else {
            throw LoadError.malformed("not a non-empty array of objects")
        }
        var builder = LiteralScanner.Builder()
        var rules: [Rule] = []
        var samples: [Sample] = []
        for entry in array {
            guard let name = entry["name"] as? String, let source = entry["regex"] as? String else {
                throw LoadError.malformed("entry missing name/regex: \(entry)")
            }
            guard let regex = try? NSRegularExpression(pattern: source) else {
                throw LoadError.malformed("bad regex for \(name): \(source)")
            }
            let group = (entry["group"] as? Int) ?? 0
            guard group >= 0, group <= regex.numberOfCaptureGroups else {
                throw LoadError.malformed("group \(group) out of range for \(name)")
            }
            var spec: Spec?
            if let known = knownSpecs[name], known.source == source {
                spec = Spec(literalIDs: known.literals.map { builder.add($0, caseInsensitive: known.ci) },
                            maxBack: known.back, tokenRange: known.token)
            }
            rules.append(Rule(name: name, regex: regex, group: group, isUnbounded: source.contains(#"[\s\S]"#),
                              source: source, spec: spec,
                              context: group > 0 ? contextRegex(source: source, group: group) : nil))
            for example in (entry["examples"] as? [String]) ?? [] {
                let ns = example as NSString
                if let m = regex.firstMatch(in: example, range: NSRange(location: 0, length: ns.length)) {
                    let r = m.range(at: min(group, m.numberOfRanges - 1))
                    if r.location != NSNotFound, r.length > 0 {
                        samples.append(Sample(text: example, secret: ns.substring(with: r)))
                    }
                }
            }
        }
        return ShellRedactor(rules: rules, samples: samples, scanner: builder.build(),
                             hasUnscannedRule: rules.contains { $0.spec == nil })
    }

    /// `(?:<the pattern up to its capture group>)$`, or nil if it can't be derived.
    static func contextRegex(source: String, group: Int) -> NSRegularExpression? {
        let chars = Array(source.unicodeScalars)
        var i = 0, inClass = false, seen = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\" { i += 2; continue }
            if inClass {
                if c == "]" { inClass = false }
            } else if c == "[" {
                inClass = true
                if i + 1 < chars.count, chars[i + 1] == "]" { i += 1 }        // `[]…]`
            } else if c == "(", !(i + 1 < chars.count && chars[i + 1] == "?") {
                seen += 1
                if seen == group {
                    var prefix = String(String.UnicodeScalarView(chars[0..<i]))
                    // Keep a leading inline-flag group (`(?i)`, `(?m)`) outside the wrapper.
                    var flags = ""
                    if prefix.hasPrefix("(?"), let close = prefix.firstIndex(of: ")"),
                       prefix[prefix.index(prefix.startIndex, offsetBy: 2)..<close].allSatisfy({ $0.isLetter }) {
                        flags = String(prefix[...close])
                        prefix = String(prefix[prefix.index(after: close)...])
                    }
                    return try? NSRegularExpression(pattern: flags + "(?:" + prefix + ")$")
                }
            }
            i += 1
        }
        return nil
    }

    static let tag = "REDACTED"

    func mask(for name: String) -> String { "[\(Self.tag):\(name)]" }

    static func maskLength(_ name: String) -> Int { 11 + name.utf16.count }     // "[REDACTED:" + name + "]"

    /// The private-key block markers (handled incrementally by the collector).
    static let keyBlockBegin = KeyBlockFilter.beginRegex
    static let keyBlockEnd = try! NSRegularExpression(pattern: "-----END [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----")

    // MARK: Public text API

    /// Strips terminal control sequences only (no masking).
    func stripAnsi(_ text: String) -> String {
        String(decoding: TerminalControlStripper.stripAll(Array(text.utf16)).text, as: UTF16.self)
    }

    /// The model-text pipeline for one complete text: control stripping, the matching views
    /// and the line rules of `modelText`, so no caller can get a weaker pass by accident.
    func redact(_ text: String) -> String {
        modelText(raw: Array(text.utf8), truncatedBytes: 0).text
    }

    /// Masks every known secret (no control stripping).
    func mask(_ text: String) -> String {
        let units = Array(text.utf16)
        let spans = self.spans(in: units)
        return spans.isEmpty ? text : String(decoding: apply(spans, to: units[...]), as: UTF16.self)
    }

    /// `units` with each span replaced by its mask.
    func apply(_ spans: [Span], to units: ArraySlice<UInt16>) -> [UInt16] {
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var pos = units.startIndex
        for s in spans {
            let lo = units.startIndex + s.lo, hi = units.startIndex + s.hi
            if lo > pos { out.append(contentsOf: units[pos..<lo]) }
            out.append(contentsOf: mask(for: s.name).utf16)
            pos = max(pos, hi)
        }
        if pos < units.endIndex { out.append(contentsOf: units[pos...]) }
        return out
    }

    // MARK: Spans (sequential semantics, original coordinates)

    /// The masked spans of `units`: every rule in file order, each over the text
    /// the earlier rules left (a later rule sees earlier masks, as the
    /// continuation rule needs), reported in `units`' coordinates. A later mask
    /// that overlaps earlier ones absorbs them. `initial` spans (key blocks) are
    /// applied first.
    func spans(in units: [UInt16], initial: [Span] = []) -> [Span] {
        var edits = Self.merge([], initial)
        var work = edits.isEmpty ? units : apply(edits, to: units[...])
        var workPos = workPositions(edits)
        var occurrences: [[Int]]? = nil
        var ns = NSString(characters: work, length: work.count)
        for rule in rules {
            let groups = work.withUnsafeBufferPointer { buf -> [NSRange] in
                if rule.spec != nil, occurrences == nil { occurrences = scanner.scan(buf) }
                return matchObjects(of: rule, in: ns, units: buf, occurrences: occurrences)
                    .map { $0.range(at: rule.group) }
            }.filter { $0.location != NSNotFound && $0.length > 0 }
            guard !groups.isEmpty else { continue }
            var mapped: [Span] = []
            for r in groups {
                let lo = mapStart(r.location, edits: edits, workPos: workPos)
                let hi = mapEnd(r.location + r.length, edits: edits, workPos: workPos)
                if hi > lo { mapped.append(Span(lo: lo, hi: hi, name: rule.name)) }
            }
            let (oldEdits, oldWorkPos) = (edits, workPos)
            edits = Self.merge(edits, mapped)
            work = apply(edits, to: units[...])
            workPos = workPositions(edits)
            ns = NSString(characters: work, length: work.count)
            // Carry the literal occurrences over instead of rescanning: shift
            // the ones outside every mask, then scan only around each mask.
            if let old = occurrences {
                occurrences = remap(old, oldEdits: oldEdits, oldWorkPos: oldWorkPos, newEdits: edits,
                                    newWorkPos: workPos, newWork: work)
            }
        }
        return edits
    }

    private func remap(_ old: [[Int]], oldEdits: [Span], oldWorkPos: [Int], newEdits: [Span], newWorkPos: [Int],
                       newWork: [UInt16]) -> [[Int]] {
        func insideMask(_ w: Int, _ edits: [Span], _ pos: [Int]) -> Int? {
            var k = -1, lo = 0, hi = pos.count - 1
            while lo <= hi { let mid = (lo + hi) / 2; if pos[mid] <= w { k = mid; lo = mid + 1 } else { hi = mid - 1 } }
            guard k >= 0 else { return nil }
            return w < pos[k] + Self.maskLength(edits[k].name) ? k : nil
        }
        func origToWork(_ o: Int) -> Int? {
            var k = -1, lo = 0, hi = newEdits.count - 1
            while lo <= hi { let mid = (lo + hi) / 2; if newEdits[mid].lo <= o { k = mid; lo = mid + 1 } else { hi = mid - 1 } }
            guard k >= 0 else { return o }
            if o < newEdits[k].hi { return nil }                              // replaced by a mask
            return newWorkPos[k] + Self.maskLength(newEdits[k].name) + (o - newEdits[k].hi)
        }
        var out = [[Int]](repeating: [], count: old.count)
        for (id, list) in old.enumerated() {
            out[id].reserveCapacity(list.count)
            for p in list {
                if insideMask(p, oldEdits, oldWorkPos) != nil { continue }
                let o = mapStart(p, edits: oldEdits, workPos: oldWorkPos)
                if let np = origToWork(o) { out[id].append(np) }
            }
        }
        // Literals in and around every mask (windows merged), found afresh.
        var windows: [Range<Int>] = []
        for (k, e) in newEdits.enumerated() {
            let lo = max(0, newWorkPos[k] - 48), hi = min(newWork.count, newWorkPos[k] + Self.maskLength(e.name) + 48)
            if let last = windows.last, last.upperBound >= lo { windows[windows.count - 1] = last.lowerBound..<max(hi, last.upperBound) }
            else { windows.append(lo..<hi) }
        }
        var extra = [[Int]](repeating: [], count: old.count)
        newWork.withUnsafeBufferPointer { buf in
            for wnd in windows {
                let found = scanner.scan(UnsafeBufferPointer(rebasing: buf[wnd]))
                for (id, list) in found.enumerated() { extra[id] += list.map { $0 + wnd.lowerBound } }
            }
        }
        for id in 0..<out.count where !extra[id].isEmpty {
            out[id] = Array(Set(out[id] + extra[id])).sorted()
        }
        return out
    }

    private func matchObjects(of rule: Rule, in ns: NSString, units: UnsafeBufferPointer<UInt16>,
                              occurrences: [[Int]]?) -> [NSTextCheckingResult] {
        let str = ns as String
        let len = ns.length
        guard let spec = rule.spec, let occurrences else {
            return rule.regex.matches(in: str, range: NSRange(location: 0, length: len))
        }
        if spec.tokenRange {
            // The match is inside the non-whitespace token holding the literal,
            // starting in the scheme run before it.
            var ranges: [Range<Int>] = []
            for id in spec.literalIDs {
                for p in occurrences[id] {
                    var s = p
                    while s > 0, Self.isSchemeUnit(units[s - 1]) { s -= 1 }
                    var e = p
                    while e < len, !Self.isASCIIWhitespace(units[e]) { e += 1 }
                    if let last = ranges.last, last.upperBound >= s {
                        ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, e)
                    } else {
                        ranges.append(s..<e)
                    }
                }
            }
            return ranges.flatMap { r in
                rule.regex.matches(in: str, options: [.withTransparentBounds],
                                   range: NSRange(location: r.lowerBound, length: r.count))
            }
        }
        // Candidate starts: every literal occurrence, up to maxBack before it.
        var starts: [Int] = []
        for id in spec.literalIDs {
            for p in occurrences[id] {
                for k in 0...spec.maxBack where p - k >= 0 { starts.append(p - k) }
            }
        }
        guard !starts.isEmpty else { return [] }
        starts.sort()
        var out: [NSTextCheckingResult] = []
        var lastEnd = 0
        var prev = -1
        for s in starts where s != prev {
            prev = s
            if s < lastEnd { continue }
            guard let m = rule.regex.firstMatch(in: str, options: [.anchored, .withTransparentBounds, .withoutAnchoringBounds],
                                                range: NSRange(location: s, length: len - s)),
                  m.range.length > 0 else { continue }
            out.append(m)
            lastEnd = m.range.location + m.range.length
        }
        return out
    }

    @inline(__always) static func isASCIIWhitespace(_ u: UInt16) -> Bool {
        u == 0x20 || (u >= 0x09 && u <= 0x0D)
    }

    @inline(__always) private static func isSchemeUnit(_ u: UInt16) -> Bool {
        (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || (u >= 0x30 && u <= 0x39) || u == 0x2B || u == 0x2E || u == 0x2D
    }

    // MARK: Span bookkeeping

    /// Merges `new` spans into the sorted, disjoint `edits`; a span that
    /// overlaps others absorbs them (a new span's name wins).
    static func merge(_ edits: [Span], _ new: [Span]) -> [Span] {
        guard !new.isEmpty else { return edits }
        var all = edits.map { ($0, false) } + new.map { ($0, true) }
        all.sort { $0.0.lo != $1.0.lo ? $0.0.lo < $1.0.lo : $0.0.hi > $1.0.hi }
        var out: [(Span, Bool)] = []
        for (s, isNew) in all {
            if var last = out.last, s.lo < last.0.hi {
                last.0.hi = max(last.0.hi, s.hi)
                if isNew, !last.1 { last.0.name = s.name; last.1 = true }
                out[out.count - 1] = last
            } else {
                out.append((s, isNew))
            }
        }
        return out.map(\.0)
    }

    /// Start of each span's mask in the masked ("work") text.
    private func workPositions(_ edits: [Span]) -> [Int] {
        var out: [Int] = []
        var delta = 0
        for e in edits {
            out.append(e.lo + delta)
            delta += Self.maskLength(e.name) - (e.hi - e.lo)
        }
        return out
    }

    /// A work-text start position in original coordinates (inside a mask → the span's start).
    private func mapStart(_ w: Int, edits: [Span], workPos: [Int]) -> Int {
        var k = -1, lo = 0, hi = edits.count - 1
        while lo <= hi { let mid = (lo + hi) / 2; if workPos[mid] <= w { k = mid; lo = mid + 1 } else { hi = mid - 1 } }
        guard k >= 0 else { return w }
        let maskEnd = workPos[k] + Self.maskLength(edits[k].name)
        return w < maskEnd ? edits[k].lo : edits[k].hi + (w - maskEnd)
    }

    /// A work-text end position in original coordinates (inside or at a mask's end → the span's end).
    private func mapEnd(_ w: Int, edits: [Span], workPos: [Int]) -> Int {
        var k = -1, lo = 0, hi = edits.count - 1
        while lo <= hi { let mid = (lo + hi) / 2; if workPos[mid] < w { k = mid; lo = mid + 1 } else { hi = mid - 1 } }
        guard k >= 0 else { return w }
        let maskEnd = workPos[k] + Self.maskLength(edits[k].name)
        return w <= maskEnd ? edits[k].hi : edits[k].hi + (w - maskEnd)
    }

    // MARK: Matching views (Ruling 62i)

    /// Masked spans of `units` on the matching views: view 1 = each lone CR as
    /// LF (1:1, so spans map exactly); view 2, only when there is a lone CR =
    /// lone CRs removed (a token split by a progress overwrite), mapped back.
    /// Each view: key blocks first, then the rules. Returns the union.
    func viewSpans(_ units: [UInt16]) -> [Span] {
        var view = units
        var loneCR: [Int] = []
        if Self.containsUnit(0x0D, units) {
            for i in 0..<view.count where view[i] == 0x0D && !(i + 1 < view.count && view[i + 1] == 0x0A) {
                view[i] = 0x0A
                loneCR.append(i)
            }
        }
        var result = spansWithKeys(view)
        if !loneCR.isEmpty {
            var joined: [UInt16] = []
            joined.reserveCapacity(units.count)
            var map: [Int] = []                                  // joined index → original index
            map.reserveCapacity(units.count)
            var c = 0
            for i in 0..<units.count {
                if c < loneCR.count, loneCR[c] == i { c += 1; continue }
                joined.append(units[i]); map.append(i)
            }
            let back = spansWithKeys(joined).compactMap { s -> Span? in
                guard s.hi > s.lo else { return nil }
                return Span(lo: map[s.lo], hi: map[s.hi - 1] + 1, name: s.name)
            }
            result = Self.merge(result, back)
        }
        return result
    }

    private func spansWithKeys(_ units: [UInt16]) -> [Span] {
        let keys = KeyBlockFilter.blockSpans(in: units).map {
            Span(lo: $0.lowerBound, hi: $0.upperBound, name: KeyBlockFilter.maskName)
        }
        return spans(in: units, initial: keys)
    }

    // MARK: Model text (Rulings 62h, 62i, 62j — docs/shell-protocol.md §3.2.1)

    /// The model's text for one run, from the RAW captured output, in the
    /// backend's order (§3.2.1):
    /// 1. decoded once (invalid bytes → U+FFFD); a run cut by the cap loses its
    ///    incomplete last line (it may be a cut secret; counted as not captured);
    /// 2. lines whose secret a removed control sequence touched (found on
    ///    lenient per-line views) become `[REDACTED:<pattern>]`;
    /// 3. control sequences stripped; a line with an unterminated / over-long /
    ///    in-word string sequence, or an in-word CSI other than `m`/`K`, becomes
    ///    `[control sequence removed]`; a lone `\r` stays for now;
    /// 4. private-key blocks (C1 rule) and every pattern masked on the matching
    ///    views (`viewSpans`: `\r` removed and `\r` read as a line break), the
    ///    spans applied to the text itself;
    /// 5. THEN `\r\n` / `\r` overwrites collapsed to each line's last segment;
    /// 6. THEN the truncation marker added.
    func modelText(raw: [UInt8], truncatedBytes: Int) -> (text: String, truncatedBytes: Int) {
        var truncated = truncatedBytes
        var pre = Array(String(decoding: raw, as: UTF8.self).utf16)
        if truncated > 0 {
            let cut = Self.trailingCutStart(pre)
            truncated += String(decoding: pre[cut...], as: UTF16.self).utf8.count
            pre.removeSubrange(cut...)
        }
        let stripped = TerminalControlStripper.stripAll(pre)
        var text = stripped.text
        if !stripped.removed.isEmpty || !stripped.marked.isEmpty {
            text = replaceLines(pre: pre, stripped: stripped)
        }
        let spans = viewSpans(text)
        var masked = spans.isEmpty ? text : apply(spans, to: text[...])
        masked = Self.collapseOverwrites(masked)
        var out = String(decoding: masked, as: UTF16.self)
        if truncated > 0 {
            if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }
            out += "…[\(truncated) bytes not captured]…\n"
        }
        return (out, truncated)
    }

    /// Ruling 82c (+ addendum): the model text of a head and a rolling tail with
    /// `omittedBytes` between them. Redaction always sees whole lines before anything is
    /// trimmed, and the edges are trimmed only at line breaks or whitespace, never at
    /// punctuation inside a line:
    /// - the head's partial last line (≤16 KiB) and the tail's partial first line (≤16 KiB)
    ///   are dropped whole before redaction;
    /// - a longer partial line is redacted with its part of the stream, then trimmed back to
    ///   whitespace, or by its whole 16 KiB edge window when there is none;
    /// - a private-key block whose BEGIN fell into the omitted middle is dropped through its
    ///   END line.
    /// Every dropped byte is counted in `[… N bytes omitted …]`, added after redaction.
    func modelText(head: [UInt8], tail: [UInt8], omittedBytes: Int) -> (text: String, truncatedBytes: Int) {
        guard omittedBytes > 0 else { return modelText(raw: head + tail, truncatedBytes: 0) }
        var omitted = omittedBytes
        let window = Self.edgeWindow
        // Head.
        var headText: [UInt8]
        let headLineEnd = (head.lastIndex(where: Self.isBreak) ?? -1) + 1
        if head.count - headLineEnd <= window {
            omitted += head.count - headLineEnd
            headText = Array(modelText(raw: Array(head[..<headLineEnd]), truncatedBytes: 0).text.utf8)
        } else {
            headText = Array(modelText(raw: head, truncatedBytes: 0).text.utf8)
            let lineStart = (headText.lastIndex(where: Self.isBreak) ?? -1) + 1
            let floor = max(lineStart, headText.count - window)
            let keep = headText[floor...].lastIndex(where: Self.isSpace).map { $0 + 1 } ?? floor
            omitted += headText.count - keep
            headText.removeSubrange(keep...)
        }
        // Tail.
        var tailRaw = tail
        var tailText: [UInt8]
        let firstBreak = tailRaw.firstIndex(where: Self.isBreak)
        if let firstBreak, firstBreak < window {
            omitted += firstBreak + 1
            tailRaw.removeSubrange(...firstBreak)
            omitted += Self.dropOrphanKeyBlock(&tailRaw)
            tailText = Array(modelText(raw: tailRaw, truncatedBytes: 0).text.utf8)
        } else if firstBreak == nil, tailRaw.count <= window {
            omitted += tailRaw.count
            tailText = []
        } else {
            omitted += Self.dropOrphanKeyBlock(&tailRaw)
            tailText = Array(modelText(raw: tailRaw, truncatedBytes: 0).text.utf8)
            let lineEnd = tailText.firstIndex(where: Self.isBreak) ?? tailText.count
            let ceiling = min(lineEnd, window)
            let start = tailText[..<ceiling].firstIndex(where: Self.isSpace).map { $0 + 1 } ?? ceiling
            omitted += start
            tailText.removeSubrange(..<start)
        }
        var out = String(decoding: headText, as: UTF8.self)
        if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }
        out += "[… \(omitted) bytes omitted …]\n" + String(decoding: tailText, as: UTF8.self)
        return (out, omitted)
    }

    /// The edge window of the head/tail cut (Ruling 82c addendum).
    static let edgeWindow = 16_384
    private static func isBreak(_ b: UInt8) -> Bool { b == 0x0A || b == 0x0D }
    private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 }

    /// A private-key block whose BEGIN is in the omitted middle: its body lines would carry
    /// no anchor, so everything through its END line is dropped. Returns the bytes dropped.
    static func dropOrphanKeyBlock(_ bytes: inout [UInt8]) -> Int {
        let text = String(decoding: bytes, as: UTF8.self)
        guard let end = text.range(of: #"-----END [A-Z0-9 ]*PRIVATE KEY-----"#, options: .regularExpression)
        else { return 0 }
        if let begin = text.range(of: "-----BEGIN"), begin.lowerBound < end.lowerBound { return 0 }
        let lineEnd = text[end.upperBound...].firstIndex(where: { $0 == "\n" || $0 == "\r" }).map { text.index(after: $0) }
            ?? text.endIndex
        let dropped = text[..<lineEnd].utf8.count
        bytes.removeFirst(min(dropped, bytes.count))
        return dropped
    }

    /// Where the incomplete last line of a capped output starts (that line is
    /// dropped); a pathological >16 K-unit line loses only its last token.
    static func trailingCutStart(_ units: [UInt16]) -> Int {
        var i = units.count
        while i > 0, units[i - 1] != 0x0A, units[i - 1] != 0x0D { i -= 1 }
        if units.count - i <= 16_384 { return i }
        var j = units.count
        while j > 0, !isASCIIWhitespace(units[j - 1]) { j -= 1 }
        return j
    }

    /// Steps 2 and 3: the replacement for each line that must be masked whole.
    private func replaceLines(pre: [UInt16],
                              stripped: (text: [UInt16], removed: [TerminalControlStripper.Removed], marked: Set<Int>))
        -> [UInt16] {
        let preLines = Self.lineRanges(pre)
        let outLines = Self.lineRanges(stripped.text)
        guard preLines.count == outLines.count else {
            return Array(TerminalControlStripper.boundMarker.utf16)          // can't map lines: fail closed
        }
        var replacement: [Int: String] = [:]
        var r = 0
        let removed = stripped.removed
        var k = 0
        while r < removed.count {
            // The line holding removed run r (lines are sorted, so walk forward).
            while k < preLines.count, preLines[k].upperBound < removed[r].lo { k += 1 }
            guard k < preLines.count else { break }
            let line = preLines[k]
            if replacement[k] == nil, removed[r].lo < max(line.upperBound, line.lowerBound + 1),
               let name = touchedSecret(Array(pre[line])) {
                replacement[k] = Self.keepKeyBegin(Array(pre[line]), stripped: Array(stripped.text[outLines[k]]))
                    ?? mask(for: name)
            }
            // Skip the other runs on this line.
            let lineEnd = line.upperBound
            while r < removed.count, removed[r].lo <= lineEnd { r += 1 }
            k += 1
        }
        for k in stripped.marked where replacement[k] == nil && k < outLines.count {
            replacement[k] = Self.keepKeyBegin(Array(pre[preLines[k]]), stripped: Array(stripped.text[outLines[k]]))
                ?? TerminalControlStripper.boundMarker
        }
        guard !replacement.isEmpty else { return stripped.text }
        var out: [UInt16] = []
        out.reserveCapacity(stripped.text.count)
        var pos = 0
        for (k, line) in outLines.enumerated() {
            guard let text = replacement[k] else { continue }
            out.append(contentsOf: stripped.text[pos..<line.lowerBound])
            out.append(contentsOf: text.utf16)
            pos = line.upperBound
        }
        out.append(contentsOf: stripped.text[pos...])
        return out
    }

    /// The drawer's per-line check (same rules as the model text): what one raw
    /// line must be shown as instead, or nil.
    func lineReplacement(_ preLine: [UInt16]) -> String? {
        let s = TerminalControlStripper.stripAll(preLine)
        if !s.removed.isEmpty, let name = touchedSecret(preLine, removed: s.removed) {
            return Self.keepKeyBegin(preLine, stripped: s.text) ?? mask(for: name)
        }
        if !s.marked.isEmpty { return Self.keepKeyBegin(preLine, stripped: s.text) ?? TerminalControlStripper.boundMarker }
        return nil
    }

    /// A line masked whole that held a private-key BEGIN marker (in the raw or
    /// the stripped text) becomes a synthetic BEGIN marker instead, so the key
    /// body after it is still dropped (fail closed); nil otherwise.
    static func keepKeyBegin(_ preLine: [UInt16], stripped: [UInt16]) -> String? {
        let raw = String(decoding: preLine, as: UTF16.self), text = String(decoding: stripped, as: UTF16.self)
        // Loose on purpose: a sequence may have split the dashes or the label.
        let hit = [raw, text].contains { $0.contains("-BEGIN") || $0.contains("PRIVATE KEY") || $0.contains("BEGIN ") }
        return hit ? KeyBlockFilter.obscuredBegin : nil
    }

    /// Step 2 (§3.2.1 step 1): run the patterns on lenient views of one line
    /// that holds a removed sequence — the sequence dropped but its final unit
    /// kept when it is a letter; and, for a sequence right after a visible
    /// character, all but its ESC, all but its first two units, or what follows
    /// a CSI's parameters. A secret whose masked part holds a unit kept from a
    /// sequence, or has a dropped sequence inside it, names the pattern.
    /// Only lines with a literal anchor candidate are checked (colour output
    /// with no secret-like literal costs one scan).
    func touchedSecret(_ line: [UInt16], removed known: [TerminalControlStripper.Removed]? = nil) -> String? {
        let gate = line.withUnsafeBufferPointer { scanner.scan($0) }
        guard gate.contains(where: { !$0.isEmpty }) || hasUnscannedRule else { return nil }
        // A complete colour / erase CSI with parameters (`ESC [ 1;32 m`, `ESC [ 0 K`)
        // ends in its own final byte, so it can't have taken a token's
        // character: leave it out (ordinary colour output stays fast). It is
        // still stripped, and a secret it splits is masked by the normal pass.
        let removed = (known ?? TerminalControlStripper.stripAll(line).removed).filter { r in
            guard r.isCSI, r.hi - r.lo >= 4, r.paramEnd > r.lo + 2 else { return true }
            let final = line[r.hi - 1]
            let paramsOnly = (r.lo + 2..<r.hi - 1).allSatisfy { (0x30...0x3B).contains(line[$0]) }
            return !(paramsOnly && (final == 0x6D || final == 0x4B))
        }
        guard !removed.isEmpty else { return nil }
        // Runs that end where the next begins: a sequence right after another
        // is not "right after a visible character".
        let ends = Set(removed.map(\.hi))
        func afterVisible(_ r: TerminalControlStripper.Removed) -> Bool {
            r.lo > 0 && !ends.contains(r.lo) && TerminalControlStripper.isVisible(line[r.lo - 1])
        }
        typealias Keep = (TerminalControlStripper.Removed) -> Range<Int>?
        let views: [Keep] = [
            { r in
                let last = line[r.hi - 1]
                let letter = (last >= 0x41 && last <= 0x5A) || (last >= 0x61 && last <= 0x7A)
                return letter && r.hi - r.lo > 1 ? (r.hi - 1)..<r.hi : nil
            },
            { r in afterVisible(r) && r.hi - r.lo > 1 ? (r.lo + 1)..<r.hi : nil },
            { r in afterVisible(r) && r.hi - r.lo > 2 ? (r.lo + 2)..<r.hi : nil },
            { r in afterVisible(r) && r.isCSI && r.paramEnd < r.hi ? r.paramEnd..<r.hi : nil },
        ]
        for keep in views {
            var view: [UInt16] = []
            var kept: [Bool] = []
            var cuts: [Int] = []
            var pos = 0
            for r in removed {
                if r.lo > pos { view.append(contentsOf: line[pos..<r.lo]); kept += Array(repeating: false, count: r.lo - pos) }
                if let k = keep(r) {
                    view.append(contentsOf: line[k]); kept += Array(repeating: true, count: k.count)
                } else {
                    cuts.append(view.count)
                }
                pos = max(pos, r.hi)
            }
            if pos < line.count { view.append(contentsOf: line[pos...]); kept += Array(repeating: false, count: line.count - pos) }
            for span in spans(in: view) {
                if (span.lo..<span.hi).contains(where: { kept[$0] }) || cuts.contains(where: { $0 > span.lo && $0 < span.hi }) {
                    return span.name
                }
            }
        }
        return nil
    }

    /// A fast membership test (no generic iteration in debug builds).
    static func containsUnit(_ u: UInt16, _ units: [UInt16]) -> Bool {
        units.withUnsafeBufferPointer { buf in
            var i = 0
            let n = buf.count
            while i < n { if buf[i] == u { return true }; i += 1 }
            return false
        }
    }

    /// The content ranges of each line (LF excluded; a CR overwrite stays part
    /// of its line, so a whole-line mask covers every overwrite segment).
    static func lineRanges(_ units: [UInt16]) -> [Range<Int>] {
        units.withUnsafeBufferPointer { buf in
            var out: [Range<Int>] = []
            var start = 0
            let n = buf.count
            var i = 0
            while i < n {
                if buf[i] == 0x0A { out.append(start..<i); start = i + 1 }
                i += 1
            }
            out.append(start..<n)
            return out
        }
    }

    /// Collapses `\r\n` to `\n` and a lone-`\r` progress overwrite to the text
    /// after the last `\r` of the line.
    static func collapseOverwrites(_ units: [UInt16]) -> [UInt16] {
        guard containsUnit(0x0D, units) else { return units }
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var start = 0
        func emitLine(_ lo: Int, _ hi: Int) {
            var e = hi
            while e > lo, units[e - 1] == 0x0D { e -= 1 }
            var s = lo
            if let lastCR = units[lo..<e].lastIndex(of: 0x0D) { s = lastCR + 1 }
            out.append(contentsOf: units[s..<e])
        }
        for i in 0..<units.count where units[i] == 0x0A {
            emitLine(start, i)
            out.append(0x0A)
            start = i + 1
        }
        emitLine(start, units.count)
        return out
    }
}

// MARK: Literal scanner

/// Finds every occurrence of a fixed set of literals in one pass over UTF-16
/// text. Case-insensitive literals fold ASCII case plus the non-ASCII
/// characters that case-fold onto those letters (ſ → s, Kelvin K → k, İ/ı → i),
/// so a `(?i)` pattern can never match somewhere the scan didn't look (extra
/// candidates only cost a failed anchored match).
struct LiteralScanner {
    private let literals: [[UInt16]]
    private let caseInsensitive: [Bool]
    /// All literals back to back (`flat[litStart[id]..<litStart[id + 1]]`), for a fast scan.
    private let flat: [UInt16]
    private let litStart: [Int]
    /// CSR table: slots 0–127 = ASCII first unit, 128 = U+017F, 129 = U+212A, 130 = U+0130/U+0131.
    private let offsets: [Int]
    private let ids: [Int]

    struct Builder {
        var literals: [[UInt16]] = []
        var ci: [Bool] = []
        mutating func add(_ s: String, caseInsensitive: Bool) -> Int {
            let units = Array((caseInsensitive ? s.lowercased() : s).utf16)
            if let i = literals.indices.first(where: { literals[$0] == units && ci[$0] == caseInsensitive }) { return i }
            literals.append(units); ci.append(caseInsensitive)
            return literals.count - 1
        }
        func build() -> LiteralScanner {
            var slots = [[Int]](repeating: [], count: 131)
            for (i, lit) in literals.enumerated() {
                guard let f = lit.first else { continue }
                if ci[i], f >= 0x61, f <= 0x7A {
                    slots[Int(f)].append(i); slots[Int(f - 0x20)].append(i)
                    if f == 0x73 { slots[128].append(i) }
                    if f == 0x6B { slots[129].append(i) }
                    if f == 0x69 { slots[130].append(i) }
                } else if f < 128 {
                    slots[Int(f)].append(i)
                }
            }
            var offsets = [0]
            var ids: [Int] = []
            for s in slots { ids += s; offsets.append(ids.count) }
            var flat: [UInt16] = []
            var litStart = [0]
            for lit in literals { flat += lit; litStart.append(flat.count) }
            return LiteralScanner(literals: literals, caseInsensitive: ci, flat: flat, litStart: litStart,
                                  offsets: offsets, ids: ids)
        }
    }

    var count: Int { literals.count }

    @inline(__always) private static func fold(_ u: UInt16) -> UInt16 {
        if u >= 0x41 && u <= 0x5A { return u + 0x20 }
        if u < 0x80 { return u }
        if u == 0x017F { return 0x73 }
        if u == 0x212A { return 0x6B }
        if u == 0x0130 || u == 0x0131 { return 0x69 }
        return u
    }

    /// Start offsets of every occurrence of each literal (ascending).
    func scan(_ units: UnsafeBufferPointer<UInt16>) -> [[Int]] {
        var found = [[Int]](repeating: [], count: literals.count)
        let n = units.count
        offsets.withUnsafeBufferPointer { off in
        ids.withUnsafeBufferPointer { idb in
        flat.withUnsafeBufferPointer { lit in
        litStart.withUnsafeBufferPointer { ls in
        caseInsensitive.withUnsafeBufferPointer { cib in
            var i = 0
            while i < n {
                let u = units[i]
                let slot: Int
                if u < 128 {
                    slot = Int(u)
                    if off[slot] == off[slot + 1] { i += 1; continue }        // no literal starts with it
                } else if u == 0x017F { slot = 128 }
                else if u == 0x212A { slot = 129 }
                else if u == 0x0130 || u == 0x0131 { slot = 130 }
                else { i += 1; continue }
                var k = off[slot]
                let kEnd = off[slot + 1]
                while k < kEnd {
                    let id = idb[k]
                    let s0 = ls[id], m = ls[id + 1] - s0
                    if i + m <= n {
                        var j = 1
                        if cib[id] {
                            while j < m, Self.fold(units[i + j]) == lit[s0 + j] { j += 1 }
                        } else {
                            while j < m, units[i + j] == lit[s0 + j] { j += 1 }
                        }
                        if j == m { found[id].append(i) }
                    }
                    k += 1
                }
                i += 1
            }
        }
        }
        }
        }
        }
        return found
    }
}
