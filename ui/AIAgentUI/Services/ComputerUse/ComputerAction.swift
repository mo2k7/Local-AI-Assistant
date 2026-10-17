import Foundation

enum MouseButton: String, Sendable, Equatable { case left, right, middle }

/// One executable action, already denormalised to main-display global points
/// by the Computer-Use Service. Decoded from the IPC `execute` payload.
enum ComputerAction: Sendable, Equatable {
    case click(x: Int, y: Int, button: MouseButton, count: Int)
    case move(x: Int, y: Int)
    case typeText(x: Int?, y: Int?, text: String, pressEnter: Bool)
    case key(keys: [String])
    case scroll(x: Int, y: Int, dx: Int, dy: Int)
    case drag(fromX: Int, fromY: Int, toX: Int, toY: Int)
    case openApp(name: String)
    case runShell(command: String)
    case wait(ms: Int)
    /// Open a URL in the default browser. The CU model emits `navigate{url}`
    /// as a first-class browser action; on a real Mac we honor it with
    /// `NSWorkspace.open`, which also launches/*focuses* the browser.
    case navigate(url: String)

    static func decode(_ d: [String: Any]) -> ComputerAction? {
        guard let type = d["type"] as? String else { return nil }
        func int(_ k: String) -> Int? { (d[k] as? Int) ?? (d[k] as? Double).map(Int.init) }
        switch type {
        case "click":
            guard let x = int("x"), let y = int("y") else { return nil }
            let button = MouseButton(rawValue: (d["button"] as? String) ?? "left") ?? .left
            return .click(x: x, y: y, button: button, count: int("count") ?? 1)
        case "move":
            guard let x = int("x"), let y = int("y") else { return nil }
            return .move(x: x, y: y)
        case "type_text":
            guard let text = d["text"] as? String else { return nil }
            return .typeText(x: int("x"), y: int("y"), text: text, pressEnter: (d["press_enter"] as? Bool) ?? false)
        case "key":
            guard let keys = d["keys"] as? [String], !keys.isEmpty else { return nil }
            return .key(keys: keys)
        case "scroll":
            guard let x = int("x"), let y = int("y") else { return nil }
            return .scroll(x: x, y: y, dx: int("dx") ?? 0, dy: int("dy") ?? 0)
        case "drag":
            guard let fx = int("from_x"), let fy = int("from_y"), let tx = int("to_x"), let ty = int("to_y") else { return nil }
            return .drag(fromX: fx, fromY: fy, toX: tx, toY: ty)
        case "open_app":
            guard let name = d["name"] as? String, !name.isEmpty else { return nil }
            return .openApp(name: name)
        case "run_shell":
            guard let cmd = d["command"] as? String, !cmd.isEmpty else { return nil }
            return .runShell(command: cmd)
        case "wait":
            return .wait(ms: int("ms") ?? 500)
        case "navigate":
            // Refuse non-web schemes at decode time too (defense in depth; the
            // executor re-validates before NSWorkspace.open).
            guard let url = d["url"] as? String, !url.isEmpty,
                  NavigateURLPolicy.validatedURL(url) != nil else { return nil }
            return .navigate(url: url)
        default:
            return nil
        }
    }
}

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
