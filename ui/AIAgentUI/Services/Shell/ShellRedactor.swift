import Foundation

/// Masks known secret patterns in shell output before it is displayed, using
/// the shared `secrets.json` (the Python backend's `redact.py` uses the same
/// file). The file is a top-level array of `{name, regex, examples, [group]}`;
/// each match (or only capture `group` when given) is replaced with
/// `[REDACTED:<name>]`, patterns applied in file order. Terminal escape
/// sequences are stripped first (a colour code inside a value would otherwise
/// split it). Loading is fail-loud: a missing or malformed file is a fatal
/// error, because silently skipping redaction would leak secrets.
struct ShellRedactor: @unchecked Sendable {      // NSRegularExpression is immutable and thread-safe
    struct Rule {
        let name: String
        let regex: NSRegularExpression
        let group: Int
        /// A pattern that can match across many lines (`[\s\S]*`) — the
        /// private-key blocks. Excluded from straddle checks and handled
        /// incrementally by the collector, so a huge key never pins the buffer.
        let isUnbounded: Bool
    }

    struct Sample: Sendable, Equatable {
        let text: String
        let secret: String
    }

    /// Longest a single secret (with its prefix, e.g. `Authorization: Bearer `)
    /// can plausibly be; the flush overlap is kept at least this large so a
    /// secret never splits across a display boundary.
    static let maxSecretLength = 512

    let rules: [Rule]
    /// The `examples` from the file, used by the redaction round-trip test.
    let samples: [Sample]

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

    static func parse(_ data: Data) throws -> ShellRedactor {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], !array.isEmpty else {
            throw LoadError.malformed("not a non-empty array of objects")
        }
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
            rules.append(Rule(name: name, regex: regex, group: group,
                              isUnbounded: source.contains(#"[\s\S]"#)))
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
        return ShellRedactor(rules: rules, samples: samples)
    }

    static let tag = "REDACTED"

    func mask(for name: String) -> String { "[\(Self.tag):\(name)]" }

    // CSI (ESC [ … final), OSC (ESC ] … BEL or ESC \) and two-character escapes.
    private static let ansi = try! NSRegularExpression(
        pattern: "\\x1b\\[[0-?]*[ -/]*[@-~]|\\x1b\\][^\\x07\\x1b]*(?:\\x07|\\x1b\\\\)?|\\x1b[@-Z\\\\^_]")

    /// The private-key block markers (handled incrementally by the collector so
    /// a huge key body never pins the redaction buffer — I3 #4).
    static let keyBlockBegin = try! NSRegularExpression(pattern: "-----BEGIN [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----")
    static let keyBlockEnd = try! NSRegularExpression(pattern: "-----END [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----")

    /// Strips terminal escape sequences only (no masking).
    func stripAnsi(_ text: String) -> String {
        Self.ansi.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
    }

    /// Strips terminal escape sequences, then masks every known secret.
    func redact(_ text: String) -> String {
        var out = stripAnsi(text)
        for rule in rules { out = apply(rule, to: out) }
        return out
    }

    /// Matches an OPEN secret token: a distinctive secret-start prefix followed
    /// by secret characters, with no terminating delimiter — i.e. a token still
    /// being received (a long JWT split across reads). Used to hold such a tail
    /// until the rest arrives, without holding ordinary output (I3 #2).
    static let openSecretPrefix = try! NSRegularExpression(
        pattern: #"(?:eyJ|sk-|gh[pousr]_|github_pat_|glpat-|A[KS]IA|AIza|ya29\.|xox[baprs]-|MII|b3Blbn|(?:sk|rk|pk)_(?:live|test)_)[A-Za-z0-9._~+/=\-]*$"#)

    /// If the `[notBefore, end)` region of `text` ends with an open secret token,
    /// returns that token's start offset (UTF-16); nil otherwise.
    func incompleteSecretStart(in ns: NSString, notBefore: Int, end: Int) -> Int? {
        guard end > notBefore else { return nil }
        let range = NSRange(location: notBefore, length: end - notBefore)
        guard let m = Self.openSecretPrefix.firstMatch(in: ns as String, range: range),
              m.range.location + m.range.length == end else { return nil }
        return m.range.location
    }

    /// The WHOLE-match ranges of every rule over `text` (NOT the capture group),
    /// so the collector can keep a match from being split across a flush — but
    /// excluding the unbounded key-block patterns, which are handled separately.
    func matchRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var ranges: [NSRange] = []
        for rule in rules where !rule.isUnbounded {
            for m in rule.regex.matches(in: text, range: full) where m.range.length > 0 {
                ranges.append(m.range)
            }
        }
        return ranges
    }

    private func apply(_ rule: Rule, to text: String) -> String {
        let ns = text as NSString
        let matches = rule.regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let result = NSMutableString(string: ns)
        for m in matches.reversed() {
            let r = m.range(at: rule.group)
            guard r.location != NSNotFound, r.length > 0 else { continue }
            result.replaceCharacters(in: r, with: mask(for: rule.name))
        }
        return result as String
    }
}
