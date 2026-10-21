import Foundation

/// The ONLY URLs computer-use `navigate` may open: `http`/`https` with a
/// non-empty host. `NSWorkspace.open` would otherwise honour ANY registered
/// scheme (file:, smb:, x-apple.systempreferences:, zoommtg:, ...). A bare host
/// ("example.com/path") gets `https://`; anything that already names a scheme
/// must be http(s). Mirrors `normalize_navigate_url` in
/// `agent_host/computer_use/translate.py`. Foundation-only; fails closed (nil).
enum NavigateURLPolicy {
    private static let allowedSchemes: Set<String> = ["http", "https"]

    static func validatedURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return nil }
        if !hasExplicitScheme(s) { s = "https://" + s }
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(),
              allowedSchemes.contains(scheme),
              let host = comps.host, !host.isEmpty,
              !host.contains(where: { $0.isWhitespace }),
              let url = comps.url,
              url.scheme?.lowercased() == scheme else {
            return nil
        }
        return url
    }

    /// RFC 3986 scheme prefix: ALPHA *( ALPHA / DIGIT / "+" / "-" / "." ) ":"
    private static func hasExplicitScheme(_ s: String) -> Bool {
        guard let colon = s.firstIndex(of: ":") else { return false }
        let candidate = s[s.startIndex..<colon]
        guard let first = candidate.unicodeScalars.first,
              CharacterSet.letters.contains(first), first.isASCII else { return false }
        return candidate.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "+" || $0 == "-" || $0 == ".")
        }
    }
}
