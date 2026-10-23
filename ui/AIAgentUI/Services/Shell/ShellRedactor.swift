import Foundation

/// Masks known secret patterns (API keys, tokens, private keys, `.env`-style
/// assignments) in shell output before it is displayed. The patterns are the
/// shared `secrets.json` (the Python backend uses the same file), bundled as a
/// resource. If the resource can't be loaded, a built-in copy of the core
/// patterns is used: masking never silently turns off.
struct ShellRedactor: @unchecked Sendable {      // NSRegularExpression is immutable and thread-safe
    struct Rule {
        let name: String
        let regex: NSRegularExpression
        let group: Int
    }

    struct Sample: Sendable, Equatable {
        let text: String
        let secret: String
    }

    let mask: String
    let rules: [Rule]
    let blockBegin: NSRegularExpression?
    let blockEnd: NSRegularExpression?
    let samples: [Sample]

    static let shared: ShellRedactor = load(from: bundledPatternsURL) ?? builtIn

    static var bundledPatternsURL: URL? {
        #if SWIFT_PACKAGE
        Bundle.module.url(forResource: "secrets", withExtension: "json")
        #else
        Bundle.main.url(forResource: "secrets", withExtension: "json")
        #endif
    }

    static func load(from url: URL?) -> ShellRedactor? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }

    static func parse(_ data: Data) -> ShellRedactor? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let patterns = root["patterns"] as? [[String: Any]] else { return nil }
        var rules: [Rule] = []
        for p in patterns {
            guard let name = p["name"] as? String, let source = p["regex"] as? String,
                  let regex = try? NSRegularExpression(pattern: source) else { return nil }   // all or nothing
            let group = (p["group"] as? Int) ?? 0
            guard group >= 0, group <= regex.numberOfCaptureGroups else { return nil }
            rules.append(Rule(name: name, regex: regex, group: group))
        }
        guard !rules.isEmpty else { return nil }
        let block = root["private_key_block"] as? [String: Any]
        let begin = (block?["begin"] as? String).flatMap { try? NSRegularExpression(pattern: $0) }
        let end = (block?["end"] as? String).flatMap { try? NSRegularExpression(pattern: $0) }
        let samples = ((root["samples"] as? [[String: Any]]) ?? []).compactMap { s -> Sample? in
            guard let t = s["text"] as? String, let secret = s["secret"] as? String else { return nil }
            return Sample(text: t, secret: secret)
        }
        return ShellRedactor(mask: (root["mask"] as? String) ?? "[REDACTED]", rules: rules,
                             blockBegin: begin, blockEnd: end, samples: samples)
    }

    /// The fallback when the bundled file is missing or malformed.
    static let builtIn: ShellRedactor = {
        let sources: [(String, String, Int)] = [
            ("aws_access_key_id", #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, 0),
            ("github_token", #"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#, 0),
            ("github_fine_grained_token", #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#, 0),
            ("sk_api_key", #"\bsk-[A-Za-z0-9_-]{20,}"#, 0),
            ("google_api_key", #"\bAIza[0-9A-Za-z_-]{30,}"#, 0),
            ("bearer_token", #"(?i)\bbearer[ \t]+([A-Za-z0-9._~+/=-]{16,})"#, 1),
            ("env_assignment",
             #"(?i)\b[A-Z0-9_]*(?:SECRET|TOKEN|PASSWORD|PASSWD|API_?KEY|ACCESS_?KEY|PRIVATE_?KEY|CREDENTIALS?)[A-Z0-9_]*[ \t]*[:=][ \t]*("[^"\n]*"|'[^'\n]*'|[^\s"'#]+)"#, 1),
        ]
        let rules = sources.compactMap { name, source, group in
            (try? NSRegularExpression(pattern: source)).map { Rule(name: name, regex: $0, group: group) }
        }
        return ShellRedactor(mask: "[REDACTED]", rules: rules,
                             blockBegin: try? NSRegularExpression(pattern: "-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"),
                             blockEnd: try? NSRegularExpression(pattern: "-----END [A-Z0-9 ]*PRIVATE KEY-----"),
                             samples: [])
    }()

    /// Masks one piece of text (private-key blocks are handled within it).
    func redact(_ text: String) -> String {
        let stream = Stream(self)
        return stream.redact(text)
    }

    /// Masks secrets on one line (no block handling).
    func redactLine(_ line: String) -> String {
        var ns = line as NSString
        for rule in rules {
            let matches = rule.regex.matches(in: ns as String, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let mutable = NSMutableString(string: ns)
            for m in matches.reversed() {
                let r = m.range(at: rule.group)
                guard r.location != NSNotFound, r.length > 0 else { continue }
                mutable.replaceCharacters(in: r, with: mask)
            }
            ns = mutable
        }
        return ns as String
    }

    /// Line-oriented masking for a stream of output: remembers whether it is
    /// inside a `BEGIN … PRIVATE KEY` block across calls. Feed it complete
    /// lines (a call may hold several).
    final class Stream: @unchecked Sendable {
        private let redactor: ShellRedactor
        private var inBlock = false

        init(_ redactor: ShellRedactor) { self.redactor = redactor }

        func redact(_ text: String) -> String {
            // Fast path (floods of ordinary output): no key block in sight, so
            // the patterns run once over the whole chunk, not once per line.
            if !inBlock, !text.contains("PRIVATE KEY") { return redactor.redactLine(text) }
            var out = ""
            out.reserveCapacity(text.utf8.count)
            var lineStart = text.startIndex
            var i = text.startIndex
            while i < text.endIndex {
                let c = text[i]
                if c == "\n" || c == "\r" || c == "\r\n" {
                    out += redactOne(String(text[lineStart..<i]))
                    out.append(c)
                    lineStart = text.index(after: i)
                }
                i = text.index(after: i)
            }
            if lineStart < text.endIndex { out += redactOne(String(text[lineStart...])) }
            return out
        }

        private func redactOne(_ line: String) -> String {
            let range = NSRange(location: 0, length: (line as NSString).length)
            if inBlock {
                if redactor.blockEnd?.firstMatch(in: line, range: range) != nil { inBlock = false }
                return redactor.mask
            }
            if let begin = redactor.blockBegin, begin.firstMatch(in: line, range: range) != nil {
                let ends = redactor.blockEnd?.firstMatch(in: line, range: range) != nil
                inBlock = !ends
                return redactor.mask
            }
            return redactor.redactLine(line)
        }
    }
}
